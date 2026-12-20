// NFC-e (modelo 65) do Sistema Linum: montagem do XML 4.00, assinatura, QR Code v3, autorização e cancelamento na SVRS.
//
// Regras conferidas nas fontes oficiais em 01/12/2026 (ver CLAUDE.md, "Requisitos e limites conhecidos" → NFC-e):
// - o RJ autoriza a NFC-e na SEFAZ Virtual do RS (SVRS); endereços em dfe-portal.svrs.rs.gov.br/Nfce/Servicos;
// - NFC-e só em lote de 1 nota, resposta síncrona (indSinc=1) — NT 2023.002 e NT 2025.001;
// - QR Code versão 3 (NT 2025.001): na emissão normal p=<chave>|3|<tpAmb>, SEM CSC;
// - dhEmi no máximo ~5 min antes da autorização (NT 2025.001, 02.4): a nota é montada na hora do envio;
// - pagamento: tabela nacional de meios (03/04 cartão com grupo card; 17 Pix dinâmico com card; 21 crédito em loja);
// - homologação: 1º item e destinatário com o texto "...EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL";
// - o servidor da SVRS pede o certificado do cliente no próprio handshake (sem renegociação, ao contrário do
//   www1.nfe.fazenda.gov.br) e é assinado pela AC Raiz Brasileira v10 (ICP-Brasil): o Deno fala direto, sem a ponte,
//   desde que a raiz v10 vá em caCerts (icp_brasil.ts).
// Tudo aqui é puro (sem banco e sem rede, exceto a função `enviar`), para os testes.
import { type CertGuardado, certificadoDerB64, chaveDeAssinatura } from "./certificado.ts";
import * as X from "./xml.ts";

const NS = "http://www.portalfiscal.inf.br/nfe";
const DS = "http://www.w3.org/2000/09/xmldsig#";
const C14N = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315";
const SOAP = "http://www.w3.org/2003/05/soap-envelope";

export const HOMOLOG_TEXTO = "NOTA FISCAL EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL";
export const HOMOLOG_DEST = "NF-E EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL";

/** Serviços da SVRS (NFC-e), por ambiente (1 = produção, 2 = homologação). */
export const SVRS = {
  1: {
    autorizacao: "https://nfce.svrs.rs.gov.br/ws/NfeAutorizacao/NFeAutorizacao4.asmx",
    consulta: "https://nfce.svrs.rs.gov.br/ws/NfeConsulta/NfeConsulta4.asmx",
    status: "https://nfce.svrs.rs.gov.br/ws/NfeStatusServico/NfeStatusServico4.asmx",
    evento: "https://nfce.svrs.rs.gov.br/ws/recepcaoevento/recepcaoevento4.asmx",
    inutilizacao: "https://nfce.svrs.rs.gov.br/ws/nfeinutilizacao/nfeinutilizacao4.asmx",
  },
  2: {
    autorizacao: "https://nfce-homologacao.svrs.rs.gov.br/ws/NfeAutorizacao/NFeAutorizacao4.asmx",
    consulta: "https://nfce-homologacao.svrs.rs.gov.br/ws/NfeConsulta/NfeConsulta4.asmx",
    status: "https://nfce-homologacao.svrs.rs.gov.br/ws/NfeStatusServico/NfeStatusServico4.asmx",
    evento: "https://nfce-homologacao.svrs.rs.gov.br/ws/recepcaoevento/recepcaoevento4.asmx",
    inutilizacao: "https://nfce-homologacao.svrs.rs.gov.br/ws/nfeinutilizacao/nfeinutilizacao4.asmx",
  },
} as const;
export type Ambiente = 1 | 2;

/** Forma de pagamento do Linum → tPag da tabela nacional (versão de 04/03/2026). */
export const TPAG: Record<string, string> = {
  dinheiro: "01", cheque: "02", credito: "03", debito: "04", pix: "17", credito_loja: "21", outro: "99",
};
/** tPag que exigem o grupo card (RV YA04-10: 03, 04 e 17). Maquininha não integrada ao sistema = tpIntegra 2. */
const COM_CARD = new Set(["03", "04", "17"]);

