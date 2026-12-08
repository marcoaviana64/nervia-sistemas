// deno test testes/pierre/pierre_mcp_test.ts
import nodeAssert from "node:assert/strict";
const assert = (v: unknown, m?: string) => nodeAssert.ok(v, m);
const assertEquals = (a: unknown, b: unknown) => nodeAssert.deepStrictEqual(a, b);
import { bloqueados, codigoConfere, codigoDoCaminho, ehLeitura, filtrarCorpo, pedeLista } from "../../supabase/functions/_shared/pierre_mcp.ts";

const COD = "a".repeat(64);

Deno.test("código do endereço", () => {
  assertEquals(codigoDoCaminho("/pierre-mcp/" + COD), COD);
  assertEquals(codigoDoCaminho("/functions/v1/pierre-mcp/" + COD + "/"), COD);
  assertEquals(codigoDoCaminho("/pierre-mcp/" + COD + "/.well-known/x"), null);
  assertEquals(codigoDoCaminho("/pierre-mcp"), null);
  assert(codigoConfere(COD, COD));
  assert(!codigoConfere("b".repeat(64), COD));
  assert(!codigoConfere("abc", "abc"), "segredo curto não vale");
  assert(!codigoConfere("", ""));
});

Deno.test("só ferramentas de leitura", () => {
  assert(ehLeitura("getTransactions"));
  assert(ehLeitura("get-transactions"));
  assert(!ehLeitura("deleteSpendingLimit"));
  assert(!ehLeitura("manualUpdate"));
  for (const n of ["showStatement", "getBill", "showAccountSummary", "showCreditCardSummary", "getPierreOneSnapshot", "getBankStatement"]) assert(ehLeitura(n), n);
  assert(!ehLeitura("manualUpdate"));
  assert(!ehLeitura("manageHiddenItems"));
  assertEquals(bloqueados({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "createSpendingLimit" } }), [{ id: 3, nome: "createSpendingLimit" }]);
  assertEquals(bloqueados({ jsonrpc: "2.0", id: 4, method: "tools/call", params: { name: "getBalance" } }), []);
  assertEquals(bloqueados([{ method: "initialize", id: 1 }, { method: "tools/call", id: 2, params: { name: "manageClosingDate" } }]).length, 1);
  assert(pedeLista({ method: "tools/list", id: 1 }));
  assert(!pedeLista({ method: "initialize", id: 1 }));
});

const LISTA = { jsonrpc: "2.0", id: 1, result: { tools: [{ name: "getBalance" }, { name: "deleteSpendingLimit" }, { name: "get-accounts" }] } };

Deno.test("filtra o tools/list em JSON e em SSE", () => {
  const j = JSON.parse(filtrarCorpo(JSON.stringify(LISTA), "application/json"));
  assertEquals(j.result.tools.map((t: { name: string }) => t.name), ["getBalance", "get-accounts"]);
  const sse = "event: message\ndata: " + JSON.stringify(LISTA) + "\n\n";
  const s = filtrarCorpo(sse, "text/event-stream");
  assert(s.startsWith("event: message\ndata: "));
  const d = JSON.parse(s.split("\n")[1].slice(6));
  assertEquals(d.result.tools.length, 2);
  assertEquals(filtrarCorpo("não json", "application/json"), "não json");
});
