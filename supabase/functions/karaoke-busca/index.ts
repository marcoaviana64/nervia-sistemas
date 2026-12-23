// Karaokê (site/karaoke/, uso pessoal do Marco, pedido dele em 22/12/2026): busca vídeos de karaokê no YouTube.
// Sem login (os convidados da festa abrem pelo QR code). A chave fica no segredo YOUTUBE_CHAVE e nunca vai ao navegador.
// Cota oficial da YouTube Data API: 100 search.list por dia por projeto (zera à meia-noite do Pacífico). Por isso:
// resultado guardado na memória por 24 h, limite por IP e pedido aceito só das páginas do site.
import { chamador, origemPermitida } from "../_shared/http.ts";
import { admin } from "../_shared/banco.ts";

export type Video = { id: string; titulo: string; canal: string };
export type Resposta = { status: number; corpo: Record<string, unknown> };

const VALIDADE = 24 * 3600_000, POR_HORA = 40, LISTAS_POR_HORA = 300;
const guardados = new Map<string, { em: number; videos: Video[] }>();
const pedidos = new Map<string, number[]>(), pedidosLista = new Map<string, number[]>();
const listas = new Map<string, { em: number; corpo: Record<string, unknown> }>();

const falha = (status: number, codigo: string, mensagem: string): Resposta => ({ status, corpo: { ok: false, codigo, mensagem } });

/** A API devolve o título com entidades HTML (&quot; &#39; &amp;). */
export function semEntidades(t: string): string {
  return t.replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
}

/** "Fábio Jr caça e caçador" → "Fábio Jr caça e caçador karaokê com letra" (sem repetir as palavras). */
export function termo(q: string): string {
  const t = q.replace(/\s+/g, " ").trim().slice(0, 100);
  return t + (/karaok/i.test(t) ? "" : " karaokê") + (/letra|lyric/i.test(t) ? "" : " com letra");
}

/** Sem letra na tela não é karaokê (Marco, 23/12/2026). A API não informa isso, então vale o que o canal escreve:
 *  "… - Topic" é só o áudio com a capa do disco; título sem karaokê/letra é clipe, cifra ou playback; "instrumental" fica por último. */
export function comLetra(vs: Video[]): Video[] {
  const bons = vs.filter((v) => !/ - Topic$/i.test(v.canal) && !/sem letra/i.test(v.titulo) && /karaok|videok|\bletras?\b|lyric|legendad/i.test(v.titulo + " " + v.canal));
  const depois = (v: Video) => /instrumental|playback|cifra/i.test(v.titulo) && !/letra|lyric/i.test(v.titulo);
  return [...bons.filter((v) => !depois(v)), ...bons.filter(depois)];
}

// deno-lint-ignore no-explicit-any
async function youtube(recurso: string, params: Record<string, string>, chave: string, pedir: typeof fetch): Promise<{ d?: any; erro?: Resposta }> {
  const u = new URL("https://www.googleapis.com/youtube/v3/" + recurso);
  for (const [n, v] of Object.entries({ ...params, key: chave })) u.searchParams.set(n, v);
  let r: Response;
  // sem o texto do erro: ele poderia trazer o endereço com a chave
  try { r = await pedir(u); } catch { return { erro: falha(502, "rede", "Não consegui falar com o YouTube. Tente de novo.") }; }
  const d = await r.json().catch(() => ({}));
  if (r.ok) return { d };
  const motivo = String(d?.error?.errors?.[0]?.reason ?? d?.error?.status ?? r.status);
  console.error("YouTube", recurso, r.status, motivo);
  if (r.status === 404 || /NotFound/.test(motivo)) return { erro: falha(404, "nao_achei", "Não achei essa lista no YouTube. Ela pode ser particular ou ter sido apagada.") };
  if (r.status === 429 || /quota|rateLimit|RESOURCE_EXHAUSTED/i.test(motivo)) {
    return { erro: falha(429, "cota", recurso === "search" ? "Acabaram as 100 buscas grátis de hoje no YouTube. As músicas prontas, as listas e o link colado continuam funcionando." : "Acabou a cota de hoje do YouTube. As músicas prontas e o link colado continuam funcionando.") };
  }
  return { erro: falha(502, "youtube", `O YouTube recusou o pedido (${motivo}).`) };
}

