// NFC-e do Sistema Linum: chave, rateio do desconto, XML, QR Code v3, assinatura (conferida pelo Python), respostas.
// Rodar: python3 testes/gerar_fixtures.py (uma vez) && deno test -A testes/linum/nfce_test.ts
import { assert, assertEquals, assertThrows } from "jsr:@std/assert@1";
import { lerPfx } from "../../supabase/functions/_shared/certificado.ts";
import * as N from "../../supabase/functions/_shared/nfce.ts";
import * as X from "../../supabase/functions/_shared/xml.ts";

const FIX = new URL("../fixtures/", import.meta.url);
const g = () => lerPfx(btoa(String.fromCharCode(...Deno.readFileSync(new URL("a1_moderno.pfx", FIX)))), "1234").guardado;

const base = (): N.DadosNFCe => ({
  ambiente: 2, serie: 2, numero: 15, cnf: "12345678", dhEmi: "2026-12-01T15:30:00-03:00",
  emit: { cnpj: "46469501000112", ie: "12345678", razao: "LINUM ROUPAS DE LINHO LTDA", fantasia: "LINUM", logradouro: "Rua Teste",
    numero: "10", complemento: "Loja A", bairro: "Ipanema", cod_municipio: "3304557", municipio: "Rio de Janeiro", uf: "RJ",
    cep: "22410000", fone: "21999999999", crt: "1" },
  fiscal: { cfop: "5101", cfop_revenda: "5102", csosn: "102", origem: "0" },
  url_qrcode: "https://consultadfe.fazenda.rj.gov.br/consultaNFCe/QRCode", url_chave: "www.fazenda.rj.gov.br/nfce/consulta",
  dest_cpf: "",
  itens: [
    { codigo: "A16", descricao: "Bata Cadarço — Natural M", ncm: "6206.30.00", cest: "", quantidade: 1, preco_tabela: 799, valor_total: 799 },
    { codigo: "A34", descricao: "Blusa Sun & Flower P", ncm: "62063000", cest: "2806200", quantidade: 2, preco_tabela: 600, valor_total: 1080, revenda: true },
  ],
  desconto_geral: 79.01,
  pagamentos: [{ forma: "credito", valor: 1000 }, { forma: "pix", valor: 500 }, { forma: "dinheiro", valor: 350 }],
  resp_tec: { cnpj: "32072678000176", contato: "Marco Viana", email: "atendimento@nervia.com.br", fone: "21999999999" },
  info_adicional: "Venda nº 123 - Linum Ipanema",
});

Deno.test("dígito da chave confere com o exemplo da NT 2015.002", () => {
  const ch = "43150108287693000157651010000000971000001251";
  assertEquals(String(N.dvChave(ch.slice(0, 43))), ch.slice(-1));
  const c = N.montarChave(33, "2026-12-01T10:00:00-03:00", "46469501000112", 2, 15, "12345678");
  assertEquals(c.length, 44);
  assertEquals(c.slice(0, 20), "33261246469501000112");
  assertEquals(c.slice(20, 22), "65");
});

Deno.test("rateio do desconto fecha no centavo", () => {
  const r = N.ratear(base().itens, 79.01);
  assertEquals(r[0].vProd, 799);
  assertEquals(r[1].vProd, 1200);
  const total = r.reduce((a, x) => a + Math.round((x.vProd - x.vDesc) * 100), 0);
  assertEquals(total, Math.round((799 + 1080 - 79.01) * 100));
  assertThrows(() => N.ratear(base().itens, 5000), Error, "Desconto geral maior");
});

Deno.test("peça vendida acima do preço de tabela sai pelo preço cobrado (Linum 3.25, venda 93)", () => {
  const d = base();
  d.itens[0] = { ...d.itens[0], preco_tabela: 669, valor_total: 799, quantidade: 1 };
  const r = N.ratear(d.itens, 0);
  assertEquals(r[0].vProd, 799); assertEquals(r[0].vDesc, 0); assertEquals(r[0].vUn, 799);
  const m = N.montarInfNFe(d);
  const doc = X.parseXml(m.infNFe);
  assertEquals(X.txt(doc, "det/prod/vUnCom"), "799.0000000000");
  assertEquals(X.txt(doc, "det/prod/vProd"), "799.00");
  const r2 = N.ratear([{ ...d.itens[0], quantidade: 2, preco_tabela: 669, valor_total: 1598 }], 0);
  assertEquals(r2[0].vUn, 799); assertEquals(r2[0].vProd, 1598);
});

