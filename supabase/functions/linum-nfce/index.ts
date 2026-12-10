// Sistema Linum 2.72 — NFC-e da venda (pedido do Marco em 01/12/2026). Só o Dono/admin (conferido no banco).
// Ações:
// 2.94: dois emitentes (lin_nfce_config id 1 = Linum Ipanema, padrão; id 2 = Linum Gávea, MEI) — "emitente" em emitir,
//   status e inutilizar por faixa; cancelar/consultar/inutilizar uma nota usam o emitente da própria nota.
//   {acao:"emitir", venda, cpf?, obs_nota?, obs_interna?, emitente?}  reserva o número (_lin_nfce_preparar), monta, assina e envia à SVRS; grava o resultado.
//   {acao:"cancelar", id, motivo}  evento 110111 com a justificativa (15+ caracteres).
//   {acao:"consultar", id}         consulta a chave na SEFAZ (para tentativa que ficou sem resposta).
//   {acao:"status"}                status do serviço da SVRS no ambiente configurado.
//   {acao:"inutilizar", id, motivo}              (2.75) inutiliza o número de uma nota recusada/sem resposta (consulta a chave antes).
//   {acao:"inutilizar", serie, ini, fim, motivo}  (2.75) inutiliza uma faixa de números sem nota no sistema.
// 2.75: tributos aproximados (Lei 12.741/2012) pela tabela do IBPT importada (vTotTrib por peça e no total + texto na nota).
// Ambiente (homologação/produção) e dados do emitente vêm de lin_nfce_config. O certificado é o A1 da empresa guardado no
// Vault pelo Buscador de NF (mesmo CNPJ/raiz). A SVRS pede o certificado no handshake e é assinada pela raiz ICP-Brasil v10:
// a chamada é direta (sem a ponte do Google), com a raiz em caCerts.
import { admin, bancoSupabase } from "../_shared/banco.ts";
import type { CertGuardado } from "../_shared/certificado.ts";
import { erro, json, mensagemDeRede, servir } from "../_shared/http.ts";
import { RAIZ_ICP_BRASIL_V10 } from "../_shared/icp_brasil.ts";
import * as N from "../_shared/nfce.ts";

const sb = admin();
const banco = bancoSupabase(sb);

// deno-lint-ignore no-explicit-any
type J = any;

function cliente(g: CertGuardado): Deno.HttpClient {
  const extra = Deno.env.get("CADEIA_EXTRA_PEM");
  return Deno.createHttpClient({
    cert: g.cert_pem, key: g.key_pem, http1: true, http2: false,
    caCerts: [RAIZ_ICP_BRASIL_V10, ...(extra ? [extra] : [])],
  });
}

async function chamar(g: CertGuardado, url: string, env: { corpo: string; headers: Record<string, string> }): Promise<string> {
  const client = cliente(g);
  try {
    const r = await fetch(url, { method: "POST", body: env.corpo, headers: env.headers, client, signal: AbortSignal.timeout(45_000) } as RequestInit);
    const t = await r.text();
    if (!r.ok && !t.includes("<cStat>")) throw new Error(`SEFAZ respondeu HTTP ${r.status}`);
    return t;
  } finally {
    client.close();
  }
}

async function rpc(nome: string, args: Record<string, unknown>): Promise<J> {
  const { data, error } = await sb.rpc(nome, args);
  if (error) throw new Error(error.message);
  return data;
}

async function certificado(cnpj: string): Promise<CertGuardado> {
  const g = await banco.lerCertificado(cnpj);
  if (!g) throw new Error(`Certificado A1 não cadastrado para o CNPJ ${cnpj} (Buscador de NF → empresa → certificado)`);
  return g;
}

function emitente(c: J): N.Emitente {
  return { cnpj: c.cnpj, ie: c.ie, razao: c.razao, fantasia: c.fantasia, logradouro: c.logradouro, numero: c.numero, complemento: c.complemento,
    bairro: c.bairro, cod_municipio: c.cod_municipio, municipio: c.municipio, uf: c.uf, cep: c.cep, fone: c.fone, crt: c.crt };
}