export interface Emitente {
  cnpj: string; ie: string; razao: string; fantasia: string;
  logradouro: string; numero: string; complemento: string; bairro: string;
  cod_municipio: string; municipio: string; uf: string; cep: string; fone: string;
  crt: string;   // 1 = Simples Nacional
}
/** cfop = produção própria (roupas, 5101); cfop_revenda = mercadoria comprada para revender (bolsas, bijuteria, 5102). */
export interface Fiscal { cfop: string; cfop_revenda?: string; csosn: string; origem: string }
export interface ItemVenda {
  codigo: string; descricao: string; ncm: string; cest: string;
  quantidade: number; preco_tabela: number; valor_total: number;   // valor_total = depois do desconto do próprio item
  revenda?: boolean;                                                  // classificação marcada como revenda → CFOP de revenda
  ibpt?: Aliquotas | null;                                            // alíquotas aproximadas do NCM (tabela do IBPT), em %
}
/** Carga tributária aproximada (Lei 12.741/2012), em %, da tabela do IBPT para o NCM: federal já escolhida pela origem. */
export interface Aliquotas { federal: number; estadual: number; municipal: number }
export interface PagVenda { forma: string; valor: number }
export interface DadosNFCe {
  ambiente: Ambiente; serie: number; numero: number; cnf: string; dhEmi: string;
  emit: Emitente; fiscal: Fiscal;
  url_qrcode: string; url_chave: string;
  dest_cpf: string;
  itens: ItemVenda[];
  desconto_geral: number;          // desconto sobre a venda toda (rateado nos itens)
  pagamentos: PagVenda[];
  resp_tec: { cnpj: string; contato: string; email: string; fone: string } | null;
  info_adicional: string;
  ibpt?: { fonte: string; chave: string; versao: string } | null;   // sem tabela = nota sem os tributos aproximados (só homologação)
}

// ------------------------------------------------------------------ utilidades
const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const so = (s: string) => String(s ?? "").replace(/\D/g, "");
/** Texto para o XML: sem quebras nem espaços repetidos (o schema recusa espaço no começo/fim). */
/** O schema só aceita Latin-1 ([ -ÿ]): travessão, aspas curvas etc. viram o equivalente simples; o resto sai. */
export function latin1(s: string): string {
  return String(s ?? "").normalize("NFC").replace(/[\u2010-\u2015\u2212]/g, "-").replace(/[\u2018\u2019\u201A\u2032]/g, "'")
    .replace(/[\u201C\u201D\u201E\u2033]/g, '"').replace(/\u2026/g, "...").replace(/[^\u0020-\u00FF]/g, " ");
}
const txt = (s: string, max: number) => esc(latin1(s).replace(/\s+/g, " ").trim().slice(0, max).trim());
const v2 = (n: number) => (Math.round(n * 100) / 100).toFixed(2);
const cent = (n: number) => Math.round(n * 100);
function b64(buf: ArrayBuffer): string {
  let s = "";
  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
  return btoa(s);
}

/** Dígito verificador da chave (módulo 11, pesos 2..9 da direita para a esquerda; resto 0 ou 1 → 0). */
export function dvChave(base43: string): number {
  let soma = 0, peso = 2;
  for (let i = base43.length - 1; i >= 0; i--) {
    soma += Number(base43[i]) * peso;
    peso = peso === 9 ? 2 : peso + 1;
  }
  const r = soma % 11;
  return r < 2 ? 0 : 11 - r;
}

export function montarChave(cuf: number, dhEmi: string, cnpj: string, serie: number, numero: number, cnf: string, tpEmis = 1): string {
  const aamm = dhEmi.slice(2, 4) + dhEmi.slice(5, 7);
  const base = String(cuf) + aamm + so(cnpj).padStart(14, "0") + "65" + String(serie).padStart(3, "0") +
    String(numero).padStart(9, "0") + String(tpEmis) + cnf.padStart(8, "0");
  if (base.length !== 43) throw new Error("Chave de acesso com tamanho errado");
  return base + dvChave(base);
}

/** cNF: 8 dígitos aleatórios, diferente do número da nota (regra do MOC). */
export function gerarCNF(numero: number): string {
  for (;;) {
    const n = crypto.getRandomValues(new Uint32Array(1))[0] % 100_000_000;
    const s = String(n).padStart(8, "0");
    if (Number(s) !== numero && !/^(\d)\1{7}$/.test(s)) return s;
  }
}

/** Data e hora de Brasília (UTC−3, sem horário de verão desde 2019) no formato AAAA-MM-DDThh:mm:ss-03:00. */
export function dhBrasilia(agora = Date.now()): string {
  return new Date(agora - 3 * 3600_000).toISOString().slice(0, 19) + "-03:00";
}

