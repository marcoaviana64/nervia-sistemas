// Função karaoke-busca com o YouTube imitado. Uso: deno test --allow-env testes/karaoke/busca_test.ts
import { buscar, comLetra, indexar, listar, refDaLista, semEntidades, termo } from "../../supabase/functions/karaoke-busca/index.ts";
const igual = (a: unknown, b: unknown) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${JSON.stringify(a)} ≠ ${JSON.stringify(b)}`); };
let pedidos: URL[] = [];
const yt = (status: number, corpo: unknown) => ((u: URL) => { pedidos.push(u); return Promise.resolve(new Response(JSON.stringify(corpo), { status })); }) as unknown as typeof fetch;
const item = { id: { videoId: "ITDUnWCbFug" }, snippet: { title: "Ca&ccedil;a &amp; Ca&#231;ador &quot;Karaokê&quot;", channelTitle: "Canal" } };

Deno.test("acrescenta karaokê sem repetir", () => { igual(termo("  Fábio  Jr "), "Fábio Jr karaokê com letra"); igual(termo("Pai karaoke"), "Pai karaoke com letra"); igual(termo("Pai karaokê com letra"), "Pai karaokê com letra"); });
Deno.test("entidades", () => igual(semEntidades("a &amp;lt; &#39;b&#39;"), "a &lt; 'b'"));
Deno.test("busca, só vídeos que tocam fora do YouTube, e guarda o resultado", async () => {
  pedidos = [];
  const r = await buscar("caça e caçador", "1", "CH", yt(200, { items: [item, { id: {} }] }));
  igual(r.status, 200); igual((r.corpo.videos as unknown[]).length, 1);
  igual(pedidos[0].searchParams.get("videoEmbeddable"), "true"); igual(pedidos[0].searchParams.get("q"), "caça e caçador karaokê com letra");
  await buscar("Caça e Caçador", "2", "CH", yt(500, {})); igual(pedidos.length, 1);
});
Deno.test("sem chave, texto curto, cota e chave fora da mensagem", async () => {
  igual((await buscar("abc", "1", "", yt(200, {}))).corpo.codigo, "sem_chave");
  igual((await buscar("a", "1", "CH", yt(200, {}))).status, 400);
  igual((await buscar("cota", "1", "CH", yt(403, { error: { errors: [{ reason: "quotaExceeded" }] } }))).corpo.codigo, "cota");
  const r = await buscar("rede", "1", "CHAVESECRETA", (() => Promise.reject(new Error("url key=CHAVESECRETA"))) as unknown as typeof fetch);
  if (JSON.stringify(r).includes("CHAVESECRETA")) throw new Error("vazou a chave");
});
Deno.test("só vídeos com letra; instrumental por último", () => {
  const v = (id: string, titulo: string, canal = "Canal") => ({ id, titulo, canal });
  igual(comLetra([v("1", "Pai (Karaokê)", "Party Tyme - Topic"), v("2", "Pai (Instrumental / Karaokê)"), v("3", "Pai - Clipe oficial"), v("4", "Pai cifra"), v("5", "Pai - Karaokê"),
    v("6", "Pai playback com letra"), v("7", "Pai", "Clubinho do Karaokê")]).map((x) => x.id), ["5", "6", "7", "2"]);
});
Deno.test("link de lista ou canal", () => {
  igual(["https://www.youtube.com/watch?v=-TGQ_2KvHfM&list=PLJn4hP4ODKFwNt61c1HEjI0jd-TsNXvQz&index=1", "https://www.youtube.com/@cante_karaoke/videos", "https://www.youtube.com/c/SuaVozeViol%C3%A3o", "https://youtu.be/CCCCCCCCCCC", "https://www.youtube.com/watch?v=CCCCCCCCCCC&list=RDCCCCCCCCCCC", "%"].map(refDaLista),
    ["PLJn4hP4ODKFwNt61c1HEjI0jd-TsNXvQz", "@cante_karaoke", "@SuaVozeViolão", null, null, null]);
});
Deno.test("lista de um canal: pagina, tira apagado, só áudio e o que não toca fora do YouTube, e guarda", async () => {
  const us: URL[] = [], it = (id: string, canal = "Dono") => ({ snippet: { title: "M " + id, resourceId: { videoId: id.repeat(11) }, videoOwnerChannelTitle: canal } });
  const api = ((u: URL) => { us.push(u); const r = u.pathname.split("/").pop(), p = u.searchParams;
    const c = r === "channels" ? { items: [{ id: "UCabcdefghijkl", snippet: { title: "Cante &amp; Dance" } }] } : r === "playlistItems" ? (p.get("pageToken") ? { items: [it("e")] } : { items: [it("a"), it("b"), it("c", ""), it("d", "X - Topic")], nextPageToken: "P2" })
      : { items: p.get("id")!.split(",").map((id) => ({ id, status: { embeddable: id[0] !== "b" } })) };
    return Promise.resolve(new Response(JSON.stringify(c))); }) as unknown as typeof fetch;
  const r = await listar("https://www.youtube.com/@cante_karaoke/videos", "", "7", "CH", api);
  igual([r.corpo.nome, r.corpo.ref, r.corpo.proxima, (r.corpo.videos as { id: string }[]).map((v) => v.id[0])], ["Cante & Dance", "@cante_karaoke", "", ["a", "e"]]);
  igual([us[0].searchParams.get("forHandle"), us[1].searchParams.get("playlistId")], ["@cante_karaoke", "UUabcdefghijkl"]);
  const n = us.length; await listar("@cante_karaoke", "", "7", "CH", api); igual(us.length, n);
  igual((await listar("@ninguem", "", "7", "CH", yt(200, {}))).corpo.codigo, "nao_achei"); igual((await listar("https://exemplo.com", "", "7", "CH", api)).corpo.codigo, "link");
});
Deno.test("limite por IP", async () => {
  let r; for (let i = 0; i < 41; i++) r = await buscar("musica " + i, "9", "CH", yt(200, { items: [] }));
  igual(r!.corpo.codigo, "limite");
});
Deno.test("lê as listas para a busca: grava por página, pula a que não existe e para na cota", async () => {
  const feito: unknown[] = [], fila = [{ id: 1, ref: "PLsumiuuuuuuuu", pagina: "" }, { id: 2, ref: "PLboaaaaaaaaaa", pagina: "" }, { id: 3, ref: "PLcotaaaaaaaaa", pagina: "" }, { id: 4, ref: "PLnuncaaaaaaaa", pagina: "" }];
  const rpc = (n: string, p?: Record<string, unknown>) => { if (n === "kar_indice_proxima") return Promise.resolve(fila.shift() ?? null); feito.push([n.slice(11), p!.p_id, (p!.p_videos as unknown[])?.length ?? null]); return Promise.resolve(null); };
  const api = ((u: URL) => { const q = u.toString(), r = u.pathname.split("/").pop(); if (q.includes("sumiu") || q.includes("cota")) return Promise.resolve(new Response(JSON.stringify({ error: { errors: [{ reason: q.includes("cota") ? "quotaExceeded" : "playlistNotFound" }] } }), { status: q.includes("cota") ? 403 : 404 }));
    return Promise.resolve(new Response(JSON.stringify(r === "playlistItems" ? { items: [{ snippet: { title: "M", resourceId: { videoId: "aaaaaaaaaaa" }, videoOwnerChannelTitle: "D" } }] } : { items: [{ id: "aaaaaaaaaaa", snippet: { title: "L" }, status: { embeddable: true } }] }))); }) as unknown as typeof fetch;
  igual(await indexar(rpc, "CH", api), 1); igual(feito, [["falha", 1, null], ["gravar", 2, 1], ["falha", 3, null]]); igual(fila.length, 1);
});
