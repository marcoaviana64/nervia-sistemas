// Função karaoke-busca com o YouTube imitado. Uso: deno test --allow-env testes/karaoke/busca_test.ts
import { buscar, semEntidades, termo } from "../../supabase/functions/karaoke-busca/index.ts";
const igual = (a: unknown, b: unknown) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${JSON.stringify(a)} ≠ ${JSON.stringify(b)}`); };
let pedidos: URL[] = [];
const yt = (status: number, corpo: unknown) => ((u: URL) => { pedidos.push(u); return Promise.resolve(new Response(JSON.stringify(corpo), { status })); }) as unknown as typeof fetch;
const item = { id: { videoId: "ITDUnWCbFug" }, snippet: { title: "Ca&ccedil;a &amp; Ca&#231;ador &quot;ao vivo&quot;", channelTitle: "Canal" } };

Deno.test("acrescenta karaokê sem repetir", () => { igual(termo("  Fábio  Jr "), "Fábio Jr karaokê"); igual(termo("Pai karaoke"), "Pai karaoke"); });
Deno.test("entidades", () => igual(semEntidades("a &amp;lt; &#39;b&#39;"), "a &lt; 'b'"));
Deno.test("busca, só vídeos que tocam fora do YouTube, e guarda o resultado", async () => {
  pedidos = [];
  const r = await buscar("caça e caçador", "1", "CH", yt(200, { items: [item, { id: {} }] }));
  igual(r.status, 200); igual((r.corpo.videos as unknown[]).length, 1);
  igual(pedidos[0].searchParams.get("videoEmbeddable"), "true"); igual(pedidos[0].searchParams.get("q"), "caça e caçador karaokê");
  await buscar("Caça e Caçador", "2", "CH", yt(500, {})); igual(pedidos.length, 1);
});
Deno.test("sem chave, texto curto, cota e chave fora da mensagem", async () => {
  igual((await buscar("abc", "1", "", yt(200, {}))).corpo.codigo, "sem_chave");
  igual((await buscar("a", "1", "CH", yt(200, {}))).status, 400);
  igual((await buscar("cota", "1", "CH", yt(403, { error: { errors: [{ reason: "quotaExceeded" }] } }))).corpo.codigo, "cota");
  const r = await buscar("rede", "1", "CHAVESECRETA", (() => Promise.reject(new Error("url key=CHAVESECRETA"))) as unknown as typeof fetch);
  if (JSON.stringify(r).includes("CHAVESECRETA")) throw new Error("vazou a chave");
});
Deno.test("limite por IP", async () => {
  let r; for (let i = 0; i < 41; i++) r = await buscar("musica " + i, "9", "CH", yt(200, { items: [] }));
  igual(r!.corpo.codigo, "limite");
});
