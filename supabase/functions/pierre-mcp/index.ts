// Ponte MCP do Pierre (uso pessoal do Marco). Endereço: /functions/v1/pierre-mcp/<PIERRE_PONTE_CODIGO>.
// Segredos: PIERRE_API_KEY (chave "sk-…" do Pierre) e PIERRE_PONTE_CODIGO (64 hex, o "login" do endereço).
// Sem login de propósito (o conector personalizado do Claude não aceita cabeçalho): quem tem o
// endereço lê as finanças, então ele fica só nas configurações de conector do Marco. Só leitura.
import {
  bloqueados, CABECALHOS_IDA, CABECALHOS_VOLTA, codigoConfere, codigoDoCaminho, filtrarCorpo, pedeLista, PIERRE_MCP,
} from "../_shared/pierre_mcp.ts";

const CHAVE = Deno.env.get("PIERRE_API_KEY") ?? "";
const CODIGO = Deno.env.get("PIERRE_PONTE_CODIGO") ?? "";

const naoEncontrado = () => new Response("Not found", { status: 404 });

Deno.serve(async (req) => {
  const codigo = codigoDoCaminho(new URL(req.url).pathname);
  if (!codigo || !codigoConfere(codigo, CODIGO)) return naoEncontrado();
  if (!CHAVE) return new Response("Ponte sem a chave do Pierre (segredo PIERRE_API_KEY)", { status: 503 });
  if (!["GET", "POST", "DELETE"].includes(req.method)) return new Response(null, { status: 405, headers: { Allow: "GET, POST, DELETE" } });

  const ida = new Headers({ Authorization: `Bearer ${CHAVE}` });
  for (const h of CABECALHOS_IDA) { const v = req.headers.get(h); if (v) ida.set(h, v); }

  let corpo: string | undefined;
  let filtrar = false;
  if (req.method === "POST") {
    corpo = await req.text();
    let j: unknown = null;
    try { j = JSON.parse(corpo); } catch { /* não é JSON: o Pierre responde */ }
    const b = j ? bloqueados(j) : [];
    if (b.length) {
      const erros = b.map((x) => ({ jsonrpc: "2.0", id: x.id, error: { code: -32601, message: `Ferramenta "${x.nome}" bloqueada na ponte: só leitura.` } }));
      return new Response(JSON.stringify(Array.isArray(j) ? erros : erros[0]), { status: 200, headers: { "content-type": "application/json" } });
    }
    filtrar = !!j && pedeLista(j);
  }

  const r = await fetch(PIERRE_MCP, { method: req.method, headers: ida, body: corpo });
  const volta = new Headers();
  for (const h of CABECALHOS_VOLTA) { const v = r.headers.get(h); if (v) volta.set(h, v); }
  // Nunca repassa WWW-Authenticate: ele faria o Claude procurar um login de OAuth que não existe.
  if (r.status === 401 || r.status === 403) {
    return new Response(JSON.stringify({ error: "O Pierre recusou a chave (confira o segredo PIERRE_API_KEY e a assinatura)." }), { status: 502, headers: { "content-type": "application/json" } });
  }
  if (!filtrar) return new Response(r.body, { status: r.status, headers: volta });
  const texto = await r.text();
  return new Response(filtrarCorpo(texto, r.headers.get("content-type") ?? ""), { status: r.status, headers: volta });
});