Deno.test("XML da NFC-e: totais, pagamentos com troco, homologação e QR Code v3", () => {
  const m = N.montarInfNFe(base());
  const doc = X.parseXml(m.infNFe);
  assertEquals(m.vNF, 1799.99);
  assertEquals(X.txt(doc, "ICMSTot/vNF"), "1799.99");
  assertEquals(X.txt(doc, "ICMSTot/vProd"), "1999.00");
  assertEquals(X.txt(doc, "ICMSTot/vDesc"), "199.01");
  assertEquals(X.txt(doc, "vTroco"), "50.01");
  assertEquals(X.todos(doc, "card").length, 2);                    // crédito e Pix dinâmico; dinheiro sem card
  assertEquals(X.txt(doc, "det/prod/xProd"), N.HOMOLOG_TEXTO);      // 1º item em homologação
  assert(m.infNFe.includes("<xProd>Blusa Sun &amp; Flower P</xProd>"));
  assertEquals(X.txt(doc, "NCM"), "62063000");
  assertEquals(X.todos(doc, "CFOP").map((c: X.El) => c.textContent), ["5101", "5102"]);   // produção própria × revenda
  assert(m.infNFe.includes("<CEST>2806200</CEST>"));
  assertEquals(m.qrCode, `https://consultadfe.fazenda.rj.gov.br/consultaNFCe/QRCode?p=${m.chave}|3|2`);
  assert(m.infNFe.startsWith(`<infNFe xmlns="http://www.portalfiscal.inf.br/nfe" Id="NFe${m.chave}" versao="4.00"><ide>`));
  assert(!/>\s+</.test(m.infNFe), "sem espaços entre as tags");
});

Deno.test("recusas: sem NCM, pagamento menor, forma desconhecida, CPF errado, fora do RJ", () => {
  const d1 = base(); d1.itens[0].ncm = "";
  assertThrows(() => N.montarInfNFe(d1), Error, "sem NCM");
  const d2 = base(); d2.pagamentos = [{ forma: "credito", valor: 100 }];
  assertThrows(() => N.montarInfNFe(d2), Error, "menores que o total");
  const d3 = base(); d3.pagamentos = [{ forma: "fiado", valor: 1799.99 }];
  assertThrows(() => N.montarInfNFe(d3), Error, "sem código");
  const d4 = base(); d4.dest_cpf = "123";
  assertThrows(() => N.montarInfNFe(d4), Error, "CPF");
  const d5 = base(); d5.emit.uf = "SP";
  assertThrows(() => N.montarInfNFe(d5), Error, "RJ");
  const d6 = base(); d6.emit.ie = "";
  assertThrows(() => N.montarInfNFe(d6), Error, "Inscrição estadual");
});

Deno.test("produção: sem o texto de homologação; CPF da cliente; crédito em loja = tPag 21", () => {
  const d = base(); d.ambiente = 1; d.dest_cpf = "123.456.789-09";
  d.pagamentos = [{ forma: "credito_loja", valor: 300 }, { forma: "debito", valor: 1499.99 }];
  const m = N.montarInfNFe(d);
  const doc = X.parseXml(m.infNFe);
  assertEquals(X.txt(doc, "det/prod/xProd"), "Bata Cadarço - Natural M");   // travessão vira hífen (schema = Latin-1)
  assertEquals(X.txt(doc, "dest/CPF"), "12345678909");
  assertEquals(X.todos(doc, "xNome").length, 1);   // só a do emitente
  assertEquals(X.todos(doc, "tPag").map((t: X.El) => t.textContent), ["21", "04"]);
  assertEquals(X.todos(doc, "vTroco").length, 0);
  assert(m.qrCode.endsWith("|3|1"));
});

