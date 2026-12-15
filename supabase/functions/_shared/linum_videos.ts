// Sistema Linum 2.49 — vídeos do produto: o que a função linum-videos devolve da pasta do Google Drive.

const ordem = new Intl.Collator("pt-BR", { numeric: true, sensitivity: "base" });

/** Só vídeos e fotos, em ordem de nome (01, 02… comparados como números). */
export function arquivosParaMostrar(itens: { id: string; name: string; mimeType: string; resourceKey?: string }[]) {
  return itens
    .filter((a) => a.mimeType.startsWith("video/") || a.mimeType.startsWith("image/"))
    .sort((a, b) => ordem.compare(a.name, b.name))
    .map((a) => ({ id: a.id, nome: a.name.replace(/\.[^.]+$/, ""), tipo: a.mimeType.startsWith("video/") ? "video" : "foto", chave: a.resourceKey ?? "" }));
}

// Sistema Linum 3.17 — vídeo pela Nervia (o player do Google Drive mostra barra e botões por cima e o endereço de
// download do Drive não toca no iPhone). A função lista a pasta para quem tem papel no Linum e devolve, para cada
// vídeo, um endereço ASSINADO (HMAC-SHA256 com a chave secreta do Supabase, válido por algumas horas); o <video> do
// navegador pede esse endereço por GET, sem login (o <video> não manda cabeçalho de autorização), e a função repassa
// o arquivo do Drive com a chave da API, com Range (o Safari exige). Só arquivo listado para quem podia ver é assinado.
const enc = new TextEncoder();
async function hmac(segredo: string, texto: string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", enc.encode(segredo), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const s = new Uint8Array(await crypto.subtle.sign("HMAC", k, enc.encode("linum-video|" + texto)));
  return Array.from(s, (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Parâmetros do endereço assinado de um arquivo (válido até `exp`, em segundos desde 1970). */
export async function assinarVideo(id: string, chave: string, exp: number, segredo: string): Promise<URLSearchParams> {
  const q = new URLSearchParams({ f: id, e: String(exp) });
  if (chave) q.set("k", chave);
  q.set("s", await hmac(segredo, `${id}|${chave}|${exp}`));
  return q;
}

/** Confere o endereço; devolve {id, chave} ou null (assinatura errada, vencida ou id estranho). */
export async function conferirVideo(q: URLSearchParams, segredo: string, agora = Date.now() / 1000): Promise<{ id: string; chave: string } | null> {
  const id = q.get("f") ?? "", chave = q.get("k") ?? "", exp = Number(q.get("e")), s = q.get("s") ?? "";
  if (!/^[A-Za-z0-9_-]{1,200}$/.test(id) || !/^[A-Za-z0-9_-]{0,200}$/.test(chave) || !Number.isFinite(exp) || exp < agora) return null;
  const certo = await hmac(segredo, `${id}|${chave}|${exp}`);
  if (s.length !== certo.length) return null;
  let d = 0;
  for (let i = 0; i < s.length; i++) d |= s.charCodeAt(i) ^ certo.charCodeAt(i);
  return d === 0 ? { id, chave } : null;
}

const PASSAR = ["content-type", "content-length", "content-range", "accept-ranges", "etag", "last-modified"];
/** Repassa o arquivo do Drive (alt=media com a chave da API), com Range. */
export async function repassarVideo(id: string, chave: string, range: string | null, chaveApi: string, buscar: typeof fetch = fetch): Promise<Response> {
  const u = new URL(`https://www.googleapis.com/drive/v3/files/${encodeURIComponent(id)}`);
  u.searchParams.set("alt", "media");
  u.searchParams.set("supportsAllDrives", "true");
  u.searchParams.set("key", chaveApi);
  const h: Record<string, string> = {};
  if (chave) h["X-Goog-Drive-Resource-Keys"] = `${id}/${chave}`;
  if (range && /^bytes=\d+-\d*$/.test(range)) h["Range"] = range;
  const r = await buscar(u, { headers: h });
  if (r.status !== 200 && r.status !== 206) {
    await r.body?.cancel();
    return new Response(`Google Drive respondeu ${r.status}`, { status: r.status === 416 ? 416 : 502 });
  }
  const out = new Headers();
  for (const k of PASSAR) { const v = r.headers.get(k); if (v) out.set(k, v); }
  if (!out.get("accept-ranges")) out.set("accept-ranges", "bytes");
  out.set("cache-control", "private, max-age=3600");
  return new Response(r.body, { status: r.status, headers: out });
}