/** Rateia o desconto geral nos itens (proporcional ao valor de cada um; o último fica com a diferença dos centavos).
 *  Devolve, por item, vProd (preço de tabela × quantidade), vDesc (desconto do item + parte do geral) e vUn (preço unitário da nota).
 *  Peça vendida ACIMA do preço de tabela (Linum 3.25: o cadastro estava com o preço antigo e a vendedora cobrou o atual) sai na
 *  nota pelo preço cobrado, sem desconto negativo: vUn = valor da peça ÷ quantidade. */
export function ratear(itens: ItemVenda[], descontoGeral: number): { vProd: number; vDesc: number; vUn: number }[] {
  const base = itens.map((i) => cent(i.valor_total));
  const totalBase = base.reduce((a, b) => a + b, 0);
  const geral = cent(descontoGeral);
  if (geral < 0 || geral > totalBase) throw new Error("Desconto geral maior que o valor das peças");
  let usado = 0;
  return itens.map((it, k) => {
    const parte = k === itens.length - 1 ? geral - usado : Math.floor((geral * base[k]) / (totalBase || 1));
    usado += parte;
    const tabela = cent(it.preco_tabela) * it.quantidade, acima = base[k] > tabela;
    const vProd = acima ? base[k] : tabela;
    const vDesc = vProd - base[k] + parte;
    if (vDesc < 0) throw new Error(`A peça ${it.codigo} saiu por mais que o preço de tabela; confira a venda`);
    return { vProd: vProd / 100, vDesc: vDesc / 100, vUn: acima ? vProd / 100 / it.quantidade : it.preco_tabela };
  });
}

/** Tributos aproximados por item (Lei 12.741/2012): valor líquido da peça × alíquota de cada ente, arredondado por item.
 *  Devolve null quando a nota sai sem a tabela do IBPT. */
export function tributos(d: DadosNFCe, rat = ratear(d.itens, d.desconto_geral)) {
  if (!d.ibpt) return null;
  const itens = d.itens.map((it, k) => {
    const a = it.ibpt;
    if (!a) throw new Error(`A tabela do IBPT não tem o NCM ${so(it.ncm)} (peça ${it.codigo}): importe a tabela nova em Configurar NFC-e`);
    const base = cent(rat[k].vProd) - cent(rat[k].vDesc);
    const f = Math.round((base * a.federal) / 100), e = Math.round((base * a.estadual) / 100), m = Math.round((base * a.municipal) / 100);
    return { federal: f / 100, estadual: e / 100, municipal: m / 100, total: (f + e + m) / 100 };
  });
  const soma = (c: "federal" | "estadual" | "municipal" | "total") => itens.reduce((x, i) => x + cent(i[c]), 0) / 100;
  return { itens, federal: soma("federal"), estadual: soma("estadual"), municipal: soma("municipal"), total: soma("total") };
}
const brl = (n: number) => v2(n).replace(".", ",");

/** Venda com crédito de troca/devolução (2.80, decisão do Marco): a peça devolvida já teve nota na compra original, então a nota
 *  sai só da diferença paga — o crédito usado vira DESCONTO (soma ao desconto geral) e o pagamento "crédito em loja" sai da nota.
 *  Venda paga inteira com crédito não tem nota (recusada antes, no banco). */
export function creditoComoDesconto(descontoGeral: number, creditoUsado: number, pagamentos: PagVenda[]) {
  const cred = Math.max(0, cent(creditoUsado || 0));
  if (!cred) return { desconto_geral: descontoGeral, pagamentos, texto: "" };
  return {
    desconto_geral: (cent(descontoGeral || 0) + cred) / 100,
    pagamentos: pagamentos.filter((p) => p.forma !== "credito_loja"),
    texto: `Desconto de R$ ${v2(cred / 100).replace(".", ",")} referente a credito de troca/devolucao (peca ja faturada na compra original)`,
  };
}

// ------------------------------------------------------------------ montagem
export interface NFCeMontada { chave: string; infNFe: string; vNF: number; qrCode: string; urlChave: string; vTotTrib: number | null }