Deno.test("assinatura da NFC-e e do cancelamento conferidas pelo C14N do Python", async () => {
  const cert = g();
  const m = N.montarInfNFe(base());
  const nfe = await N.assinarNFe(cert, m);
  X.parseXml(nfe);
  const tmp = await Deno.makeTempDir();
  const pem = new URL("a1_cert.pem", FIX).pathname;
  const conferir = async (arq: string) => {
    const r = await new Deno.Command("python3", { args: ["-I", new URL("./conferir_nfce.py", import.meta.url).pathname, arq, pem] }).output();
    const saida = new TextDecoder().decode(r.stdout) + new TextDecoder().decode(r.stderr);
    assert(r.success, saida);
    return saida;
  };
  await Deno.writeTextFile(`${tmp}/nfe.xml`, nfe);
  assert((await conferir(`${tmp}/nfe.xml`)).includes(`infNFe NFe${m.chave}`));
  // schema oficial (pacote de liberação do Portal NF-e): XSD_NFE=<pasta>/NFe/nfe_v4.00.xsd
  const xsd = Deno.env.get("XSD_NFE");
  if (xsd) {
    const comIbpt = base();
    comIbpt.ibpt = { fonte: "IBPT/empresometro.com.br", chave: "A1B2C3", versao: "26.2.A" };
    comIbpt.itens.forEach((i) => i.ibpt = { federal: 13.45, estadual: 20, municipal: 0 });
    // 2.94: Linum Gávea (MEI) = CRT 4
    const mei = { ...base(), emit: { ...base().emit, cnpj: "65353004000107", crt: "4" }, fiscal: { cfop: "5102", cfop_revenda: "5102", csosn: "102", origem: "0" } };
    for (const [nome, d] of [["homolog", base()], ["producao", { ...base(), ambiente: 1 as N.Ambiente, dest_cpf: "12345678909" }], ["ibpt", comIbpt], ["mei", mei]] as const) {
      await Deno.writeTextFile(`${tmp}/${nome}.xml`, await N.assinarNFe(cert, N.montarInfNFe(d)));
      const r = await new Deno.Command("xmllint", { args: ["--noout", "--schema", xsd, `${tmp}/${nome}.xml`] }).output();
      assert(r.success, new TextDecoder().decode(r.stderr));
    }
  }
  const env = N.envelopeAutorizacao(nfe, "1");
  assert(env.corpo.includes("<indSinc>1</indSinc>") && env.corpo.includes("NFeAutorizacao4"));
  const canc = await N.envelopeCancelamento(cert, 2, "46469501000112", m.chave, "333260000000001", "Cliente desistiu da nota fiscal");
  await Deno.writeTextFile(`${tmp}/canc.xml`, canc.evento);
  assert((await conferir(`${tmp}/canc.xml`)).includes(`ID110111${m.chave}01`));
  await assertThrowsAsync(() => N.envelopeCancelamento(cert, 2, "46469501000112", m.chave, "1", "curta"));
});

async function assertThrowsAsync(f: () => Promise<unknown>) {
  let ok = false;
  try { await f(); } catch { ok = true; }
  assert(ok, "esperava erro");
}

Deno.test("respostas da SEFAZ: autorizada, rejeitada, cancelamento e nfeProc", () => {
  const ch = "33261246469501000112650020000000151123456789";
  const aut = `<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"><soap:Body><nfeResultMsg>` +
    `<retEnviNFe xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><tpAmb>2</tpAmb><cStat>104</cStat><xMotivo>Lote processado</xMotivo>` +
    `<protNFe versao="4.00"><infProt><tpAmb>2</tpAmb><chNFe>${ch}</chNFe><dhRecbto>2026-12-01T15:30:05-03:00</dhRecbto>` +
    `<nProt>333260000000001</nProt><cStat>100</cStat><xMotivo>Autorizado o uso da NF-e</xMotivo></infProt></protNFe></retEnviNFe>` +
    `</nfeResultMsg></soap:Body></soap:Envelope>`;
  const r = N.lerRetorno(aut);
  assertEquals([r.loteStat, r.cStat, r.protocolo], ["104", "100", "333260000000001"]);
  assert(N.AUTORIZADA.has(r.cStat));
  const proc = N.nfeProc(`<NFe xmlns="http://www.portalfiscal.inf.br/nfe"><infNFe Id="NFe${ch}"/></NFe>`, r.protXml);
  const d = X.parseXml(proc);
  assertEquals(X.txt(d, "nProt"), "333260000000001");
  assertEquals((proc.match(/xmlns="http:\/\/www.portalfiscal.inf.br\/nfe"/g) ?? []).length, 1);
  const rej = N.lerRetorno(`<retEnviNFe xmlns="http://www.portalfiscal.inf.br/nfe"><cStat>104</cStat><xMotivo>Lote processado</xMotivo>` +
    `<protNFe><infProt><cStat>778</cStat><xMotivo>Rejeição: Informado NCM inexistente</xMotivo></infProt></protNFe></retEnviNFe>`);
  assertEquals([rej.cStat, rej.protocolo], ["778", ""]);
  const lote = N.lerRetorno(`<retEnviNFe xmlns="http://www.portalfiscal.inf.br/nfe"><cStat>225</cStat><xMotivo>Rejeição: Falha no Schema XML</xMotivo></retEnviNFe>`);
  assertEquals([lote.cStat, lote.xMotivo], ["225", "Rejeição: Falha no Schema XML"]);
  const can = N.lerRetorno(`<retEnvEvento xmlns="http://www.portalfiscal.inf.br/nfe"><cStat>128</cStat><retEvento><infEvento>` +
    `<cStat>135</cStat><xMotivo>Evento registrado e vinculado a NF-e</xMotivo><nProt>333260000000002</nProt><dhRegEvento>2026-12-01T15:40:00-03:00</dhRegEvento>` +
    `</infEvento></retEvento></retEnvEvento>`);
  assert(N.CANCELADA.has(can.cStat));
  assertThrows(() => N.lerRetorno("<html><body>erro</body></html>"), Error, "Resposta inesperada");
});

