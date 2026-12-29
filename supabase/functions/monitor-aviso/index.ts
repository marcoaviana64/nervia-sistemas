// Monitor de Links: aviso por e-mail de queda e de volta (link caído ou roteador sem contato)
// e, desde a 1.4, dos alertas da rede mandados pelo roteador (ex.: servidor DHCP desconhecido).
// Chamada pelo pg_cron "monitor-avisos" (cabeçalho x-cron-secret) só quando há aviso na fila (mon_avisos_tem).
// A fila e a regra ficam no banco: mon_avisos_pendentes (queda aberta há 5 min ou mais; depois, a volta)
// e mon_eventos_pendentes (alerta da rede, na hora; o mesmo alerta repetido em 6 h não entra).
// Desde a 1.6, também dos aparelhos monitorados pelo IP (mon_aparelhos_pendentes: fora do ar há 5 min e a volta).
// Cada destinatário recebe UM e-mail com todos os avisos dele naquela rodada. Registro em email_envios.
import { admin } from "../_shared/banco.ts";
import { erro, json, servir } from "../_shared/http.ts";
import { configEmail, enviarEmail, escHtml, modelo, registrarEnvio } from "../_shared/email.ts";

export interface Evento {
  queda_id: number; evento: "caiu" | "voltou"; tipo: "link" | "sem_contato" | "aparelho"; inicio: string; fim: string | null;
  local_id: string; local: string; cliente: string; equipamento: string; link: string; operadora: string; emails: string[];
  /** só em tipo "aparelho" (mon_aparelhos): o nome vem em "link" */
  aparelho_tipo?: string; ip?: string;
}
/** Alerta da rede mandado pelo roteador (mon_eventos). */
export interface Alerta {
  evento_id: number; tipo: "dhcp_clandestino" | "loop"; detalhe: string; em: string;
  local_id: string; local: string; cliente: string; equipamento: string; emails: string[];
}
export interface Aviso { para: string; assunto: string; html: string; eventos: Evento[]; alertas: Alerta[] }

/** nome do alerta e o que fazer, em linguagem de quem recebe */
export const ALERTAS: Record<Alerta["tipo"], { nome: string; dica: string; detalhe: string }> = {
  dhcp_clandestino: {
    nome: "Servidor DHCP desconhecido na rede",
    detalhe: "MAC do aparelho",
    dica: "Um aparelho está entregando endereços de rede no lugar do roteador (quase sempre um roteador Wi-Fi ligado pela porta LAN). " +
      "Quem pegar endereço dele pode ficar sem acesso. Procure o MAC na tabela do switch e desligue o aparelho, ou ligue-o pela porta WAN.",
  },
  loop: {
    nome: "Loop na rede",
    detalhe: "Detalhe",
    dica: "Um cabo está ligando o switch nele mesmo (ou dois switches por dois caminhos). Isso derruba a rede: procure o cabo duplicado e retire.",
  },
};

export const LINK_MONITOR = "https://nervia.com.br/cliente/#app/monitor";
const TZ = "America/Sao_Paulo";
const hora = (v: string, comDia: boolean) =>
  new Date(v).toLocaleString("pt-BR", { timeZone: TZ, ...(comDia ? { day: "2-digit", month: "2-digit" } : {}), hour: "2-digit", minute: "2-digit" });
const mesmoDia = (a: string, b: string) =>
  new Date(a).toLocaleDateString("pt-BR", { timeZone: TZ }) === new Date(b).toLocaleDateString("pt-BR", { timeZone: TZ });

export function duracao(min: number): string {
  const m = Math.max(1, Math.round(min));
  if (m < 60) return `${m} min`;
  if (m < 1440) return `${Math.floor(m / 60)}h${String(m % 60).padStart(2, "0")}`;
  return `${Math.floor(m / 1440)}d ${Math.floor((m % 1440) / 60)}h`;
}

export const TIPOS_APARELHO: Record<string, string> = { camera: "câmera", gravador: "gravador", access_point: "access point", switch: "switch",
  impressora: "impressora", servidor: "servidor", relogio: "relógio de ponto", telefone: "telefone" };
/** as quedas de aparelho têm numeração própria */
const chave = (e: Evento) => (e.tipo === "aparelho" ? "a" : "q") + e.queda_id;

/** "Link via VPN Vogue (Claro)" ou "Roteador RB750" */
function oQue(e: Evento): string {
  if (e.tipo === "aparelho") return e.link;
  return e.tipo === "sem_contato" ? `Roteador ${e.equipamento}` : `${e.link}${e.operadora ? ` (${e.operadora})` : ""}`;
}
function titulo(e: Evento): string {
  return e.evento === "caiu" ? (e.tipo === "sem_contato" ? "Sem contato" : e.tipo === "aparelho" ? "Fora do ar" : "Caiu") : "Voltou";
}