/** Monta o infNFe já na forma canônica do C14N (sem espaços entre tags, atributos em ordem, texto escapado). */
export function montarInfNFe(d: DadosNFCe): NFCeMontada {
  if (!d.itens.length) throw new Error("A venda não tem peças");
  const e = d.emit;
  for (const [campo, valor] of [["CNPJ", e.cnpj], ["Inscrição estadual", e.ie], ["Razão social", e.razao], ["Logradouro", e.logradouro],
    ["Número", e.numero], ["Bairro", e.bairro], ["Código do município (IBGE)", e.cod_municipio], ["Município", e.municipio], ["CEP", e.cep]]) {
    if (!String(valor ?? "").trim()) throw new Error(`Configuração da NFC-e incompleta: falta ${campo} do emitente`);
  }
  if (e.uf !== "RJ") throw new Error("Por enquanto a NFC-e do Linum só sai pelo RJ");
  const cuf = 33;
  const chave = montarChave(cuf, d.dhEmi, e.cnpj, d.serie, d.numero, d.cnf);
  const homolog = d.ambiente === 2;

  const rat = ratear(d.itens, d.desconto_geral);
  const trib = tributos(d, rat);
  const det = d.itens.map((it, k) => {
    const ncm = so(it.ncm);
    if (ncm.length !== 8) throw new Error(`A peça ${it.codigo} (${it.descricao}) está sem NCM: classifique em Produtos → Editar peça`);
    const xProd = homolog && k === 0 ? HOMOLOG_TEXTO : txt(it.descricao, 120);
    const q = it.quantidade;
    const prod =
      `<cProd>${txt(it.codigo || "SEM CODIGO", 60)}</cProd><cEAN>SEM GTIN</cEAN><xProd>${xProd}</xProd><NCM>${ncm}</NCM>` +
      (so(it.cest).length === 7 ? `<CEST>${so(it.cest)}</CEST>` : "") +
      `<CFOP>${so(it.revenda ? (d.fiscal.cfop_revenda || "5102") : d.fiscal.cfop)}</CFOP><uCom>UN</uCom><qCom>${q.toFixed(4)}</qCom><vUnCom>${rat[k].vUn.toFixed(10)}</vUnCom>` +
      `<vProd>${v2(rat[k].vProd)}</vProd><cEANTrib>SEM GTIN</cEANTrib><uTrib>UN</uTrib><qTrib>${q.toFixed(4)}</qTrib>` +
      `<vUnTrib>${rat[k].vUn.toFixed(10)}</vUnTrib>` + (rat[k].vDesc > 0 ? `<vDesc>${v2(rat[k].vDesc)}</vDesc>` : "") + `<indTot>1</indTot>`;
    const csosn = so(d.fiscal.csosn);
    if (!["102", "103", "300", "400"].includes(csosn)) throw new Error(`CSOSN ${csosn} ainda não tratado pelo Linum (use 102)`);
    const imposto = `<ICMS><ICMSSN102><orig>${so(d.fiscal.origem) || "0"}</orig><CSOSN>${csosn}</CSOSN></ICMSSN102></ICMS>`;
    const vTot = trib ? `<vTotTrib>${v2(trib.itens[k].total)}</vTotTrib>` : "";
    return `<det nItem="${k + 1}"><prod>${prod}</prod><imposto>${vTot}${imposto}</imposto></det>`;
  }).join("");

  const vProd = rat.reduce((a, r) => a + cent(r.vProd), 0) / 100;
  const vDesc = rat.reduce((a, r) => a + cent(r.vDesc), 0) / 100;
  const vNF = (cent(vProd) - cent(vDesc)) / 100;

  // pagamentos: soma tem de dar o total; troco quando passar (dinheiro)
  const pags = d.pagamentos.filter((p) => cent(p.valor) > 0);
  if (!pags.length) throw new Error("A venda não tem pagamento");
  const somaPag = pags.reduce((a, p) => a + cent(p.valor), 0);
  if (somaPag < cent(vNF)) throw new Error(`Pagamentos (R$ ${v2(somaPag / 100)}) menores que o total da nota (R$ ${v2(vNF)})`);
  const detPag = pags.map((p) => {
    const t = TPAG[p.forma];
    if (!t) throw new Error(`Forma de pagamento "${p.forma}" sem código na tabela da NFC-e`);
    return `<detPag><tPag>${t}</tPag>` + (t === "99" ? `<xPag>Outros</xPag>` : "") + `<vPag>${v2(p.valor)}</vPag>` +
      (COM_CARD.has(t) ? `<card><tpIntegra>2</tpIntegra></card>` : "") + `</detPag>`;
  }).join("");
  const troco = somaPag - cent(vNF);

  const cpf = so(d.dest_cpf);
  if (cpf && cpf.length !== 11) throw new Error("CPF da cliente inválido");
  const dest = cpf ? `<dest><CPF>${cpf}</CPF>` + (homolog ? `<xNome>${HOMOLOG_DEST}</xNome>` : "") + `<indIEDest>9</indIEDest></dest>` : "";

  const ide =
    `<ide><cUF>${cuf}</cUF><cNF>${d.cnf}</cNF><natOp>VENDA</natOp><mod>65</mod><serie>${d.serie}</serie><nNF>${d.numero}</nNF>` +
    `<dhEmi>${d.dhEmi}</dhEmi><tpNF>1</tpNF><idDest>1</idDest><cMunFG>${so(e.cod_municipio)}</cMunFG><tpImp>4</tpImp><tpEmis>1</tpEmis>` +
    `<cDV>${chave.slice(-1)}</cDV><tpAmb>${d.ambiente}</tpAmb><finNFe>1</finNFe><indFinal>1</indFinal><indPres>1</indPres>` +
    `<indIntermed>0</indIntermed><procEmi>0</procEmi><verProc>Nervia Linum 1.0</verProc></ide>`;
  const emit =
    `<emit><CNPJ>${so(e.cnpj)}</CNPJ><xNome>${txt(e.razao, 60)}</xNome>` + (e.fantasia ? `<xFant>${txt(e.fantasia, 60)}</xFant>` : "") +
    `<enderEmit><xLgr>${txt(e.logradouro, 60)}</xLgr><nro>${txt(e.numero, 60)}</nro>` + (e.complemento ? `<xCpl>${txt(e.complemento, 60)}</xCpl>` : "") +
    `<xBairro>${txt(e.bairro, 60)}</xBairro><cMun>${so(e.cod_municipio)}</cMun><xMun>${txt(e.municipio, 60)}</xMun><UF>${e.uf}</UF>` +
    `<CEP>${so(e.cep)}</CEP><cPais>1058</cPais><xPais>BRASIL</xPais>` + (so(e.fone).length >= 6 ? `<fone>${so(e.fone)}</fone>` : "") +
    `</enderEmit><IE>${so(e.ie)}</IE><CRT>${so(e.crt) || "1"}</CRT></emit>`;
  const zeros = (tags: string[]) => tags.map((t) => `<${t}>0.00</${t}>`).join("");
  const total =
    `<total><ICMSTot>${zeros(["vBC", "vICMS", "vICMSDeson", "vFCP", "vBCST", "vST", "vFCPST", "vFCPSTRet"])}` +
    `<vProd>${v2(vProd)}</vProd>${zeros(["vFrete", "vSeg"])}<vDesc>${v2(vDesc)}</vDesc>` +
    `${zeros(["vII", "vIPI", "vIPIDevol", "vPIS", "vCOFINS", "vOutro"])}<vNF>${v2(vNF)}</vNF>` +
    (trib ? `<vTotTrib>${v2(trib.total)}</vTotTrib>` : "") + `</ICMSTot></total>`;
  const pag = `<pag>${detPag}` + (troco > 0 ? `<vTroco>${v2(troco / 100)}</vTroco>` : "") + `</pag>`;
  // Lei 12.741/2012: valor aproximado dos tributos por ente, com a fonte e a chave da tabela do IBPT
  const tribTexto = trib && d.ibpt ? `Trib aprox R$ ${brl(trib.federal)} Federal, R$ ${brl(trib.estadual)} Estadual e R$ ${brl(trib.municipal)} ` +
    `Municipal. Fonte: ${d.ibpt.fonte || "IBPT"} ${d.ibpt.chave}`.trim() : "";
  const infCpl = [txt(d.info_adicional, 1700), txt(tribTexto, 250)].filter(Boolean).join(" - ");
  const inf = infCpl ? `<infAdic><infCpl>${infCpl}</infCpl></infAdic>` : "";
  const rt = d.resp_tec;
  const resp = rt ? `<infRespTec><CNPJ>${so(rt.cnpj)}</CNPJ><xContato>${txt(rt.contato, 60)}</xContato><email>${txt(rt.email, 60)}</email>` +
    `<fone>${so(rt.fone)}</fone></infRespTec>` : "";

  const corpo = ide + emit + dest + det + total + `<transp><modFrete>9</modFrete></transp>` + pag + inf + resp;
  const infNFe = `<infNFe xmlns="${NS}" Id="NFe${chave}" versao="4.00">${corpo}</infNFe>`;
  const qrCode = `${d.url_qrcode}?p=${chave}|3|${d.ambiente}`;
  return { chave, infNFe, vNF, qrCode, urlChave: d.url_chave, vTotTrib: trib ? trib.total : null };
}

