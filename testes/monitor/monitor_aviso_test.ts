// Testes da montagem dos e-mails de aviso do Monitor de Links.
// Rodar (na pasta do projeto):  deno test -A testes/monitor/monitor_aviso_test.ts
import nodeAssert from "node:assert/strict";
const assert = (c: unknown, m?: string) => nodeAssert.ok(c, m);
const assertEquals = (a: unknown, b: unknown) => nodeAssert.deepStrictEqual(a, b);
import { duracao, type Evento, LINK_MONITOR, montarAvisos } from "../../supabase/functions/monitor-aviso/index.ts";

const AGORA = new Date("2026-11-04T04:30:00Z"); // 01:30 em Brasília
const base: Evento = {
  queda_id: 1, evento: "caiu", tipo: "link", inicio: "2026-11-04T04:00:37Z", fim: null, local_id: "L1",
  local: "Taquara Recepção", cliente: "Iguardei", equipamento: "RB750", link: "Link via VPN Vogue", operadora: "", emails: ["marco@nervia.com.br"],
};

Deno.test("duração em texto", () => {
  assertEquals([duracao(0.2), duracao(29), duracao(72), duracao(1500)], ["1 min", "29 min", "1h12", "1d 1h"]);
});

Deno.test("queda de link: assunto, horário de Brasília, há quanto tempo e botão do Monitor", () => {
  const [a] = montarAvisos([base], AGORA);
  assertEquals(a.para, "marco@nervia.com.br");
  assertEquals(a.assunto, "🔴 Caiu: Link via VPN Vogue — Taquara Recepção");
  assert(a.html.includes("desde 01:00 (há 29 min)"), "horário e duração");
  assert(a.html.includes("Taquara Recepção · Iguardei · RB750"));
  assert(a.html.includes(LINK_MONITOR));
});

Deno.test("volta: quanto tempo ficou fora", () => {
  const [a] = montarAvisos([{ ...base, evento: "voltou", fim: "2026-11-04T05:12:37Z" }], AGORA);
  assertEquals(a.assunto, "🟢 Voltou: Link via VPN Vogue — Taquara Recepção");
  assert(a.html.includes("ficou fora 1h12 — de 01:00 a 02:12"));
});

Deno.test("roteador sem contato", () => {
  const [a] = montarAvisos([{ ...base, tipo: "sem_contato", link: "" }], AGORA);
  assertEquals(a.assunto, "🔴 Sem contato: Roteador RB750 — Taquara Recepção");
});

Deno.test("um e-mail por destinatário, com todos os avisos dele; texto escapado", () => {
  const evs: Evento[] = [
    base,
    { ...base, queda_id: 2, link: "Claro <fibra>", operadora: "Claro", emails: ["marco@nervia.com.br", "ti@cliente.com"] },
    { ...base, queda_id: 3, evento: "voltou", fim: "2026-11-04T04:20:00Z", emails: ["ti@cliente.com"] },
  ];
  const av = montarAvisos(evs, AGORA);
  assertEquals(av.map((a) => [a.para, a.eventos.map((e) => e.queda_id)]), [["marco@nervia.com.br", [1, 2]], ["ti@cliente.com", [2, 3]]]);
  assertEquals(av[0].assunto, "Monitor de Links: 2 fora do ar");
  assertEquals(av[1].assunto, "Monitor de Links: 1 fora do ar, 1 voltou");
  assert(av[0].html.includes("Claro &lt;fibra&gt; (Claro)") && !av[0].html.includes("<fibra>"));
});

// ---------------------------------------------------------------- alertas da rede (Monitor 1.4)
import { type Alerta } from "../../supabase/functions/monitor-aviso/index.ts";
const alerta: Alerta = {
  evento_id: 9, tipo: "dhcp_clandestino", detalhe: "C8:3A:35:31:D3:50", em: "2026-11-04T04:24:06Z", local_id: "L2",
  local: "Multicenter ADM", cliente: "Multicenter Itaipu", equipamento: "RBAdm", emails: ["marco@nervia.com.br"],
};

Deno.test("dois que voltam no mesmo e-mail: assunto no plural", () => {
  const v = { ...base, evento: "voltou" as const, fim: "2026-11-04T04:20:00Z" };
  assertEquals(montarAvisos([v, { ...v, queda_id: 2 }], AGORA)[0].assunto, "Monitor de Links: 2 voltaram");
});

Deno.test("alerta de DHCP desconhecido: assunto, MAC, horário e o que fazer", () => {
  const [a] = montarAvisos([], AGORA, [alerta]);
  assertEquals(a.assunto, "⚠️ Servidor DHCP desconhecido na rede — Multicenter ADM");
  assert(a.html.includes("MAC do aparelho: <b>C8:3A:35:31:D3:50</b>"), "MAC");
  assert(a.html.includes("às 01:24"), "horário de Brasília");
  assert(a.html.includes("Multicenter ADM · Multicenter Itaipu · roteador RBAdm"));
  assert(a.html.includes("porta WAN") && a.html.includes("a cada 6 horas"));
  assert(!a.html.includes("passa de 5 minutos"), "sem a nota das quedas");
  assertEquals(a.eventos.length + a.alertas.length, 1);
});

Deno.test("queda e alerta no mesmo e-mail; detalhe escapado", () => {
  const av = montarAvisos([base], AGORA, [{ ...alerta, detalhe: "<x>", emails: ["marco@nervia.com.br", "ti@cliente.com"] }]);
  assertEquals(av.map((a) => [a.para, a.eventos.length, a.alertas.length]), [["marco@nervia.com.br", 1, 1], ["ti@cliente.com", 0, 1]]);
  assertEquals(av[0].assunto, "Monitor de Links: 1 fora do ar, 1 alerta da rede");
  assert(av[0].html.includes("&lt;x&gt;") && !av[0].html.includes("<x>"));
});

// ---------------------------------------------------------------- aparelhos monitorados (Monitor 1.6)
const aparelho: Evento = { ...base, tipo: "aparelho", link: "Câmera <entrada>", equipamento: "RBAdm", aparelho_tipo: "camera", ip: "192.168.10.50" };

Deno.test("aparelho fora do ar e de volta: nome, tipo, IP, roteador", () => {
  const [a] = montarAvisos([aparelho], AGORA);
  assertEquals(a.assunto, "🔴 Fora do ar: Câmera <entrada> — Taquara Recepção");
  assert(a.html.includes("câmera · IP 192.168.10.50 · roteador RBAdm") && a.html.includes("Câmera &lt;entrada&gt;"));
  assert(a.html.includes("Aparelho fora do ar") && a.html.includes("confira a energia"));
  const [v] = montarAvisos([{ ...aparelho, evento: "voltou", fim: "2026-11-04T04:20:37Z" }], AGORA);
  assertEquals(v.assunto, "🟢 Voltou: Câmera <entrada> — Taquara Recepção");
  assert(v.html.includes("ficou fora 20 min") && !v.html.includes("confira a energia"));
});

Deno.test("aparelho e link com o mesmo número de queda saem juntos no e-mail", () => {
  const [a] = montarAvisos([base, aparelho], AGORA);
  assertEquals(a.eventos.map((e) => [e.tipo, e.queda_id]), [["link", 1], ["aparelho", 1]]);
  assertEquals(a.assunto, "Monitor de Links: 2 fora do ar");
});