function linha(e: Evento, agora: Date): string {
  const cor = e.evento === "caiu" ? "#b3261e" : "#1d7f46";
  const ini = hora(e.inicio, !mesmoDia(e.inicio, agora.toISOString()));
  const det = e.evento === "caiu"
    ? `desde ${ini} (há ${duracao((agora.getTime() - Date.parse(e.inicio)) / 6e4)})`
    : `ficou fora ${duracao((Date.parse(e.fim!) - Date.parse(e.inicio)) / 6e4)} — de ${ini} a ${hora(e.fim!, !mesmoDia(e.inicio, e.fim!))}`;
  const onde = [e.local, e.cliente && e.cliente !== e.local ? e.cliente : "", e.tipo === "link" ? e.equipamento : "",
    ...(e.tipo === "aparelho" ? [TIPOS_APARELHO[e.aparelho_tipo ?? ""] ?? "", `IP ${e.ip}`, `roteador ${e.equipamento}`] : [])].filter(Boolean).join(" · ");
  return `<tr><td style="padding:10px 0;border-top:1px solid #E1E8EC">
    <span style="display:inline-block;background:${cor};color:#fff;border-radius:6px;padding:2px 8px;font-size:12px;font-weight:700">${escHtml(titulo(e))}</span>
    <b style="margin-left:6px">${escHtml(oQue(e))}</b><br>
    <span style="color:#4f5f73">${escHtml(onde)}</span><br><span>${escHtml(det)}</span></td></tr>`;
}

function linhaAlerta(a: Alerta, agora: Date): string {
  const t = ALERTAS[a.tipo] ?? { nome: a.tipo, detalhe: "Detalhe", dica: "" };
  const onde = [a.local, a.cliente && a.cliente !== a.local ? a.cliente : "", `roteador ${a.equipamento}`].filter(Boolean).join(" · ");
  return `<tr><td style="padding:10px 0;border-top:1px solid #E1E8EC">
    <span style="display:inline-block;background:#b26a00;color:#fff;border-radius:6px;padding:2px 8px;font-size:12px;font-weight:700">Alerta da rede</span>
    <b style="margin-left:6px">${escHtml(t.nome)}</b><br>
    <span style="color:#4f5f73">${escHtml(onde)}</span><br>
    <span>às ${escHtml(hora(a.em, !mesmoDia(a.em, agora.toISOString())))}${a.detalhe ? ` · ${escHtml(t.detalhe)}: <b>${escHtml(a.detalhe)}</b>` : ""}</span>
    ${t.dica ? `<br><span style="font-size:13px;color:#4f5f73">${escHtml(t.dica)}</span>` : ""}</td></tr>`;
}

/** Junta quedas e alertas por destinatário e monta um e-mail para cada um (exportado para os testes). */
export function montarAvisos(eventos: Evento[], agora = new Date(), alertas: Alerta[] = []): Aviso[] {
  const por = new Map<string, { evs: Evento[]; als: Alerta[] }>();
  const de = (p: string) => { if (!por.has(p)) por.set(p, { evs: [], als: [] }); return por.get(p)!; };
  for (const e of eventos) for (const para of e.emails) de(para).evs.push(e);
  for (const a of alertas) for (const para of a.emails) de(para).als.push(a);
  return [...por].map(([para, { evs, als }]) => {
    const caiu = evs.filter((e) => e.evento === "caiu").length, voltou = evs.length - caiu;
    const total = evs.length + als.length;
    const nomeAl = (a: Alerta) => (ALERTAS[a.tipo] ?? { nome: a.tipo }).nome;
    const assunto = total === 1
      ? (evs.length
        ? `${evs[0].evento === "caiu" ? "🔴" : "🟢"} ${titulo(evs[0])}: ${oQue(evs[0])} — ${evs[0].local}`
        : `⚠️ ${nomeAl(als[0])} — ${als[0].local}`)
      : `Monitor de Links: ${[caiu ? `${caiu} fora do ar` : "", voltou ? `${voltou} ${voltou > 1 ? "voltaram" : "voltou"}` : "",
        als.length ? `${als.length} alerta${als.length > 1 ? "s" : ""} da rede` : ""].filter(Boolean).join(", ")}`;
    const cab = total === 1
      ? (evs.length ? evs[0].tipo === "aparelho" ? (evs[0].evento === "caiu" ? "Aparelho fora do ar" : "Aparelho de volta") : (evs[0].evento === "caiu" ? "Link fora do ar" : "Link de volta") : "Alerta da rede")
      : "Avisos do Monitor de Links";
    const notas = [evs.some((e) => e.tipo === "aparelho" && e.evento === "caiu") ? "Aparelho fora do ar = não responde ao roteador (ping): confira a energia, o cabo e a porta do switch." : "",
      evs.length ? "O aviso de queda sai quando ela passa de 5 minutos; quedas mais curtas aparecem só no painel." : "",
      als.length ? "Enquanto o problema continuar, o roteador repete o alerta; um novo e-mail sai a cada 6 horas." : ""].filter(Boolean).join(" ");
    const corpo = `<table style="width:100%;border-collapse:collapse;font-size:15px">${als.map((a) => linhaAlerta(a, agora)).join("")}${evs.map((e) => linha(e, agora)).join("")}</table>
      <p style="font-size:13px;color:#4f5f73;margin-top:14px">Horários de Brasília. ${notas}</p>`;
    return { para, assunto, html: modelo(cab, corpo, { texto: "Abrir o Monitor de Links", link: LINK_MONITOR },
      "Aviso automático do Monitor de Links da Plataforma Nervia. Para parar de receber, peça à Nervia (atendimento@nervia.com.br)."), eventos: evs, alertas: als };
  });
}