/** Assina o infNFe (XMLDSig enveloped, C14N inclusiva, RSA-SHA1 — padrão da NF-e 4.00) e devolve o <NFe> completo. */
export async function assinarNFe(g: CertGuardado, m: NFCeMontada): Promise<string> {
  const key = await chaveDeAssinatura(g);
  const digest = b64(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(m.infNFe)));
  const si =
    `<CanonicalizationMethod Algorithm="${C14N}"></CanonicalizationMethod>` +
    `<SignatureMethod Algorithm="${DS}rsa-sha1"></SignatureMethod>` +
    `<Reference URI="#NFe${m.chave}"><Transforms>` +
    `<Transform Algorithm="${DS}enveloped-signature"></Transform>` +
    `<Transform Algorithm="${C14N}"></Transform></Transforms>` +
    `<DigestMethod Algorithm="${DS}sha1"></DigestMethod><DigestValue>${digest}</DigestValue></Reference>`;
  const sig = b64(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`<SignedInfo xmlns="${DS}">${si}</SignedInfo>`)));
  // no documento o infNFe herda o xmlns do <NFe> (a forma canônica é a mesma)
  const noDoc = m.infNFe.replace(`<infNFe xmlns="${NS}" `, "<infNFe ");
  return `<NFe xmlns="${NS}">${noDoc}<infNFeSupl><qrCode>${esc(m.qrCode)}</qrCode><urlChave>${esc(m.urlChave)}</urlChave></infNFeSupl>` +
    `<Signature xmlns="${DS}"><SignedInfo>${si}</SignedInfo><SignatureValue>${sig}</SignatureValue>` +
    `<KeyInfo><X509Data><X509Certificate>${certificadoDerB64(g)}</X509Certificate></X509Data></KeyInfo></Signature></NFe>`;
}

