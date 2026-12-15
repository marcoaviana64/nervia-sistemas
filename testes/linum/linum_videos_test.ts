// Sistema Linum 3.17 — endereço assinado do vídeo e repasse do Drive com Range (sem rede: o Drive é imitado).
// Uso: deno test testes/linum/linum_videos_test.ts
import { assertEquals, assert } from "jsr:@std/assert@1";
import { assinarVideo, conferirVideo, repassarVideo } from "../../supabase/functions/_shared/linum_videos.ts";

const S = "segredo-de-teste";
Deno.test("assinado confere; mexer em qualquer parte ou vencer recusa", async () => {
  const exp = Math.floor(Date.now() / 1000) + 60;
  const q = await assinarVideo("abc_123", "rk-1", exp, S);
  assertEquals(await conferirVideo(q, S), { id: "abc_123", chave: "rk-1" });
  for (const [k, v] of [["f", "outro"], ["k", ""], ["e", String(exp + 1)], ["s", "0".repeat(64)]]) {
    const q2 = new URLSearchParams(q); q2.set(k, v);
    assertEquals(await conferirVideo(q2, S), null, `mudou ${k}`);
  }
  assertEquals(await conferirVideo(q, "outro-segredo"), null);
  assertEquals(await conferirVideo(q, S, exp + 1), null, "vencido");
  const sem = await assinarVideo("abc", "", exp, S);
  assert(!sem.has("k"));
  assertEquals(await conferirVideo(sem, S), { id: "abc", chave: "" });
});

Deno.test("repasse leva a chave da API, a resource key e o Range; devolve 206 com os cabeçalhos", async () => {
  let pedido: { url: string; h: Record<string, string> } | null = null;
  const falso = ((u: URL, o: RequestInit) => {
    pedido = { url: String(u), h: o.headers as Record<string, string> };
    return Promise.resolve(new Response("abc", { status: 206, headers: { "content-type": "video/mp4", "content-range": "bytes 0-2/10", "content-length": "3" } }));
  }) as unknown as typeof fetch;
  const r = await repassarVideo("ID1", "rk", "bytes=0-2", "CHAVE", falso);
  assertEquals(r.status, 206);
  assertEquals(r.headers.get("content-type"), "video/mp4");
  assertEquals(r.headers.get("content-range"), "bytes 0-2/10");
  assertEquals(r.headers.get("accept-ranges"), "bytes");
  assertEquals(await r.text(), "abc");
  assert(pedido!.url.includes("/files/ID1?alt=media") && pedido!.url.includes("key=CHAVE"));
  assertEquals(pedido!.h["Range"], "bytes=0-2");
  assertEquals(pedido!.h["X-Goog-Drive-Resource-Keys"], "ID1/rk");
});

Deno.test("Drive recusando vira 502 (o navegador volta para o player do Drive)", async () => {
  const falso = (() => Promise.resolve(new Response("{}", { status: 403 }))) as unknown as typeof fetch;
  assertEquals((await repassarVideo("ID1", "", null, "CHAVE", falso)).status, 502);
});
