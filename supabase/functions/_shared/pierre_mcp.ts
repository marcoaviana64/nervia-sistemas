// Ponte do conector do Pierre (finanças pessoais do Marco, uso pessoal, fora da Plataforma).
// O conector do Claude não consegue ligar direto em https://pierre.finance/mcp: o Pierre publica
// /.well-known/oauth-protected-resource sem servidor de OAuth e o registro do conector falha.
// A ponte recebe o MCP sem login, num endereço com um código secreto, e repassa ao Pierre com a
// chave de API guardada em segredo. Só deixa passar ferramentas de LEITURA.

export const PIERRE_MCP = "https://pierre.finance/mcp";

/** Ferramentas de leitura do Pierre (docs.pierre.finance/api-reference/mcp/tools). As outras
 * (alertas de gasto, data de fechamento, sincronização manual, ocultar itens) alteram dados e ficam
 * bloqueadas. Em 12/2026 o servidor passou a oferecer ferramentas que a documentação ainda não lista
 * (extrato, fatura, resumos): os nomes da 2ª linha vieram das descrições das próprias ferramentas do Pierre.
 * Nome novo do Pierre que não está aqui some da lista: o nome dele aparece no log da função ("fora da lista"). */
export const LEITURA = [
  "getAccounts", "getApiKeyInfo", "getBalance", "getBalanceByAccount", "getTransactions",
  "getInstallments", "getBillSummary", "getBills", "listSpendingLimits", "getSpendingLimitTransactions",
  "showStatement", "getBill", "showAccountSummary", "showCreditCardSummary", "getPierreOneSnapshot",
  "getBankStatement", // extrato da conta (nome novo do Pierre, visto no log em 08/12/2026)
];
const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, "");
const LEITURA_N = new Set(LEITURA.map(norm));
export const ehLeitura = (nome: unknown) => typeof nome === "string" && LEITURA_N.has(norm(nome));

/** Comparação em tempo constante do código do endereço. */
export function codigoConfere(enviado: string, segredo: string): boolean {
  if (!segredo || segredo.length < 32 || enviado.length !== segredo.length) return false;
  let d = 0;
  for (let i = 0; i < segredo.length; i++) d |= segredo.charCodeAt(i) ^ enviado.charCodeAt(i);
  return d === 0;
}

/** Código que vem depois de ".../pierre-mcp/" no endereço (nada mais depois dele). */
export function codigoDoCaminho(caminho: string): string | null {
  const m = caminho.match(/\/pierre-mcp\/([A-Za-z0-9_-]+)\/?$/);
  return m ? m[1] : null;
}

type Msg = { jsonrpc?: string; id?: unknown; method?: string; params?: { name?: unknown } };

/** Pedidos tools/call de ferramenta que não é de leitura → resposta de erro JSON-RPC, sem repassar. */
export function bloqueados(corpo: unknown): { id: unknown; nome: string }[] {
  const lista = (Array.isArray(corpo) ? corpo : [corpo]) as Msg[];
  return lista
    .filter((m) => m && m.method === "tools/call" && !ehLeitura(m.params?.name))
    .map((m) => ({ id: m.id ?? null, nome: String(m.params?.name ?? "") }));
}

export const pedeLista = (corpo: unknown) =>
  (Array.isArray(corpo) ? corpo : [corpo]).some((m) => (m as Msg)?.method === "tools/list");

/** Tira da resposta do tools/list as ferramentas que não são de leitura. */
export function filtrarMensagem(m: unknown): unknown {
  const r = (m as { result?: { tools?: { name?: string }[] } })?.result;
  if (r && Array.isArray(r.tools)) {
    const fora = r.tools.filter((t) => !ehLeitura(t?.name)).map((t) => String(t?.name ?? ""));
    if (fora.length) console.log("pierre-mcp: ferramentas fora da lista de leitura:", fora.join(", "));
    r.tools = r.tools.filter((t) => ehLeitura(t?.name));
  }
  return m;
}

/** Filtra um corpo de resposta JSON ou SSE (text/event-stream). Texto que não é JSON passa como veio. */
export function filtrarCorpo(texto: string, tipo: string): string {
  if (tipo.includes("text/event-stream")) {
    return texto.split("\n").map((l) => {
      if (!l.startsWith("data:")) return l;
      const dado = l.slice(5).trim();
      try {
        const j = JSON.parse(dado);
        return "data: " + JSON.stringify(Array.isArray(j) ? j.map(filtrarMensagem) : filtrarMensagem(j));
      } catch { return l; }
    }).join("\n");
  }
  try {
    const j = JSON.parse(texto);
    return JSON.stringify(Array.isArray(j) ? j.map(filtrarMensagem) : filtrarMensagem(j));
  } catch { return texto; }
}

export const CABECALHOS_IDA = ["content-type", "accept", "mcp-session-id", "mcp-protocol-version", "last-event-id"];
export const CABECALHOS_VOLTA = ["content-type", "mcp-session-id", "mcp-protocol-version", "cache-control"];