// ------------------------------------------------------------------ envelopes SOAP
const soap = (servico: string, dados: string) =>
  `<?xml version="1.0" encoding="utf-8"?><soap12:Envelope xmlns:soap12="${SOAP}"><soap12:Body>` +
  `<nfeDadosMsg xmlns="http://www.portalfiscal.inf.br/nfe/wsdl/${servico}">${dados}</nfeDadosMsg></soap12:Body></soap12:Envelope>`;
const cabecalho = (servico: string, metodo: string) => ({
  "Content-Type": `application/soap+xml; charset=utf-8; action="http://www.portalfiscal.inf.br/nfe/wsdl/${servico}/${metodo}"`,
});

export function envelopeAutorizacao(nfe: string, idLote: string) {
  return { corpo: soap("NFeAutorizacao4", `<enviNFe xmlns="${NS}" versao="4.00"><idLote>${idLote}</idLote><indSinc>1</indSinc>${nfe}</enviNFe>`),
    headers: cabecalho("NFeAutorizacao4", "nfeAutorizacaoLote") };
}
export function envelopeStatus(ambiente: Ambiente) {
  return { corpo: soap("NFeStatusServico4", `<consStatServ xmlns="${NS}" versao="4.00"><tpAmb>${ambiente}</tpAmb><cUF>33</cUF><xServ>STATUS</xServ></consStatServ>`),
    headers: cabecalho("NFeStatusServico4", "nfeStatusServicoNF") };
}
export function envelopeConsulta(ambiente: Ambiente, chave: string) {
  return { corpo: soap("NFeConsultaProtocolo4", `<consSitNFe xmlns="${NS}" versao="4.00"><tpAmb>${ambiente}</tpAmb><xServ>CONSULTAR</xServ><chNFe>${chave}</chNFe></consSitNFe>`),
    headers: cabecalho("NFeConsultaProtocolo4", "nfeConsultaNF") };
}