Deno.test("tributos aproximados (IBPT, Lei 12.741): vTotTrib por peça e no total, texto na nota", () => {
  const d = base();
  d.ibpt = { fonte: "IBPT/empresometro.com.br", chave: "A1B2C3", versao: "26.2.A" };
  d.itens[0].ibpt = { federal: 13.45, estadual: 20, municipal: 0 };
  d.itens[1].ibpt = { federal: 13.45, estadual: 20, municipal: 0 };
  const t = N.tributos(d)!;
  const r = N.ratear(d.itens, d.desconto_geral);
  // líquido das peças: 799 − parte do desconto geral e 1080 − parte; soma = 1799,99
  const liq = r.map((x) => Math.round((x.vProd - x.vDesc) * 100));
  assertEquals(t.itens[0].federal, Math.round(liq[0] * 13.45 / 100) / 100);
  assertEquals(Math.round(t.total * 100), t.itens.reduce((a, i) => a + Math.round(i.total * 100), 0));
  assertEquals(Math.round(t.total * 100), Math.round((t.federal + t.estadual + t.municipal) * 100));
  const m = N.montarInfNFe(d);
  const doc = X.parseXml(m.infNFe);
  assertEquals(X.todos(doc, "imposto").map((i: X.El) => (i.firstChild as X.El).nodeName), ["vTotTrib", "vTotTrib"]);   // 1º filho do imposto
  assertEquals(X.txt(doc, "ICMSTot/vTotTrib"), t.total.toFixed(2));
  assertEquals(m.vTotTrib, t.total);
  const cpl = X.txt(doc, "infCpl");
  assert(cpl.startsWith("Venda nº 123"), cpl);
  assert(cpl.includes(`Trib aprox R$ ${t.federal.toFixed(2).replace(".", ",")} Federal`) && cpl.endsWith("Fonte: IBPT/empresometro.com.br A1B2C3"), cpl);
  // NCM fora da tabela: recusa com o motivo
  const d2 = base(); d2.ibpt = d.ibpt; d2.itens[0].ibpt = { federal: 1, estadual: 1, municipal: 0 };
  assertThrows(() => N.montarInfNFe(d2), Error, "não tem o NCM 62063000");
  // sem tabela: sem vTotTrib (homologação)
  assertEquals(N.montarInfNFe(base()).infNFe.includes("vTotTrib"), false);
});

