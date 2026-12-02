// Busca NF-e (SEFAZ) e NFS-e (ADN).
// - Botão na tela (admin): { cnpj, tipo: "nfe" | "nfse" } → roda na hora e devolve o resultado.
// - Cron de hora em hora: { origem: "cron" } → responde 202 e roda todas as empresas em segundo plano.
import { admin, bancoSupabase } from "../_shared/banco.ts";
import { clienteHttp } from "../_shared/certificado.ts";
import { erro, json, mensagemDeRede, servir, VERSAO } from "../_shared/http.ts";
import { auditar } from "../_shared/auditoria.ts";
import * as sefaz from "../_shared/sefaz.ts";
import * as adn from "../_shared/adn.ts";
import { httpViaPonte, nfeHabilitada, temPonte } from "../_shared/ponte.ts";

const sb = admin();
// NF-e passa pela ponte com OpenSSL (Cloud Run): o servidor de NF-e da SEFAZ (IIS) pede o certificado por
// renegociação TLS, que o runtime das Edge Functions (rustls) não suporta. Sem PONTE_URL, a NF-e fica desligada.
const NFE_HABILITADA = nfeHabilitada();
const banco = bancoSupabase(sb);

async function comCertificado<T>(cnpj: string, tipo: "nfe" | "nfse", fn: (http: sefaz.Http) => Promise<T>): Promise<T> {
  const cert = await banco.lerCertificado(cnpj);
  if (!cert) throw new Error("Certificado A1 não cadastrado para esta empresa.");
  if (tipo === "nfe" && temPonte()) return await fn(httpViaPonte(cert));
  const client = clienteHttp(cert);
  try {
    return await fn((url, init) => fetch(url, { ...init, client } as RequestInit));
  } finally {
    client.close();
  }
}

async function rodar(cnpj: string, tipo: "nfe" | "nfse" | "recuperar", prazoMs: number, carga = false): Promise<sefaz.Resultado> {
  const { data: travou } = await sb.rpc("nf_travar_empresa", { p_cnpj: cnpj });
  if (!travou) return { ok: false, mensagem: "Já existe uma busca em andamento para esta empresa." };
  try {
    return await comCertificado(cnpj, tipo === "nfse" ? "nfse" : "nfe", async (http) =>
      tipo === "nfe" ? sefaz.sincronizar(banco, http, cnpj, { prazoMs })
        : tipo === "recuperar" ? (await sefaz.recuperarAnteriores(banco, http, cnpj)) ?? { ok: true, mensagem: "Nada a recuperar." }
        : adn.sincronizar(banco, http, cnpj, carga ? { prazoMs, registrarACada: 10, rotulo: "busca extra" } : { prazoMs })
    );
  } catch (e) {
    const msg = `${mensagemDeRede(e)} [${VERSAO}]`;
    await banco.registrar(cnpj, tipo.toUpperCase(), `ERRO: ${msg}`);
    return { ok: false, mensagem: msg };
  } finally {
    await sb.rpc("nf_liberar_empresa", { p_cnpj: cnpj });
  }
}

/** Todas as empresas ativas, as mais atrasadas primeiro, dentro de ~120 s. */
async function rodarTodas() {
  const inicio = Date.now();
  const LIMITE = 120_000;
  const { data: empresas } = await sb.from("nf_empresas")
    .select("cnpj, cert_validade, bloqueio_nfe, nfe_ativa, nfe_recuperar_nsu")
    .eq("ativo", true).eq("busca_automatica", true).not("cert_secret_id", "is", null)
    .order("ultima_sinc_nfe", { ascending: true, nullsFirst: true });
  for (const e of empresas ?? []) {
    const resta = LIMITE - (Date.now() - inicio);
    if (resta < 15_000) break;
    if (e.cert_validade && new Date(e.cert_validade) < new Date()) {
      await banco.registrar(e.cnpj, "CRON", "Certificado vencido — busca automática ignorada.");
      continue;
    }
    if (NFE_HABILITADA && e.nfe_ativa !== false && (!e.bloqueio_nfe || new Date(e.bloqueio_nfe) <= new Date())) await rodar(e.cnpj, "nfe", resta - 10_000);
    // recuperação por número (consNSU): independe da espera de 1h da distribuição, mas respeita bloqueio por 656
    if (NFE_HABILITADA && e.nfe_ativa !== false && e.nfe_recuperar_nsu && LIMITE - (Date.now() - inicio) > 30_000) await rodar(e.cnpj, "recuperar", 0);
    const resta2 = LIMITE - (Date.now() - inicio);
    if (resta2 > 15_000) await rodar(e.cnpj, "nfse", resta2 - 10_000);
  }
}