/** Evento de cancelamento (110111): justificativa de 15 a 255 caracteres, com o protocolo da autorização. */
export async function envelopeCancelamento(g: CertGuardado, ambiente: Ambiente, cnpj: string, chave: string, protocolo: string,
  justificativa: string, agora = Date.now()) {
  const just = String(justificativa ?? "").replace(/\s+/g, " ").trim();
  if (just.length < 15) throw new Error("A justificativa do cancelamento precisa de pelo menos 15 caracteres");
  const id = `ID110111${chave}01`;
  const corpo = `<cOrgao>33</cOrgao><tpAmb>${ambiente}</tpAmb><CNPJ>${so(cnpj)}</CNPJ><chNFe>${chave}</chNFe>` +
    `<dhEvento>${dhBrasilia(agora - 30_000)}</dhEvento><tpEvento>110111</tpEvento><nSeqEvento>1</nSeqEvento><verEvento>1.00</verEvento>` +
    `<detEvento versao="1.00"><descEvento>Cancelamento</descEvento><nProt>${so(protocolo)}</nProt><xJust>${txt(just, 255)}</xJust></detEvento>`;
  const canon = `<infEvento xmlns="${NS}" Id="${id}">${corpo}</infEvento>`;
  const key = await chaveDeAssinatura(g);
  const digest = b64(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(canon)));
  const si =
    `<CanonicalizationMethod Algorithm="${C14N}"></CanonicalizationMethod><SignatureMethod Algorithm="${DS}rsa-sha1"></SignatureMethod>` +
    `<Reference URI="#${id}"><Transforms><Transform Algorithm="${DS}enveloped-signature"></Transform><Transform Algorithm="${C14N}"></Transform>` +
    `</Transforms><DigestMethod Algorithm="${DS}sha1"></DigestMethod><DigestValue>${digest}</DigestValue></Reference>`;
  const sig = b64(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`<SignedInfo xmlns="${DS}">${si}</SignedInfo>`)));
  const evento = `<evento versao="1.00"><infEvento Id="${id}">${corpo}</infEvento><Signature xmlns="${DS}"><SignedInfo>${si}</SignedInfo>` +
    `<SignatureValue>${sig}</SignatureValue><KeyInfo><X509Data><X509Certificate>${certificadoDerB64(g)}</X509Certificate></X509Data></KeyInfo></Signature></evento>`;
  const env = `<envEvento xmlns="${NS}" versao="1.00"><idLote>${String(agora).slice(-15)}</idLote>${evento}</envEvento>`;
  return { evento: env, corpo: soap("NFeRecepcaoEvento4", env), headers: cabecalho("NFeRecepcaoEvento4", "nfeRecepcaoEvento") };
}

// ------------------------------------------------------------------ inutilização
/** Pedido de inutilização (NFeInutilizacao4): números da série que nunca viraram nota autorizada. Id = "ID" + cUF + ano (2) + CNPJ +
 *  modelo + série (3) + número inicial (9) + número final (9); justificativa de 15 a 255 caracteres. Assinatura igual à da NF-e. */
export async function envelopeInutilizacao(g: CertGuardado, ambiente: Ambiente, cnpj: string, serie: number, ini: number, fim: number,
  justificativa: string, agora = Date.now()) {
  const just = String(justificativa ?? "").replace(/\s+/g, " ").trim();
  if (just.length < 15) throw new Error("A justificativa da inutilização precisa de pelo menos 15 caracteres");
  if (!Number.isInteger(ini) || !Number.isInteger(fim) || ini < 1 || fim < ini || fim > 999_999_999) throw new Error("Faixa de números inválida");
  if (!Number.isInteger(serie) || serie < 0 || serie > 999) throw new Error("Série inválida");
  const ano = dhBrasilia(agora).slice(2, 4);
  const id = `ID33${ano}${so(cnpj).padStart(14, "0")}65${String(serie).padStart(3, "0")}${String(ini).padStart(9, "0")}${String(fim).padStart(9, "0")}`;
  const corpo = `<tpAmb>${ambiente}</tpAmb><xServ>INUTILIZAR</xServ><cUF>33</cUF><ano>${ano}</ano><CNPJ>${so(cnpj)}</CNPJ><mod>65</mod>` +
    `<serie>${serie}</serie><nNFIni>${ini}</nNFIni><nNFFin>${fim}</nNFFin><xJust>${txt(just, 255)}</xJust>`;
  const canon = `<infInut xmlns="${NS}" Id="${id}">${corpo}</infInut>`;
  const key = await chaveDeAssinatura(g);
  const digest = b64(await crypto.subtle.digest("SHA-1", new TextEncoder().encode(canon)));
  const si =
    `<CanonicalizationMethod Algorithm="${C14N}"></CanonicalizationMethod><SignatureMethod Algorithm="${DS}rsa-sha1"></SignatureMethod>` +
    `<Reference URI="#${id}"><Transforms><Transform Algorithm="${DS}enveloped-signature"></Transform><Transform Algorithm="${C14N}"></Transform>` +
    `</Transforms><DigestMethod Algorithm="${DS}sha1"></DigestMethod><DigestValue>${digest}</DigestValue></Reference>`;
  const sig = b64(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`<SignedInfo xmlns="${DS}">${si}</SignedInfo>`)));
  const inut = `<inutNFe xmlns="${NS}" versao="4.00"><infInut Id="${id}">${corpo}</infInut><Signature xmlns="${DS}"><SignedInfo>${si}</SignedInfo>` +
    `<SignatureValue>${sig}</SignatureValue><KeyInfo><X509Data><X509Certificate>${certificadoDerB64(g)}</X509Certificate></X509Data></KeyInfo></Signature></inutNFe>`;
  return { id, inut, corpo: soap("NFeInutilizacao4", inut), headers: cabecalho("NFeInutilizacao4", "nfeInutilizacaoNF") };
}
/** Pedido + resposta homologada (procInutNFe), o arquivo que se guarda. */
export function procInut(inut: string, resposta: string): string {
  const ret = resposta.match(/<retInutNFe[\s\S]*?<\/retInutNFe>/);
  return `<?xml version="1.0" encoding="UTF-8"?><procInutNFe xmlns="${NS}" versao="4.00">${inut.replace(` xmlns="${NS}"`, "")}` +
    `${ret ? ret[0].replace(` xmlns="${NS}"`, "") : ""}</procInutNFe>`;
}
/** cStat da inutilização homologada. */
export const INUTILIZADA = new Set(["102"]);