Deno.test("inutilização: Id, campos, assinatura conferida e resposta homologada", async () => {
  const cert = g();
  const agora = Date.parse("2026-12-02T15:00:00Z");
  const e = await N.envelopeInutilizacao(cert, 2, "46.469.501/0001-12", 2, 3, 5, "Numeros reservados e nao usados no teste", agora);
  assertEquals(e.id, "ID332646469501000112650020000000030000000" + "05");
  assertEquals(e.id.length, 43);
  const doc = X.parseXml(e.inut);
  assertEquals(["tpAmb", "xServ", "ano", "serie", "nNFIni", "nNFFin"].map((t) => X.txt(doc, `infInut/${t}`)), ["2", "INUTILIZAR", "26", "2", "3", "5"]);
  assert(e.corpo.includes("NFeInutilizacao4") && e.headers["Content-Type"].includes("nfeInutilizacaoNF"));
  const tmp = await Deno.makeTempDir();
  await Deno.writeTextFile(`${tmp}/inut.xml`, e.inut);
  const r = await new Deno.Command("python3", { args: ["-I", new URL("./conferir_nfce.py", import.meta.url).pathname, `${tmp}/inut.xml`,
    new URL("a1_cert.pem", FIX).pathname] }).output();
  assert(r.success, new TextDecoder().decode(r.stdout) + new TextDecoder().decode(r.stderr));
  await assertThrowsAsync(() => N.envelopeInutilizacao(cert, 2, "46469501000112", 2, 5, 3, "Faixa invertida de propósito"));
  await assertThrowsAsync(() => N.envelopeInutilizacao(cert, 2, "46469501000112", 2, 3, 3, "curta"));
  const resp = `<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"><soap:Body><nfeResultMsg>` +
    `<retInutNFe xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><infInut><tpAmb>2</tpAmb><verAplic>RS</verAplic><cStat>102</cStat>` +
    `<xMotivo>Inutilizacao de numero homologado</xMotivo><cUF>33</cUF><ano>26</ano><CNPJ>46469501000112</CNPJ><mod>65</mod><serie>2</serie>` +
    `<nNFIni>3</nNFIni><nNFFin>5</nNFFin><dhRecbto>2026-12-02T12:00:01-03:00</dhRecbto><nProt>333260000000009</nProt></infInut></retInutNFe>` +
    `</nfeResultMsg></soap:Body></soap:Envelope>`;
  const ret = N.lerRetorno(resp);
  assertEquals([ret.cStat, ret.protocolo], ["102", "333260000000009"]);
  assert(N.INUTILIZADA.has(ret.cStat));
  const proc = N.procInut(e.inut, resp);
  const pd = X.parseXml(proc);
  assertEquals(X.todos(pd, "infInut").length, 2);
  assert(proc.startsWith('<?xml version="1.0" encoding="UTF-8"?><procInutNFe xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><inutNFe versao="4.00">'));
});

Deno.test("crédito de troca na venda (2.80): vira desconto e a nota sai só da diferença paga", () => {
  const d = base();   // peças 799 + 1080 com desconto geral 79,01 = 1.799,99
  const cr = N.creditoComoDesconto(d.desconto_geral, 499, [{ forma: "credito_loja", valor: 499 }, { forma: "pix", valor: 1300.99 }]);
  assertEquals(cr.desconto_geral, 578.01);
  assertEquals(cr.pagamentos.map((p) => p.forma), ["pix"]);
  const m = N.montarInfNFe({ ...d, desconto_geral: cr.desconto_geral, pagamentos: cr.pagamentos, info_adicional: cr.texto });
  const doc = X.parseXml(m.infNFe);
  assertEquals(m.vNF, 1300.99);
  assertEquals(X.txt(doc, "ICMSTot/vDesc"), "698.01");   // 120 de desconto das peças + 79,01 geral + 499 de crédito (1.999,00 − 1.300,99)
  assertEquals(X.todos(doc, "tPag").map((t: X.El) => t.textContent), ["17"]);
  assert(X.txt(doc, "infCpl").includes("credito de troca/devolucao"));
  // sem crédito: nada muda
  const sem = N.creditoComoDesconto(10, 0, [{ forma: "pix", valor: 5 }]);
  assertEquals([sem.desconto_geral, sem.pagamentos.length, sem.texto], [10, 1, ""]);
});

Deno.test("2.94: emitente MEI (Linum Gávea) sai com CRT 4, CSOSN 102 e o CNPJ dele na chave", () => {
  const d = base();
  d.emit = { ...d.emit, cnpj: "65353004000107", crt: "4" };
  d.fiscal = { cfop: "5102", cfop_revenda: "5102", csosn: "102", origem: "0" };
  const m = N.montarInfNFe(d);
  assert(m.infNFe.includes("<CRT>4</CRT>"));
  assert(m.infNFe.includes("<CSOSN>102</CSOSN>") && !m.infNFe.includes("<CFOP>5101</CFOP>"));
  assertEquals(m.chave.slice(6, 20), "65353004000107");
});