/** Carga inicial de NFS-e (cron "nf-carga", a cada 10 min): só as empresas cuja última busca de NFS-e parou no meio.
 *  Cada rodada fica no histórico da empresa (nf_log, "busca extra"): é por ele que nf_nfse_atrasadas sabe quando parar.
 *  Prazo menor que o da busca horária (até ~70 s por empresa) para terminar e gravar o histórico bem antes do limite
 *  da função; no meio, o andamento é gravado a cada 10 lotes (500 documentos). */
async function rodarCarga() {
  const inicio = Date.now(), LIMITE = 80_000;
  const { data } = await sb.rpc("nf_nfse_atrasadas");
  for (const cnpj of (data ?? []) as string[]) {
    const resta = LIMITE - (Date.now() - inicio);
    if (resta < 15_000) break;
    await rodar(cnpj, "nfse", Math.min(resta - 10_000, 70_000), true);
  }
}

servir(async (req, quem) => {
  const corpo = await req.json().catch(() => ({}));
  if (quem.tipo === "cron" && corpo.modo === "carga") {
    // @ts-ignore EdgeRuntime existe no runtime do Supabase
    EdgeRuntime.waitUntil(rodarCarga());
    return json({ ok: true, mensagem: "Carga de NFS-e iniciada." }, 202);
  }
  if (quem.tipo === "cron") {
    // @ts-ignore EdgeRuntime existe no runtime do Supabase
    EdgeRuntime.waitUntil(rodarTodas());
    return json({ ok: true, mensagem: "Busca automática iniciada." }, 202);
  }
  const cnpj = String(corpo.cnpj ?? "").toUpperCase();
  const tipo = corpo.tipo;
  if (corpo.acao === "recuperar_nfe") {
    // Admin: recuperar por número as NF-e cuja sequência já foi consumida por outro sistema do cliente.
    if (!NFE_HABILITADA) return erro("NF-e não está ligada (ponte SEFAZ).", 409);
    const emp = await banco.empresa(cnpj);
    if (!emp) return erro("Empresa não cadastrada.", 404);
    if (emp.nfe_recuperar_nsu) return erro(`Já existe uma recuperação em andamento (próximo NSU ${emp.nfe_recuperar_nsu}).`, 409);
    if (!Number(emp.ult_nsu_nfe)) return erro("Não há números anteriores para recuperar: a sequência deste CNPJ ainda está no início.", 409);
    await banco.atualizarEmpresa(cnpj, { nfe_recuperar_nsu: Number(emp.ult_nsu_nfe), nfe_recuperar_vazios: 0, nfe_recuperar_total: 0 });
    await auditar(sb, req, quem, "nfe_recuperacao_iniciada", cnpj, { a_partir_do_nsu: Number(emp.ult_nsu_nfe) });
    const r = await rodar(cnpj, "recuperar", 0);
    return json(r, r.ok ? 200 : 409);
  }
  if (!cnpj || (tipo !== "nfe" && tipo !== "nfse")) return erro("Informe cnpj e tipo (nfe ou nfse).");
  if (tipo === "nfe" && !NFE_HABILITADA) {
    return erro("A busca de NF-e (produtos) ainda não está ligada: falta configurar a ponte SEFAZ (segredos PONTE_URL e PONTE_SEGREDO no Supabase). A NFS-e funciona normalmente.", 409);
  }
  const r = await rodar(cnpj, tipo, 110_000);
  return json(r, r.ok ? 200 : 409);
}, { permiteCron: true });