// ------------------------------------------------------------------ respostas
export interface Retorno { cStat: string; xMotivo: string; protocolo: string; dhRecbto: string; protXml: string; loteStat: string; loteMotivo: string }

/** Lê a resposta da autorização (retEnviNFe), da consulta (retConsSitNFe) ou do evento (retEnvEvento). */
export function lerRetorno(texto: string): Retorno {
  const raiz = X.parseXml(texto);
  const lote = X.todos(raiz, "retEnviNFe")[0] ?? X.todos(raiz, "retConsSitNFe")[0] ?? X.todos(raiz, "retEnvEvento")[0] ??
    X.todos(raiz, "retConsStatServ")[0] ?? X.todos(raiz, "retInutNFe")[0];
  const inf = X.todos(raiz, "infProt")[0] ?? X.todos(raiz, "infEvento")[0] ?? X.todos(raiz, "infInut")[0];
  const pm = texto.match(/<protNFe[\s\S]*?<\/protNFe>/);
  if (!lote && !inf) {
    const falha = X.todos(raiz, "Text")[0] ?? X.todos(raiz, "faultstring")[0];
    throw new Error(`Resposta inesperada da SEFAZ${falha ? `: ${String(falha.textContent ?? "").trim()}` : ""}`);
  }
  return {
    loteStat: lote ? X.txt(lote, "cStat") : "", loteMotivo: lote ? X.txt(lote, "xMotivo") : "",
    cStat: inf ? X.txt(inf, "cStat") : (lote ? X.txt(lote, "cStat") : ""),
    xMotivo: inf ? X.txt(inf, "xMotivo") : (lote ? X.txt(lote, "xMotivo") : ""),
    protocolo: inf ? X.txt(inf, "nProt") : "", dhRecbto: inf ? (X.txt(inf, "dhRecbto") || X.txt(inf, "dhRegEvento")) : "",
    protXml: pm ? pm[0] : "",
  };
}

/** NFC-e autorizada com o protocolo (nfeProc), o arquivo que se guarda por 5 anos. */
export function nfeProc(nfe: string, protXml: string): string {
  const prot = protXml.replace(/^<protNFe(?![^>]*xmlns)/, `<protNFe xmlns="${NS}"`);
  return `<?xml version="1.0" encoding="UTF-8"?><nfeProc xmlns="${NS}" versao="4.00">${nfe.replace(` xmlns="${NS}"`, "")}${prot.replace(` xmlns="${NS}"`, "")}</nfeProc>`;
}

/** cStat de autorização: 100 = autorizado; 150 = autorizado fora de prazo. */
export const AUTORIZADA = new Set(["100", "150"]);
/** Cancelamento registrado: 135 (vinculado), 155 (fora de prazo). */
export const CANCELADA = new Set(["135", "155"]);