if (import.meta.main) {
  const sb = admin();
  servir(async (_req, quem) => {
    if (quem.tipo !== "cron" && quem.tipo !== "admin") return erro("Acesso negado", 401);
    const cfg = configEmail();
    if (!cfg) return erro("E-mail não configurado (MS_TENANT_ID, MS_CLIENT_ID, MS_CLIENT_SECRET, EMAIL_REMETENTE).", 409);
    const { data, error } = await sb.rpc("mon_avisos_pendentes", { p_min: 5 });
    if (error) return erro(`mon_avisos_pendentes: ${error.message}`, 500);
    const eventos = (data ?? []) as Evento[];
    // um erro só dos aparelhos não pode segurar o aviso dos links
    const r3 = await sb.rpc("mon_aparelhos_pendentes", { p_min: 5 });
    if (r3.error) console.error(`mon_aparelhos_pendentes: ${r3.error.message}`);
    else eventos.push(...((r3.data ?? []) as Evento[]));
    const r2 = await sb.rpc("mon_eventos_pendentes");
    if (r2.error) return erro(`mon_eventos_pendentes: ${r2.error.message}`, 500);
    const alertas = (r2.data ?? []) as Alerta[];
    if (!eventos.length && !alertas.length) return json({ ok: true, avisos: 0, enviados: 0 });

    const recebeu = new Set<string>(), alertaOk = new Set<number>();
    let enviados = 0, falhas = 0;
    for (const a of montarAvisos(eventos, new Date(), alertas)) {
      const det = { quedas: a.eventos.map((e) => ({ id: e.queda_id, tipo: e.tipo, evento: e.evento, local: e.local, o_que: oQue(e) })),
        alertas: a.alertas.map((x) => ({ id: x.evento_id, tipo: x.tipo, local: x.local, detalhe: x.detalhe })) };
      try {
        await enviarEmail({ para: a.para, assunto: a.assunto, html: a.html, responderPara: "atendimento@nervia.com.br" }, fetch, cfg);
        a.eventos.forEach((e) => recebeu.add(chave(e)));
        a.alertas.forEach((x) => alertaOk.add(x.evento_id));
        enviados++;
        await registrarEnvio(sb, { tipo: "monitor_aviso", para: a.para, assunto: a.assunto, ok: true, detalhes: det });
      } catch (e) {
        falhas++;
        await registrarEnvio(sb, { tipo: "monitor_aviso", para: a.para, assunto: a.assunto, ok: false, erro: (e as Error).message, detalhes: det });
      }
    }
    for (const ev of ["caiu", "voltou"] as const) for (const aparelho of [false, true]) {
      const doTipo = eventos.filter((e) => e.evento === ev && (e.tipo === "aparelho") === aparelho);
      const rpc = aparelho ? "mon_aparelho_aviso_marcar" : "mon_aviso_marcar";
      const ok = doTipo.filter((e) => recebeu.has(chave(e))).map((e) => e.queda_id);
      const nao = doTipo.filter((e) => !recebeu.has(chave(e))).map((e) => e.queda_id);
      if (ok.length) await sb.rpc(rpc, { p_ids: ok, p_evento: ev, p_ok: true });
      if (nao.length) await sb.rpc(rpc, { p_ids: nao, p_evento: ev, p_ok: false });
    }
    const alOk = alertas.filter((x) => alertaOk.has(x.evento_id)).map((x) => x.evento_id);
    const alNao = alertas.filter((x) => !alertaOk.has(x.evento_id)).map((x) => x.evento_id);
    if (alOk.length) await sb.rpc("mon_evento_marcar", { p_ids: alOk, p_ok: true });
    if (alNao.length) await sb.rpc("mon_evento_marcar", { p_ids: alNao, p_ok: false });
    return json({ ok: falhas === 0 && !r3.error, avisos: eventos.length + alertas.length, enviados, falhas });
  }, { permiteCron: true });
}