/** Consulta a chave e, se já estiver autorizada, grava (com o XML assinado da última tentativa). */
async function consultarEGravar(userId: string, g: CertGuardado, ambiente: N.Ambiente, nfce: J, nfeAssinada = ""): Promise<N.Retorno | null> {
  if (!nfce.chave) return null;
  const ret = N.lerRetorno(await chamar(g, N.SVRS[ambiente].consulta, N.envelopeConsulta(ambiente, nfce.chave)));
  if (N.AUTORIZADA.has(ret.cStat) && ret.protXml) {
    const xml = nfeAssinada ? N.nfeProc(nfeAssinada, ret.protXml) : "";
    await rpc("_lin_nfce_gravar", { p_user: userId, p_id: nfce.id, p: { situacao: "autorizada", cstat: ret.cStat, xmotivo: ret.xMotivo,
      protocolo: ret.protocolo, chave: nfce.chave, autorizada_em: ret.dhRecbto || null, ...(xml ? { xml } : {}) } });
  }
  return ret;
}

servir(async (req, quem) => {
  if (!quem || quem.tipo === "cron") return erro("Acesso negado", 401);
  const c = await req.json().catch(() => ({}));
  const acao = String(c.acao ?? "");

  const emitenteId = c.emitente == null || c.emitente === "" ? 1 : Number(c.emitente);
  if (![1, 2].includes(emitenteId)) return erro("Emitente inválido.");

  if (acao === "status") {
    const { config } = await rpc("_lin_nfce_ler", { p_user: quem.userId, p_id: null, p_emitente: emitenteId });
    const g = await certificado(config.cnpj);
    const amb = Number(config.ambiente) as N.Ambiente;
    try {
      const ret = N.lerRetorno(await chamar(g, N.SVRS[amb].status, N.envelopeStatus(amb)));
      return json({ ok: ret.cStat === "107", ambiente: amb, cStat: ret.cStat, mensagem: `${ret.cStat} ${ret.xMotivo}` });
    } catch (e) {
      return erro(`SEFAZ (SVRS) não respondeu: ${mensagemDeRede(e)}`, 502);
    }
  }

  if (acao === "emitir") {
    const venda = Number(c.venda);
    if (!Number.isInteger(venda) || venda <= 0) return erro("Venda inválida.");
    let p: J;
    try {
      p = await rpc("_lin_nfce_preparar", { p_user: quem.userId, p_venda: venda, p_cpf: String(c.cpf ?? ""),
        p_obs_nota: String(c.obs_nota ?? ""), p_obs_interna: String(c.obs_interna ?? ""), p_emitente: emitenteId });
    } catch (e) {
      return erro((e as Error).message);
    }
    const cfg = p.config, nf = p.nfce, v = p.venda;
    const amb = Number(nf.ambiente) as N.Ambiente;
    const g = await certificado(cfg.cnpj);

    // tentativa anterior sem resposta: pode ter sido autorizada — consulta antes de reenviar (evita duplicidade)
    if ((nf.anterior === "enviando" || nf.anterior === "erro") && nf.chave) {
      try {
        const ret = await consultarEGravar(quem.userId, g, amb, nf);
        if (ret && N.AUTORIZADA.has(ret.cStat)) {
          return json({ ok: true, situacao: "autorizada", id: nf.id, chave: nf.chave, numero: nf.numero, mensagem: `Nota já estava autorizada (${ret.xMotivo}).` });
        }
      } catch { /* sem resposta da consulta: segue e envia; a SEFAZ recusa duplicidade */ }
    }

    let m: N.NFCeMontada, nfe: string;
    const dhEmi = N.dhBrasilia();
    // 2.80: crédito de troca/devolução usado na venda = desconto; a nota sai só da diferença paga
    const cr = N.creditoComoDesconto(Number(v.desconto ?? 0), Number(v.credito_usado ?? 0),
      ((v.pagamentos ?? []) as J[]).map((x) => ({ forma: String(x.forma), valor: Number(x.valor) })));
    try {
      m = N.montarInfNFe({
        ambiente: amb, serie: Number(nf.serie), numero: Number(nf.numero), cnf: String(nf.cnf), dhEmi,
        emit: emitente(cfg), fiscal: { cfop: cfg.cfop, cfop_revenda: cfg.cfop_revenda, csosn: cfg.csosn, origem: cfg.origem },
        url_qrcode: cfg.url_qrcode, url_chave: cfg.url_chave, dest_cpf: nf.dest_cpf ?? "",
        itens: (p.itens as J[]).map((i) => ({ codigo: i.codigo, descricao: i.descricao, ncm: i.ncm, cest: i.cest,
          quantidade: Number(i.quantidade), preco_tabela: Number(i.preco_tabela), valor_total: Number(i.valor_total), revenda: !!i.revenda,
          ibpt: i.ibpt ? { federal: Number(i.ibpt.federal), estadual: Number(i.ibpt.estadual), municipal: Number(i.ibpt.municipal) } : null })),
        ibpt: p.ibpt ? { fonte: String(p.ibpt.fonte ?? ""), chave: String(p.ibpt.chave ?? ""), versao: String(p.ibpt.versao ?? "") } : null,
        desconto_geral: cr.desconto_geral,
        pagamentos: cr.pagamentos,
        resp_tec: null,   // responsável técnico (infRespTec): só se o RJ exigir (rejeição 972) — aí entra com o telefone real da Nervia
        info_adicional: [nf.obs_nota, `Venda nº ${v.id}`, v.loja ? `Loja ${v.loja}` : "", cr.texto, cfg.info_adicional].filter(Boolean).join(" - "),   // obs_nota sai na nota; obs_interna nunca
      });
      nfe = await N.assinarNFe(g, m);
    } catch (e) {
      const msg = (e as Error).message;
      await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: nf.id, p: { situacao: "rejeitada", cstat: "", xmotivo: `Não enviada: ${msg}` } });
      return erro(msg);
    }
    // grava antes de enviar: se a função cair no meio, a próxima tentativa consulta esta chave
    await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: nf.id, p: { situacao: "enviando", chave: m.chave, dh_emissao: dhEmi,
      qrcode: m.qrCode, url_chave: m.urlChave, valor: m.vNF, xml: nfe } });
    let ret: N.Retorno;
    try {
      ret = N.lerRetorno(await chamar(g, N.SVRS[amb].autorizacao, N.envelopeAutorizacao(nfe, String(Date.now()).slice(-15))));
    } catch (e) {
      const msg = mensagemDeRede(e);
      await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: nf.id, p: { situacao: "erro", xmotivo: `Sem resposta da SEFAZ: ${msg}` } });
      return erro(`A SEFAZ não respondeu (${msg}). Tente de novo: o sistema confere antes se a nota chegou a ser autorizada.`, 502);
    }
    if (N.AUTORIZADA.has(ret.cStat)) {
      await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: nf.id, p: { situacao: "autorizada", cstat: ret.cStat, xmotivo: ret.xMotivo,
        protocolo: ret.protocolo, chave: m.chave, autorizada_em: ret.dhRecbto || null, xml: N.nfeProc(nfe, ret.protXml) } });
      return json({ ok: true, situacao: "autorizada", id: nf.id, chave: m.chave, numero: nf.numero, serie: nf.serie, ambiente: amb,
        protocolo: ret.protocolo, mensagem: `NFC-e nº ${nf.numero} (${cfg.nome || cfg.cnpj}) autorizada${amb === 2 ? " (homologação, sem valor fiscal)" : ""}.` });
    }
    // duplicidade (204/539): a nota pode já estar autorizada — consulta
    if (ret.cStat === "204" || ret.cStat === "539") {
      const cons = await consultarEGravar(quem.userId, g, amb, { ...nf, chave: m.chave }, nfe).catch(() => null);
      if (cons && N.AUTORIZADA.has(cons.cStat)) {
        return json({ ok: true, situacao: "autorizada", id: nf.id, chave: m.chave, numero: nf.numero, mensagem: "Nota já estava autorizada." });
      }
    }
    await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: nf.id, p: { situacao: "rejeitada", cstat: ret.cStat, xmotivo: ret.xMotivo, chave: m.chave } });
    return json({ ok: false, situacao: "rejeitada", id: nf.id, cStat: ret.cStat, mensagem: `SEFAZ recusou: ${ret.cStat} ${ret.xMotivo}` });
  }

  if (acao === "cancelar" || acao === "consultar") {
    const id = Number(c.id);
    if (!Number.isInteger(id) || id <= 0) return erro("Nota inválida.");
    let l: J;
    try {
      l = await rpc("_lin_nfce_ler", { p_user: quem.userId, p_id: id });
    } catch (e) {
      return erro((e as Error).message);
    }
    const nf = l.nfce, cfg = l.config;
    if (acao === "cancelar" && !l.dono) return erro("Somente o Dono cancela a nota fiscal.", 403);   // 2.98: o Estoque só emite
    const amb = Number(nf.ambiente) as N.Ambiente;
    const g = await certificado(cfg.cnpj);
    if (acao === "consultar") {
      if (!nf.chave) return erro("Esta tentativa não chegou a gerar a chave.");
      const { data: linha } = await sb.from("lin_nfce").select("xml").eq("id", id).single();
      const ret = await consultarEGravar(quem.userId, g, amb, nf, String(linha?.xml ?? "").startsWith("<NFe") ? String(linha?.xml) : "");
      return json({ ok: true, cStat: ret?.cStat, mensagem: `${ret?.cStat} ${ret?.xMotivo}` });
    }
    if (nf.situacao !== "autorizada") return erro("Só nota autorizada pode ser cancelada.");
    let env;
    try {
      env = await N.envelopeCancelamento(g, amb, cfg.cnpj, nf.chave, nf.protocolo, String(c.motivo ?? ""));
    } catch (e) {
      return erro((e as Error).message);
    }
    const ret = N.lerRetorno(await chamar(g, N.SVRS[amb].evento, env));
    if (!N.CANCELADA.has(ret.cStat)) return json({ ok: false, cStat: ret.cStat, mensagem: `SEFAZ recusou o cancelamento: ${ret.cStat} ${ret.xMotivo}` });
    await rpc("_lin_nfce_gravar", { p_user: quem.userId, p_id: id, p: { situacao: "cancelada", protocolo: ret.protocolo,
      motivo: String(c.motivo).trim(), xml: env.evento } });
    return json({ ok: true, mensagem: `NFC-e nº ${nf.numero} cancelada (protocolo ${ret.protocolo}).` });
  }

  if (acao === "inutilizar") {
    const motivo = String(c.motivo ?? "");
    const id = c.id == null || c.id === "" ? null : Number(c.id);
    let g: CertGuardado | null = null;
    // nota recusada ou sem resposta: antes de inutilizar, confere na SEFAZ se a chave não chegou a ser autorizada
    if (id != null) {
      if (!Number.isInteger(id) || id <= 0) return erro("Nota inválida.");
      let l: J;
      try {
        l = await rpc("_lin_nfce_ler", { p_user: quem.userId, p_id: id });
      } catch (e) {
        return erro((e as Error).message);
      }
      if (!l.dono) return erro("Somente o Dono inutiliza números da nota fiscal.", 403);   // 2.98: o Estoque só emite
      g = await certificado(l.config.cnpj);
      if (l.nfce.chave) {
        let ret: N.Retorno | null;
        try {
          const { data: linha } = await sb.from("lin_nfce").select("xml").eq("id", id).single();
          ret = await consultarEGravar(quem.userId, g, Number(l.nfce.ambiente) as N.Ambiente, l.nfce,
            String(linha?.xml ?? "").startsWith("<NFe") ? String(linha?.xml) : "");
        } catch (e) {
          return erro(`Não deu para conferir a nota na SEFAZ antes de inutilizar (${mensagemDeRede(e)}). Tente de novo mais tarde.`, 502);
        }
        if (ret && N.AUTORIZADA.has(ret.cStat)) return json({ ok: false, cStat: ret.cStat, mensagem: "A nota estava autorizada na SEFAZ: não foi inutilizada (já aparece como autorizada)." });
        if (ret && ["110", "301", "302", "303"].includes(ret.cStat)) {
          return json({ ok: false, cStat: ret.cStat, mensagem: `A SEFAZ tem esta nota como denegada (${ret.cStat} ${ret.xMotivo}): número usado, não se inutiliza.` });
        }
      }
    }
    let pr: J;
    try {
      pr = await rpc("_lin_nfce_inut_preparar", { p_user: quem.userId, p_nfce: id, p_serie: c.serie == null || c.serie === "" ? null : Number(c.serie),
        p_ini: c.ini == null ? null : Number(c.ini), p_fim: c.fim == null ? null : Number(c.fim), p_motivo: motivo, p_emitente: emitenteId });
    } catch (e) {
      return erro((e as Error).message);
    }
    const iu = pr.inut, amb = Number(iu.ambiente) as N.Ambiente;
    g = g ?? await certificado(pr.config.cnpj);
    let env;
    try {
      env = await N.envelopeInutilizacao(g, amb, pr.config.cnpj, Number(iu.serie), Number(iu.ini), Number(iu.fim), iu.motivo);
    } catch (e) {
      await rpc("_lin_nfce_inut_gravar", { p_user: quem.userId, p_id: iu.id, p: { situacao: "rejeitada", xmotivo: `Não enviada: ${(e as Error).message}` } });
      return erro((e as Error).message);
    }
    await rpc("_lin_nfce_inut_gravar", { p_user: quem.userId, p_id: iu.id, p: { situacao: "enviando", xml: env.inut } });
    let resp: string, ret: N.Retorno;
    try {
      resp = await chamar(g, N.SVRS[amb].inutilizacao, env);
      ret = N.lerRetorno(resp);
    } catch (e) {
      const msg = mensagemDeRede(e);
      await rpc("_lin_nfce_inut_gravar", { p_user: quem.userId, p_id: iu.id, p: { situacao: "erro", xmotivo: `Sem resposta da SEFAZ: ${msg}` } });
      return erro(`A SEFAZ não respondeu (${msg}). Tente de novo.`, 502);
    }
    const faixa = iu.ini === iu.fim ? `nº ${iu.ini}` : `nº ${iu.ini} a ${iu.fim}`;
    if (N.INUTILIZADA.has(ret.cStat)) {
      await rpc("_lin_nfce_inut_gravar", { p_user: quem.userId, p_id: iu.id, p: { situacao: "homologada", cstat: ret.cStat, xmotivo: ret.xMotivo,
        protocolo: ret.protocolo, xml: N.procInut(env.inut, resp) } });
      return json({ ok: true, protocolo: ret.protocolo, mensagem: `Número ${faixa} (série ${iu.serie}) inutilizado na SEFAZ (protocolo ${ret.protocolo}).` });
    }
    await rpc("_lin_nfce_inut_gravar", { p_user: quem.userId, p_id: iu.id, p: { situacao: "rejeitada", cstat: ret.cStat, xmotivo: ret.xMotivo } });
    return json({ ok: false, cStat: ret.cStat, mensagem: `SEFAZ recusou a inutilização: ${ret.cStat} ${ret.xMotivo}` });
  }

  return erro("Ação inválida.");
}, { permiteCliente: true });