/** Link de lista ou de canal do YouTube (ou a própria referência) → referência; null = não é. "/c/Nome" vira "@Nome" (costuma ser o mesmo). */
export function refDaLista(t: unknown): string | null {
  let s = String(t ?? "").trim().slice(0, 500);
  try { s = decodeURIComponent(s); } catch { /* fica como veio */ }
  const lista = /^(?:PL|UU|OL|FL|UC)[\w-]{10,60}$/;
  if (lista.test(s)) return s;
  const l = s.match(/[?&]list=([\w-]+)/)?.[1];
  if (l) return lista.test(l) ? l : null;
  const c = s.match(/youtube\.com\/channel\/(UC[\w-]{10,60})/)?.[1];
  if (c) return c;
  const n = s.match(/^@([^\s/?#&@]{3,60})$/)?.[1] ?? s.match(/youtube\.com\/(?:@|c\/|user\/)([^\s/?#&@]{3,60})/)?.[1];
  return n ? "@" + n : null;
}

/** Vídeos de uma lista ou canal, até 200 por vez. Custa 1 unidade por consulta (cota de 10.000 por dia), sem gastar as 100 buscas. */
export async function listar(link: unknown, pagina: unknown, ip: string, chave: string, pedir: typeof fetch = fetch, agora = Date.now()): Promise<Resposta> {
  const ref = refDaLista(link);
  if (!ref) return falha(400, "link", "Não reconheci esse link. Use o de uma lista ou de um canal do YouTube.");
  if (!chave) return falha(503, "sem_chave", "As listas do YouTube ainda não foram ligadas (falta o segredo YOUTUBE_CHAVE).");
  const pag = typeof pagina === "string" && /^[\w-]{1,100}$/.test(pagina) ? pagina : "", k = ref + "|" + pag;
  const g = listas.get(k);
  if (g && agora - g.em < VALIDADE) return { status: 200, corpo: g.corpo };
  const meus = (pedidosLista.get(ip) ?? []).filter((x) => agora - x < 3600_000);
  if (meus.length >= LISTAS_POR_HORA) return falha(429, "limite", "Muitas listas abertas seguidas. Espere um pouco.");
  pedidosLista.set(ip, [...meus, agora]);
  let nome = "", id = ref;
  if (ref[0] === "@") {
    const { d, erro } = await youtube("channels", { part: "snippet", forHandle: ref }, chave, pedir);
    if (erro) return erro;
    const c = d.items?.[0];
    if (!c) return falha(404, "nao_achei", "Não achei esse canal. Abra o canal no YouTube e copie o link que tem o @.");
    nome = c.snippet?.title ?? ""; id = c.id;
  } else if (!pag) {
    const { d, erro } = await youtube(ref.startsWith("UC") ? "channels" : "playlists", { part: "snippet", id: ref }, chave, pedir);
    if (erro) return erro;
    nome = d.items?.[0]?.snippet?.title ?? "";
  }
  if (id.startsWith("UC")) id = "UU" + id.slice(2);   // a lista "todos os envios" do canal
  const videos: Video[] = []; let proxima = pag;
  for (let n = 0; n < 4; n++) {
    const { d, erro } = await youtube("playlistItems", { part: "snippet", playlistId: id, maxResults: "50", ...(proxima ? { pageToken: proxima } : {}) }, chave, pedir);
    if (erro) { if (videos.length) break; return erro; }
    // deno-lint-ignore no-explicit-any
    const vs: Video[] = (d.items ?? []).map((i: any) => ({ id: String(i.snippet?.resourceId?.videoId ?? ""), titulo: semEntidades(String(i.snippet?.title ?? "")), canal: semEntidades(String(i.snippet?.videoOwnerChannelTitle ?? "")) }))
      .filter((v: Video) => /^[\w-]{11}$/.test(v.id) && v.canal && !/ - Topic$/i.test(v.canal));   // sem dono = apagado ou particular; Topic = só áudio
    if (vs.length) {
      const s = await youtube("videos", { part: "status", id: vs.map((v) => v.id).join(","), maxResults: "50" }, chave, pedir);
      if (s.erro) { if (videos.length) break; return s.erro; }
      // deno-lint-ignore no-explicit-any
      const tocam = new Set((s.d.items ?? []).filter((i: any) => i.status?.embeddable).map((i: any) => i.id));
      videos.push(...vs.filter((v) => tocam.has(v.id)));
    }
    proxima = d.nextPageToken ?? "";
    if (!proxima) break;
  }
  const corpo = { ok: true, ref, nome: semEntidades(nome), videos, proxima };
  if (listas.size > 200) listas.clear();
  listas.set(k, { em: agora, corpo });
  return { status: 200, corpo };
}

export async function buscar(q: unknown, ip: string, chave: string, pedir: typeof fetch = fetch, agora = Date.now()): Promise<Resposta> {
  if (typeof q !== "string" || q.trim().length < 2) return falha(400, "curta", "Escreva o nome da música ou do cantor.");
  if (!chave) return falha(503, "sem_chave", "A busca no YouTube ainda não foi ligada (falta o segredo YOUTUBE_CHAVE).");
  const t = termo(q), k = t.toLowerCase();
  const g = guardados.get(k);
  if (g && agora - g.em < VALIDADE) return { status: 200, corpo: { ok: true, videos: g.videos } };
  const meus = (pedidos.get(ip) ?? []).filter((x) => agora - x < 3600_000);
  if (meus.length >= POR_HORA) return falha(429, "limite", "Muitas buscas seguidas. Espere um pouco ou use a lista de músicas prontas.");
  pedidos.set(ip, [...meus, agora]);
  const { d, erro } = await youtube("search", {
    part: "snippet", type: "video", videoEmbeddable: "true", videoSyndicated: "true", maxResults: "25",
    relevanceLanguage: "pt", regionCode: "BR", safeSearch: "moderate", q: t,
  }, chave, pedir);
  if (erro) return erro;
  // deno-lint-ignore no-explicit-any
  const videos: Video[] = comLetra((d.items ?? []).filter((i: any) => /^[\w-]{11}$/.test(i?.id?.videoId ?? "")).map((i: any) => ({
    id: i.id.videoId, titulo: semEntidades(String(i.snippet?.title ?? "")), canal: semEntidades(String(i.snippet?.channelTitle ?? "")),
  })));
  if (guardados.size > 500) guardados.clear();
  guardados.set(k, { em: agora, videos });
  return { status: 200, corpo: { ok: true, videos } };
}

type Rpc = (nome: string, p?: Record<string, unknown>) => Promise<unknown>;
/** Lê as listas novas ou lidas há mais de 7 dias e grava os vídeos em kar_videos (a busca da página procura ali, sem cota).
 *  Uma rodada para em ~80 s; o cron "karaoke-listas" chama de novo e a leitura continua da página em que parou. */
export async function indexar(rpc: Rpc, chave: string, pedir: typeof fetch = fetch, prazo = 80_000): Promise<number> {
  const inicio = Date.now(); let n = 0;
  while (Date.now() - inicio < prazo) {
    const l = await rpc("kar_indice_proxima") as { id: number; ref: string; pagina: string } | null;
    if (!l) break;
    listas.delete(l.ref + "|" + l.pagina);   // a leitura de 7 em 7 dias não pode vir da memória
    const r = await listar(l.ref, l.pagina, "cron", chave, pedir);
    if (r.status !== 200) { await rpc("kar_indice_falha", { p_id: l.id, p_motivo: r.corpo.mensagem }); if (r.status !== 404) break; continue; }
    const vs = r.corpo.videos as Video[]; n += vs.length;
    await rpc("kar_indice_gravar", { p_id: l.id, p_videos: vs, p_proxima: r.corpo.proxima });
  }
  return n;
}

if (import.meta.main) {
  Deno.serve(async (req) => {
    const origem = req.headers.get("Origin"), permitida = origemPermitida(origem);
    const cab = {
      "Access-Control-Allow-Origin": permitida, "Vary": "Origin", "Content-Type": "application/json",
      "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS",
    };
    if (req.method === "OPTIONS") return new Response("ok", { headers: cab });
    if (req.headers.has("x-cron-secret")) {
      if ((await chamador(req))?.tipo !== "cron") return new Response("{}", { status: 401, headers: cab });
      const sb = admin();
      const rpc: Rpc = async (nome, p = {}) => { const { data, error } = await sb.rpc(nome, p); if (error) throw new Error(nome + ": " + error.message); return data; };
      // @ts-ignore EdgeRuntime existe no runtime do Supabase
      EdgeRuntime.waitUntil(indexar(rpc, Deno.env.get("YOUTUBE_CHAVE") ?? "").catch((e) => console.error("listas", e)));
      return new Response('{"ok":true}', { status: 202, headers: cab });
    }
    let r: Resposta;
    if (req.method !== "POST") r = falha(405, "metodo", "Use POST");
    else if (!origem || (permitida !== "*" && permitida !== origem)) r = falha(403, "origem", "Acesso negado");
    else {
      const c = await req.json().catch(() => ({}));
      const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "?";
      const chave = Deno.env.get("YOUTUBE_CHAVE") ?? "";
      r = c?.lista ? await listar(c.lista, c.pagina, ip, chave) : await buscar(c?.q, ip, chave);
    }
    return new Response(JSON.stringify(r.corpo), { status: r.status, headers: cab });
  });
}
