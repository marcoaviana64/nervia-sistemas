// Karaokê (site/karaoke/, uso pessoal do Marco, pedido dele em 22/12/2026): busca vídeos de karaokê no YouTube.
// Sem login (os convidados da festa abrem pelo QR code). A chave fica no segredo YOUTUBE_CHAVE e nunca vai ao navegador.
// Cota oficial da YouTube Data API: 100 search.list por dia por projeto (zera à meia-noite do Pacífico). Por isso:
// resultado guardado na memória por 24 h, limite por IP e pedido aceito só das páginas do site.
import { origemPermitida } from "../_shared/http.ts";

export type Video = { id: string; titulo: string; canal: string };
export type Resposta = { status: number; corpo: Record<string, unknown> };

const VALIDADE = 24 * 3600_000, POR_HORA = 40;
const guardados = new Map<string, { em: number; videos: Video[] }>();
const pedidos = new Map<string, number[]>();

const falha = (status: number, codigo: string, mensagem: string): Resposta => ({ status, corpo: { ok: false, codigo, mensagem } });

/** A API devolve o título com entidades HTML (&quot; &#39; &amp;). */
export function semEntidades(t: string): string {
  return t.replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
}

/** "Fábio Jr caça e caçador" → "Fábio Jr caça e caçador karaokê" (sem repetir a palavra). */
export function termo(q: string): string {
  const t = q.replace(/\s+/g, " ").trim().slice(0, 100);
  return /karaok|playback/i.test(t) ? t : `${t} karaokê`;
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
  const u = new URL("https://www.googleapis.com/youtube/v3/search");
  for (const [n, v] of Object.entries({
    part: "snippet", type: "video", videoEmbeddable: "true", videoSyndicated: "true", maxResults: "15",
    relevanceLanguage: "pt", regionCode: "BR", safeSearch: "moderate", q: t, key: chave,
  })) u.searchParams.set(n, v);
  let r: Response;
  // sem o texto do erro: ele poderia trazer o endereço com a chave
  try { r = await pedir(u); } catch { return falha(502, "rede", "Não consegui falar com o YouTube. Tente de novo."); }
  const d = await r.json().catch(() => ({}));
  if (!r.ok) {
    const motivo = String(d?.error?.errors?.[0]?.reason ?? d?.error?.status ?? r.status);
    console.error("YouTube", r.status, motivo);
    if (r.status === 429 || /quota|rateLimit|RESOURCE_EXHAUSTED/i.test(motivo)) {
      return falha(429, "cota", "Acabaram as 100 buscas grátis de hoje no YouTube. As músicas prontas e o link colado continuam funcionando.");
    }
    return falha(502, "youtube", `O YouTube recusou a busca (${motivo}).`);
  }
  // deno-lint-ignore no-explicit-any
  const videos: Video[] = (d.items ?? []).filter((i: any) => /^[\w-]{11}$/.test(i?.id?.videoId ?? "")).map((i: any) => ({
    id: i.id.videoId, titulo: semEntidades(String(i.snippet?.title ?? "")), canal: semEntidades(String(i.snippet?.channelTitle ?? "")),
  }));
  if (guardados.size > 500) guardados.clear();
  guardados.set(k, { em: agora, videos });
  return { status: 200, corpo: { ok: true, videos } };
}

if (import.meta.main) {
  Deno.serve(async (req) => {
    const origem = req.headers.get("Origin"), permitida = origemPermitida(origem);
    const cab = {
      "Access-Control-Allow-Origin": permitida, "Vary": "Origin", "Content-Type": "application/json",
      "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS",
    };
    if (req.method === "OPTIONS") return new Response("ok", { headers: cab });
    let r: Resposta;
    if (req.method !== "POST") r = falha(405, "metodo", "Use POST");
    else if (!origem || (permitida !== "*" && permitida !== origem)) r = falha(403, "origem", "Acesso negado");
    else {
      const c = await req.json().catch(() => ({}));
      const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "?";
      r = await buscar(c?.q, ip, Deno.env.get("YOUTUBE_CHAVE") ?? "");
    }
    return new Response(JSON.stringify(r.corpo), { status: r.status, headers: cab });
  });
}
