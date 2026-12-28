// Teste de tela da NFC-e na boleta do Sistema Linum (versão 2.72) com o Playwright do Node e um Supabase IMITADO no navegador
// (inclusive a função linum-nfce; a SEFAZ não é chamada). Dados FICTÍCIOS. As regras do banco estão nos testes SQL ("nfce"),
// a montagem/assinatura do XML em testes/linum/nfce_test.ts (Deno).
// Confere: só a Dona vê o quadro; aviso de configuração incompleta; erro da função aparece; configurar + testar conexão;
// recusa da SEFAZ com código e "Tentar de novo"; autorizada com protocolo; DANFE NFC-e (homologação, chave, pagamentos,
// CPF, QR Code v3); 2.74: DANFE na térmica (prévia, bytes ESC/POS, QR como imagem lido de volta); cancelar exige 15 caracteres e libera nova emissão; celular sem rolagem lateral.
// Uso: node testes/linum/tela_nfce_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8851;
const hoje = new Date().toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' });
const ontem = (() => { const x = new Date(hoje + 'T12:00:00Z'); x.setUTCDate(x.getUTCDate() - 1); return x.toISOString().slice(0, 10); })();

const DADOS = {
  papel: 'vendedora', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [{ id: 'p1', referencia: 'A25', descricao: 'Vestido Artesanal', categoria: 'Vestido', preco_venda: 1799,
    variantes: [{ id: 'v1', cor: 'Natural', tamanho: 'G', edicao: '' }] }],
  estoque: [['v1', 'l-ipa', 5]],
};
const venda = (id, vend, pags) => ({ id, data: hoje, loja_id: 'l-ipa', vendedora_id: vend, vendedora_nome: vend === 'u-vendedora' ? 'Beatriz' : 'Bia Outra',
  cliente_id: null, valor_bruto: 849, valor_itens: 849, desconto: 0, valor_total: 849, credito_usado: 0, valor_nf: 849, comissao_pct: 0, comissao_valor: 0,
  pagamentos: pags, observacao: '', criado_nome: 'Beatriz', criado_em: new Date().toISOString(), cancelada_em: null });

const CHAVE = '33261246469501000112650020000000011123456789';
const XML = '<?xml version="1.0" encoding="UTF-8"?><nfeProc xmlns="http://www.portalfiscal.inf.br/nfe" versao="4.00"><NFe><infNFe Id="NFe' + CHAVE + '" versao="4.00">' +
  '<ide><cUF>33</cUF><serie>2</serie><nNF>1</nNF><dhEmi>2026-12-01T15:30:00-03:00</dhEmi><tpAmb>2</tpAmb></ide>' +
  '<emit><CNPJ>46469501000112</CNPJ><xNome>LINUM ROUPAS DE LINHO LTDA</xNome><xFant>LINUM</xFant><enderEmit><xLgr>Rua Teste</xLgr><nro>10</nro><xBairro>Ipanema</xBairro><xMun>Rio de Janeiro</xMun><UF>RJ</UF></enderEmit><IE>12345678</IE></emit>' +
  '<dest><CPF>12345678909</CPF></dest>' +
  '<det nItem="1"><prod><cProd>A25</cProd><xProd>NOTA FISCAL EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL</xProd><uCom>UN</uCom><qCom>1.0000</qCom><vUnCom>849.0000000000</vUnCom><vProd>849.00</vProd></prod></det>' +
  '<total><ICMSTot><vProd>949.00</vProd><vDesc>100.00</vDesc><vNF>849.00</vNF><vTotTrib>286.40</vTotTrib></ICMSTot></total>' +
  '<pag><detPag><tPag>17</tPag><vPag>49.00</vPag></detPag><detPag><tPag>03</tPag><vPag>800.00</vPag></detPag></pag><infAdic><infCpl>Venda nº 5 - Loja Ipanema</infCpl></infAdic></infNFe>' +
  '<infNFeSupl><qrCode>https://consultadfe.fazenda.rj.gov.br/consultaNFCe/QRCode?p=' + CHAVE + '|3|2</qrCode><urlChave>www.fazenda.rj.gov.br/nfce/consulta</urlChave></infNFeSupl></NFe>' +
  '<protNFe versao="4.00"><infProt><chNFe>' + CHAVE + '</chNFe><dhRecbto>2026-12-01T15:30:05-03:00</dhRecbto><nProt>333260000000001</nProt><cStat>100</cStat></infProt></protNFe></nfeProc>';
const FALSO = `(() => {
  const CHAVE = ${JSON.stringify(CHAVE)}, XML = ${JSON.stringify(XML)};
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, rpc: [],
    vendas: [${JSON.stringify(venda(5, 'u-vendedora', [{ forma: 'pix', valor: 49 }, { forma: 'credito', valor: 800, parcelas: 2, cv: '' }]))},
             ${JSON.stringify(venda(6, 'u-vendedora', [{ forma: 'debito', valor: 849, parcelas: 1, cv: '189435334' }]))}],
    itens: [5, 6].map(v => ({ id: v * 10, venda_id: v, variante_id: 'v1', quantidade: 1, referencia: 'A25', descricao: 'Vestido Artesanal', cor: 'Natural', tamanho: 'G', edicao: '',
      preco_tabela: 849, desconto_pct: 0, valor_unitario: 849, valor_total: 849 })),
    cli: [{ id: 'c1', nome: 'Ana Teste', cpf: '12345678909', telefone: '21999990000' }],
    nfce: [], cfg: { id: 1, ambiente: 2, cnpj: '46469501000112', ie: '', razao: '', fantasia: 'LINUM', logradouro: '', numero: '', complemento: '', bairro: '',
      cep: '', fone: '', municipio: 'Rio de Janeiro', cod_municipio: '3304557', uf: 'RJ', crt: '1', cfop: '5101', cfop_revenda: '5102', csosn: '102', origem: '0', serie: 2,
      proximo_homolog: 1, proximo_producao: 1, url_qrcode: 'https://consultadfe.fazenda.rj.gov.br/consultaNFCe/QRCode', url_chave: 'www.fazenda.rj.gov.br/nfce/consulta',
      info_adicional: '', atualizado_em: new Date().toISOString(), atualizado_nome: 'Dona' }, fn: [], ibpt: [], inut: [] };
  S.vendas[0].cliente_id = 'c1';
  S.vendas.push(Object.assign({}, S.vendas[1], { id: 7, valor_total: 12000, valor_bruto: 12000, valor_itens: 12000, valor_nf: 12000 }));
  S.itens.push(Object.assign({}, S.itens[1], { id: 70, venda_id: 7 }));
  S.D.papel = '__PAPEL__';
  const eu = 'u-' + S.D.papel;
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const pode = v => S.D.papel === 'dono' || v.vendedora_id === eu;
  const tabela = t => ({ lin_clientes: S.cli, lin_vendas: S.vendas.filter(pode), lin_venda_itens: S.itens.filter(i => pode(S.vendas.find(v => v.id === i.venda_id))),
    lin_nfce: ['dono', 'estoque'].includes(S.D.papel) ? S.nfce : [], lin_nfce_config: ['dono', 'estoque'].includes(S.D.papel) ? [S.cfg].concat(S.cfg2 ? [S.cfg2] : []) : [],
    lin_ibpt: S.D.papel === 'dono' ? S.ibpt : [], lin_nfce_inut: S.D.papel === 'dono' ? S.inut : [] }[t] || []);
  const consulta = tab => { const f = []; let head = false, um = false, conta = false;
    const q = { select: (c, o) => { head = !!(o && o.head); conta = !!(o && o.count); return q; }, order: () => q, limit: () => q, not: () => q,
      eq: (c, v) => { f.push(x => x[c] === v); return q; }, in: (c, v) => { f.push(x => v.includes(x[c])); return q; }, is: (c, v) => { f.push(x => (x[c] ?? null) === v); return q; },
      gte: (c, v) => { f.push(x => x[c] >= v); return q; }, lt: (c, v) => { f.push(x => x[c] < v); return q; }, lte: (c, v) => { f.push(x => x[c] <= v); return q; },
      or: () => q, maybeSingle: () => { if (tab === 'perfis') return ok({ admin: false }); um = true; return q; }, single: () => { um = true; return q; },
      range: (a, b) => ok(tabela(tab).filter(x => f.every(g => g(x))).slice(a, b + 1)),
      then: (r, j) => { const l = tabela(tab).filter(x => f.every(g => g(x)));
        return Promise.resolve(head ? { data: null, count: l.length, error: null } : { data: um ? (l[0] || null) : l, count: conta ? l.length : null, error: null }).then(r, j); } };
    return q; };
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_nfce_venda: ({ p_venda }) => { if (!['dono', 'estoque'].includes(S.D.papel)) return erro('Somente o Dono ou o Estoque emitem a nota fiscal');
      const v = S.vendas.find(x => x.id === p_venda); if (!v) return erro('Venda nº ' + p_venda + ' não encontrada');
      const w = Object.assign({}, v); delete w.comissao_pct; delete w.comissao_valor;
      return ok({ venda: w, itens: S.itens.filter(i => i.venda_id === v.id), cliente: null, loja: 'Ipanema' }); },
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}),
    lin_benef_no_estoque: () => ok([]), lin_cond_no_estoque: () => ok([]), lin_vendas_sem_cliente: () => ok([]), lin_creditos_saldos: () => ok({}),
    lin_vendedoras: () => ok([{ user_id: 'u-vendedora', nome: 'Beatriz' }, { user_id: 'u-dono', nome: 'Dona' }]),
    lin_venda_registrar: ({ p }) => { const id = 10 + S.vendas.length; S.vendas.push(Object.assign(${JSON.stringify(venda(0, 'x', []))}, { id, vendedora_id: p.vendedora_id || eu, data: p.data, pagamentos: p.pagamentos })); return ok(id); },
    lin_venda_comprovante: ({ p_venda, p_cvs }) => { const v = S.vendas.find(x => x.id === p_venda);
      v.pagamentos = v.pagamentos.map((p, i) => (p.forma === 'credito' || p.forma === 'debito') && p_cvs[i] ? { ...p, cv: p_cvs[i].replace(/^0+/, '') } : p); return ok(null); },
    lin_nfce_da_venda: ({ p_venda }) => { const v = S.vendas.find(x => x.id === p_venda); if (!v || !pode(v)) return erro('Você só imprime a nota fiscal das suas vendas');
      return ok(S.nfce.filter(n => n.venda_id === p_venda && ['autorizada', 'cancelada'].includes(n.situacao))); },
    lin_vendas_com_nf: ({ p_vendas }) => ok(S.nfce.filter(n => n.situacao === 'autorizada' && p_vendas.includes(n.venda_id))
      .filter(n => S.D.papel === 'dono' || (S.vendas.find(v => v.id === n.venda_id) || {}).vendedora_id === eu).map(n => ({ venda_id: n.venda_id, ambiente: n.ambiente }))),
    lin_ibpt_importar: ({ p }) => { if (p.uf !== 'RJ') return erro('A tabela tem de ser a do RJ');
      S.ibpt = p.linhas.map(l => ({ codigo: l[0], versao: p.versao, chave: p.chave, vigencia_inicio: p.vigencia_inicio, vigencia_fim: p.vigencia_fim,
        importado_em: new Date().toISOString(), importado_nome: 'Dona' })); return ok({ linhas: p.linhas.length, ncm_sem_aliquota: [] }); },
    lin_nfce_obs_salvar: ({ p_id, p_texto }) => { S.nfce.find(n => n.id === p_id).obs_interna = p_texto; return ok(null); },
    lin_nfce_config_salvar: ({ p }) => { if (p.ambiente === 1 && !p.ie) return erro('Para emitir em produção, preencha IE, razão social e endereço'); Object.assign(p.id === 2 ? S.cfg2 : S.cfg, p); return ok(null); },
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: eu } } } }) },
    from: tab => consulta(tab),
    functions: { invoke: async (nome, { body }) => { S.fn.push([nome, body]);
      if (body.acao === 'status') return { data: { ok: true, ambiente: 2, mensagem: '107 Servico em Operacao' }, error: null };
      if (body.acao === 'emitir') {
        if (!S.cfg.ie) return { data: null, error: { message: 'x', context: { json: async () => ({ ok: false, mensagem: 'Configuração da NFC-e incompleta: falta Inscrição estadual do emitente' }) } } };
        const tentativa = S.nfce.find(n => n.venda_id === body.venda && n.situacao === 'rejeitada');
        if (S.rejeitar) { S.rejeitar = false; S.nfce.push({ id: 1, venda_id: body.venda, ambiente: 2, serie: 2, numero: 1, criado_em: new Date().toISOString(), valor: 100, chave: '', situacao: 'rejeitada', cstat: '778', xmotivo: 'Rejeição: Informado NCM inexistente', protocolo: '' });
          return { data: { ok: false, situacao: 'rejeitada', mensagem: 'SEFAZ recusou: 778 Rejeição: Informado NCM inexistente' }, error: null }; }
        const n = tentativa || { id: S.nfce.length + 1, venda_id: body.venda, ambiente: 2, serie: 2, numero: S.nfce.length + 1, criado_em: new Date().toISOString(), valor: 100 }; if (!tentativa) S.nfce.push(n);
        Object.assign(n, { situacao: 'autorizada', cstat: '100', xmotivo: 'Autorizado', protocolo: '333260000000001', chave: CHAVE, obs_nota: body.obs_nota || '', obs_interna: body.obs_interna || '', emitente: body.emitente || 1, dest_cpf: body.cpf.replace(/\\D/g, ''), xml: XML });
        return { data: { ok: true, situacao: 'autorizada', mensagem: 'NFC-e nº 1 autorizada (homologação, sem valor fiscal).' }, error: null }; }
      if (body.acao === 'inutilizar') {
        if (String(body.motivo || '').trim().length < 15) return { data: null, error: { message: 'x', context: { json: async () => ({ mensagem: 'A justificativa precisa de pelo menos 15 caracteres' }) } } };
        const n = body.id ? S.nfce.find(x => x.id === body.id) : null; if (n) n.situacao = 'inutilizada';
        const fx = n ? { serie: n.serie, ini: n.numero, fim: n.numero } : { serie: body.serie, ini: body.ini, fim: body.fim };
        S.inut.unshift(Object.assign({ id: S.inut.length + 1, emitente: n ? (n.emitente || 1) : (body.emitente || 1), ambiente: 2, situacao: 'homologada', protocolo: '333260000000009', motivo: body.motivo.trim(), xml: '<procInutNFe/>',
          criado_nome: 'Dona', criado_em: new Date().toISOString(), cstat: '102', xmotivo: '' }, fx));
        return { data: { ok: true, mensagem: 'Número nº ' + fx.ini + ' (série ' + fx.serie + ') inutilizado na SEFAZ (protocolo 333260000000009).' }, error: null }; }
      if (body.acao === 'cancelar') { const n = S.nfce.find(x => x.id === body.id); Object.assign(n, { situacao: 'cancelada', cancel_motivo: body.motivo, cancel_xml: '<procEventoNFe>cancelamento</procEventoNFe>' });
        return { data: { ok: true, mensagem: 'NFC-e nº 1 cancelada (protocolo 333260000000002).' }, error: null }; }
      return { data: { ok: false, mensagem: '?' }, error: null }; } },
    rpc: async (fn, args) => { S.rpc.push([fn, args]); return fns[fn] ? fns[fn](args || {}) : { data: null, error: null }; } }) };
})();`;

function servidor() {
  return http.createServer((req, res) => {
    let p = decodeURIComponent(req.url.split('?')[0]);
    if (p === '/config.js') { res.end('window.NERVIA_CONFIG={SUPABASE_URL:"http://x",SUPABASE_ANON_KEY:"anon"};'); return; }
    if (p.endsWith('/')) p += 'index.html';
    const f = path.join(RAIZ, 'site', p);
    if (!f.startsWith(path.join(RAIZ, 'site')) || !fs.existsSync(f)) { res.statusCode = 404; res.end('404'); return; }
    res.setHeader('content-type', f.endsWith('.html') ? 'text/html; charset=utf-8' : f.endsWith('.js') ? 'text/javascript' : 'application/octet-stream');
    fs.createReadStream(f).pipe(res);
  }).listen(PORTA);
}

let falhas = 0, oks = 0;
function ok(cond, nome) { if (cond) { oks++; console.log('ok  ' + nome); } else { falhas++; console.log('FALHOU  ' + nome); } }
async function pagina(ctx, papel) {
  const pg = await ctx.newPage(); const erros = [];
  pg.on('pageerror', e => erros.push(String(e.stack || e).slice(0, 300)));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO.replace('__PAPEL__', papel), contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=estoque`);
  await pg.waitForSelector('#app:not(.oculto)');
  return { pg, erros };
}
async function vendas(pg) {
  await pg.evaluate(() => { for (const i of ['dlg2', 'dlg']) { const d = document.getElementById(i); if (d.open) d.close(); } });
  await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
  await pg.click('#abaVendas'); await pg.waitForSelector('#vnova'); await pg.waitForTimeout(200);
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const ultimaRpc = (pg, fn) => pg.evaluate(fn => { const l = window.__S.rpc.filter(x => x[0] === fn); return l.length ? l[l.length - 1][1] : null; }, fn);
async function vendas(pg) {
  await pg.evaluate(() => { for (const i of ['dlg2', 'dlg']) { const d = document.getElementById(i); if (d.open) d.close(); } });
  await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
  await pg.click('#abaVendas'); await pg.waitForSelector('#vnova'); await pg.waitForTimeout(200);
}

// QR Code: com QRLIB=<qrcode.js do pacote qrcode-generator 1.4.4> usa a biblioteca de verdade (e confere a leitura do QR
// impresso na térmica com o pyzbar); sem ela, uma imitação que só guarda o texto
const QRLIB = process.env.QRLIB && fs.existsSync(process.env.QRLIB) ? fs.readFileSync(process.env.QRLIB, 'utf8') : null;
const QR_FALSO = QRLIB ? QRLIB + ';(() => { const q = window.qrcode; window.qrcode = (a, b) => { const o = q(a, b), ad = o.addData; o.addData = t => { window.__qr = t; return ad.call(o, t); }; return o; }; })();'
  : 'window.qrcode = () => ({ addData(t) { window.__qr = t; }, make() {}, getModuleCount() { return 21; }, isDark(r, c) { return (r + c) % 2 === 0; }, createDataURL() { return "data:image/gif;base64,R0lGODlhAQABAAAAACw="; } });';
// impressora Bluetooth imitada: guarda os bytes ESC/POS recebidos em window.__bt
const BT_FALSO = `window.__bt = []; Object.defineProperty(navigator, 'bluetooth', { value: { requestDevice: async () => ({ name: 'YY0808', addEventListener() {},
  gatt: { connected: true, connect: async () => ({ getPrimaryServices: async () => [{ getCharacteristics: async () => [{ properties: { write: true },
    writeValueWithResponse: async b => { window.__bt.push(...b); } }] }] }), disconnect() {} } }) } });`;
// lê as imagens (GS v 0) dos bytes: [{ largura em bytes, altura, dados }] juntadas numa só
function rasterDe(bytes) {
  const linhas = []; let larg = 0;
  for (let i = 0; i < bytes.length - 7; i++) {
    if (bytes[i] === 0x1d && bytes[i + 1] === 0x76 && bytes[i + 2] === 0x30) {
      const x = bytes[i + 4] + 256 * bytes[i + 5], y = bytes[i + 6] + 256 * bytes[i + 7]; larg = x;
      for (let r = 0; r < y; r++) linhas.push(bytes.slice(i + 8 + r * x, i + 8 + (r + 1) * x));
      i += 7 + x * y;
    }
  }
  return { larg, linhas };
}
async function abrirBoleta(pg, id) {
  await vendas(pg);
  await pg.click(`.vrow[data-v="${id}"]`); await pg.waitForSelector('#dlg[open] #vfechar'); await pg.waitForTimeout(300);
}

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    // vendedora não vê o quadro da nota
    const v = await pagina(ctx, 'vendedora');
    await abrirBoleta(v.pg, 5);
    ok(await v.pg.locator('#vnfce').innerText() === '', 'vendedora: boleta sem o quadro da NFC-e');
    await vendas(v.pg);
    ok(!(await v.pg.locator('.vrow').first().innerText()).includes('NF'), '2.77: sem nota, sem etiqueta');
    ok(v.erros.length === 0, 'sem erro de JavaScript (vendedora) ' + v.erros.join(' | '));

    const { pg, erros } = await pagina(ctx, 'dono');
    await pg.route('**/qrcode-generator/**', r => r.fulfill({ body: QR_FALSO, contentType: 'text/javascript' }));
    await abrirBoleta(pg, 5);
    const quadro = await pg.locator('#vnfce').innerText();
    ok(quadro.includes('Nota fiscal (NFC-e)') && quadro.includes('homologação'), 'Dona: quadro da NFC-e em homologação');
    ok(quadro.includes('complete a configuração'), 'avisa que falta configurar IE e razão social');
    ok(await pg.inputValue('#nfcpf') === '12345678909', 'CPF da cliente já vem preenchido (opcional)');
    await pg.click('#nfemitir'); await pg.waitForTimeout(400);
    ok((await pg.locator('#nferr').innerText()).includes('falta Inscrição estadual'), 'emitir sem configuração mostra o motivo');
    // configurar
    await pg.click('#nfcfg'); await pg.waitForSelector('#dlg2[open] #nfcsalvar');
    await pg.click('#nfcstatus'); await pg.waitForTimeout(300);
    ok((await pg.locator('#nfcerr').innerText()).includes('107'), 'Testar conexão com a SEFAZ mostra o status');
    await print(pg, 'nfce_config');
    // 2.75: tabela do IBPT
    await pg.waitForSelector('#nfcibptimp');
    ok((await pg.locator('#nfcibpt').innerText()).includes('nenhuma tabela importada'), '2.75 IBPT: avisa que não há tabela');
    const csv = ['codigo;ex;tipo;descricao;nacionalfederal;importadosfederal;estadual;municipal;vigenciainicio;vigenciafim;chave;versao;fonte']
      .concat(Array.from({ length: 120 }, (_, i) => `${62000000 + i};;0;"Vestuário; linho ${i}";13,45;15,45;20,00;0,00;01/11/2026;30/04/2027;A1B2C3;26.2.A;IBPT/empresometro.com.br`))
      .concat(['0101;;1;Serviço;13,45;15,45;0;5;01/11/2026;30/04/2027;A1B2C3;26.2.A;IBPT/empresometro.com.br']).join('\r\n');
    await pg.setInputFiles('#nfcibptarq', { name: 'TabelaIBPTaxRJ26.2.A.csv', mimeType: 'text/csv', buffer: Buffer.from(csv, 'latin1') });
    pg.once('dialog', d => d.accept());
    await pg.click('#nfcibptimp'); await pg.waitForTimeout(500);
    const ib = await ultimaRpc(pg, 'lin_ibpt_importar');
    ok(ib && ib.p.uf === 'RJ' && ib.p.linhas.length === 120 && ib.p.chave === 'A1B2C3' && ib.p.versao === '26.2.A' && ib.p.vigencia_inicio === '2026-11-01'
      && ib.p.vigencia_fim === '2027-04-30' && ib.p.linhas[0][3] === 13.45 && ib.p.linhas[0][5] === 20 && ib.p.linhas[0][2] === 'Vestuário; linho 0', '2.75 IBPT: lê o CSV do IBPT (Latin-1, só NCM, vírgula decimal, aspas)');
    const qb = await pg.locator('#nfcibpt').innerText();
    ok(qb.includes('Tabela 26.2.A') && qb.includes('30/04/2027') && qb.includes('120 NCMs') && (await pg.locator('#nfcibptmsg').innerText()).includes('120 NCMs'), '2.75 IBPT: mostra a tabela importada e a validade');
    await pg.setInputFiles('#nfcibptarq', { name: 'TabelaIBPTaxSP26.2.A.csv', mimeType: 'text/csv', buffer: Buffer.from(csv, 'latin1') });
    await pg.click('#nfcibptimp'); await pg.waitForTimeout(300);
    ok((await pg.locator('#nfcibptmsg').innerText()).includes('tabela do SP'), '2.75 IBPT: recusa a tabela de outro estado');
    // 2.75: inutilizar faixa
    await pg.fill('#inuini', '10'); await pg.fill('#inufim', '12'); await pg.fill('#inumot', 'curta');
    await pg.click('#inufaixa'); await pg.waitForTimeout(200);
    ok((await pg.locator('#inumsg').innerText()).includes('15 caracteres'), '2.75 inutilização: justificativa curta recusada na tela');
    await pg.fill('#inumot', 'Números pulados por engano no teste');
    pg.once('dialog', d => d.accept());
    await pg.click('#inufaixa'); await pg.waitForTimeout(500);
    const fx = await pg.evaluate(() => window.__S.fn.filter(x => x[1].acao === 'inutilizar').pop()[1]);
    ok(fx.serie === 2 && fx.ini === 10 && fx.fim === 12 && !fx.id, '2.75 inutilização: manda a faixa e a série');
    const qi = await pg.locator('#nfcinut').innerText();
    ok(qi.includes('inutilizado') && qi.includes('333260000000009') && qi.includes('nº 10 a 12'), '2.75 inutilização: histórico com o protocolo');
    await pg.fill('#nfc_ie', '12.345.678'); await pg.fill('#nfc_razao', 'LINUM ROUPAS DE LINHO LTDA'); await pg.fill('#nfc_logradouro', 'Rua Teste');
    await pg.fill('#nfc_numero', '10'); await pg.fill('#nfc_bairro', 'Ipanema'); await pg.fill('#nfc_cep', '22410-000');
    await pg.click('#nfcsalvar'); await pg.waitForTimeout(400);
    const cfg = await ultimaRpc(pg, 'lin_nfce_config_salvar');
    ok(cfg && cfg.p.ie === '12.345.678' && cfg.p.ambiente === 2 && cfg.p.serie === 2 && cfg.p.cfop === '5101' && cfg.p.cfop_revenda === '5102', 'salva a configuração (homologação, série 2, CFOP 5101 e revenda 5102)');
    ok(!(await pg.locator('#vnfce').innerText()).includes('complete a configuração'), 'aviso some depois de configurar');
    // rejeição e nova tentativa
    await pg.evaluate(() => { window.__S.rejeitar = true; });
    await pg.click('#nfemitir'); await pg.waitForTimeout(400);
    ok((await pg.locator('#nferr').innerText()).includes('778') && (await pg.locator('#vnfce').innerText()).includes('recusada'), 'recusa da SEFAZ aparece com o código');
    ok((await pg.locator('#nfemitir').innerText()) === 'Tentar de novo', 'botão vira "Tentar de novo"');
    // 2.75: inutilizar o número da nota recusada
    pg.once('dialog', d => d.accept('Nota recusada, vai sair com outro número'));
    await pg.click('[data-nfinut]'); await pg.waitForTimeout(400);
    const iu = await pg.evaluate(() => window.__S.fn.filter(x => x[1].acao === 'inutilizar').pop()[1]);
    ok(iu.id === 1 && iu.motivo === 'Nota recusada, vai sair com outro número', '2.75 inutilização: manda o número da nota recusada');
    ok((await pg.locator('#vnfce').innerText()).includes('número inutilizado') && (await pg.locator('#nfemitir').innerText()) === 'Emitir NFC-e',
      '2.75 inutilização: nota fica com o número inutilizado e a venda pode emitir de novo');
    await pg.fill('#nfcpf', '');
    await pg.fill('#nfobsn', 'Troca em até 30 dias'); await pg.fill('#nfobsi', 'cliente pediu por WhatsApp');
    await pg.click('#nfemitir'); await pg.waitForTimeout(400);
    const env = await pg.evaluate(() => window.__S.fn.filter(x => x[1].acao === 'emitir').pop()[1]);
    ok(env.venda === 5 && env.cpf === '', 'emitir manda a venda e o CPF (vazio = sem CPF)');
    ok(env.obs_nota === 'Troca em até 30 dias' && env.obs_interna === 'cliente pediu por WhatsApp', '2.73: manda as duas observações');
    const q3 = await pg.locator('#vnfce').innerText();
    ok(q3.includes('Na nota: Troca em até 30 dias') && q3.includes('Interna: cliente pediu por WhatsApp'), '2.73: observações aparecem na nota');
    pg.once('dialog', d => d.accept('levou a nota impressa'));
    await pg.click('[data-nfobs]'); await pg.waitForTimeout(400);
    const ro = await ultimaRpc(pg, 'lin_nfce_obs_salvar');
    ok(ro && ro.p_texto === 'levou a nota impressa' && (await pg.locator('#vnfce').innerText()).includes('Interna: levou a nota impressa'), '2.73: edita a observação interna depois');
    const q2 = await pg.locator('#vnfce').innerText();
    ok(q2.includes('autorizada') && q2.includes('333260000000001') && await pg.locator('#nfemitir').count() === 0, 'autorizada: protocolo e sem botão de emitir');
    await print(pg, 'nfce_autorizada');
    // DANFE
    const [pop] = await Promise.all([pg.waitForEvent('popup'), pg.click('[data-nfdanfe]')]);
    await pop.waitForLoadState();
    const t = await pop.locator('body').innerText();
    ok(t.includes('DANFE NFC-e') && t.includes('HOMOLOGAÇÃO - SEM VALOR FISCAL') && t.includes('3326 1246 4695'), 'DANFE com tarja de homologação e chave em grupos de 4');
    ok(t.includes('Pix') && t.includes('Cartão de crédito') && t.includes('849,00') && t.includes('123.456.789-09') && t.includes('333260000000001'), 'DANFE: pagamentos, total, CPF e protocolo');
    ok((await pop.locator('img').getAttribute('src')).startsWith('data:image'), 'DANFE com a imagem do QR Code');
    ok(t.includes('Tributos totais incidentes (Lei Federal 12.741/2012)') && t.includes('286,40'), '2.75 DANFE: tributos aproximados (Lei 12.741)');
    ok(/Valor total R\$\s*949,00/.test(t) && /Desconto R\$\s*100,00/.test(t), '2.76 DANFE: valor total e desconto da NOTA (não da 1ª peça)');
    ok((await pg.evaluate(() => window.__qr)).endsWith(CHAVE + '|3|2'), 'QR Code com a URL da SEFAZ e a chave (versão 3)');
    if (SAIDA) await pop.screenshot({ path: path.join(SAIDA, 'nfce_danfe.png'), fullPage: true });
    await pop.close();
    // 2.77: etiqueta NF na lista de vendas
    await vendas(pg);
    ok((await pg.locator('.vrow[data-v="5"] td').first().innerText()).includes('NF teste') && !(await pg.locator('.vrow[data-v="6"] td').first().innerText()).includes('NF'),
      '2.77: lista de vendas marca a venda com nota autorizada (NF teste em homologação)');
    await abrirBoleta(pg, 5);
    // 2.80: venda paga com crédito de troca não emite nota
    await pg.evaluate(() => { window.__S.vendas.find(v => v.id === 6).credito_usado = 849; });
    await abrirBoleta(pg, 6);
    ok((await pg.locator('#vnfce').innerText()).includes('paga inteira com crédito') && await pg.locator('#nfemitir').count() === 0, '2.80: venda paga inteira com crédito de troca não mostra Emitir NFC-e');
    await pg.evaluate(() => { window.__S.vendas.find(v => v.id === 6).credito_usado = 300; });
    await abrirBoleta(pg, 6);
    ok((await pg.locator('#vnfce').innerText()).replace(/\u00a0/g, ' ').includes('só da diferença paga (R$ 549,00)') && await pg.locator('#nfemitir').count() === 1, '2.80: paga em parte com crédito: emite, só da diferença');
    await pg.evaluate(() => { window.__S.vendas.find(v => v.id === 6).credito_usado = 0; });
    await abrirBoleta(pg, 5);
    { const v2 = await pagina(ctx, 'vendedora'); await v2.pg.evaluate(n => { window.__S.nfce = n; }, await pg.evaluate(() => window.__S.nfce)); await vendas(v2.pg);
      ok((await v2.pg.locator('.vrow[data-v="5"] td').first().innerText()).includes('NF teste'), '2.78: a vendedora também vê a etiqueta NF na venda dela');
      await v2.pg.route('**/qrcode-generator/**', r => r.fulfill({ body: QR_FALSO, contentType: 'text/javascript' }));
      await abrirBoleta(v2.pg, 5); await v2.pg.waitForSelector('#vnfce [data-nfst]', { timeout: 5000 }).catch(() => {});
      ok(await v2.pg.locator('#vnfce [data-nfst]').count() >= 1 && await v2.pg.locator('#nfemitir').count() === 0, '3.33: na boleta a vendedora reimprime a nota emitida, sem emitir');
      if (await v2.pg.locator('#vnfce [data-nfst]').count()) { await v2.pg.locator('#vnfce [data-nfst]').first().click(); await v2.pg.waitForSelector('#dlg2[open] #tmprev', { timeout: 8000 }).catch(() => {});
        ok((await v2.pg.locator('#tmprev').innerText().catch(() => '')).includes('DANFE NFC-e'), '3.33: a vendedora abre o DANFE na térmica'); }
      await v2.pg.close(); }
    // 2.74: DANFE na impressora térmica (Bluetooth), como o extrato
    await pg.evaluate(BT_FALSO);
    await pg.click('[data-nfterm]'); await pg.waitForSelector('#dlg2[open] #tmprev');
    const pv = await pg.locator('#tmprev').innerText();
    ok(pv.includes('DANFE NFC-e') && pv.includes('HOMOLOGAÇÃO - SEM VALOR') && pv.includes('3326 1246 4695 0100 0112 6500'), '2.74 térmica: prévia com DANFE, tarja de homologação e chave');
    ok(pv.includes('Pix') && pv.includes('Cartão de crédito') && pv.includes('849,00') && pv.includes('123.456.789-09') && pv.includes('333260000000001'), '2.74 térmica: pagamentos, total, CPF e protocolo');
    ok(await pg.locator('#tmprev img').count() === 1, '2.74 térmica: prévia com o QR Code');
    ok(pv.includes('12.741/2012') && pv.includes('286,40'), '2.75 térmica: tributos aproximados');
    ok(/Valor total R\$\s+949,00/.test(pv) && /Desconto R\$\s+100,00/.test(pv), '2.76 térmica: valor total e desconto da NOTA');
    ok(!(await pg.locator('#tmprev').innerText()).split('\n').some(l => l.length > 48), '2.74 térmica: nenhuma linha passa de 48 colunas');
    await print(pg, 'nfce_termica');
    await pg.click('#tmimp'); await pg.waitForFunction(() => /Impresso/.test(document.getElementById('tmimp').textContent), null, { timeout: 5000 }).catch(() => {});
    const bt = await pg.evaluate(() => window.__bt);
    const txt = Buffer.from(bt).toString('latin1');
    ok(bt.length > 1000 && Buffer.from(bt).toString('utf8').includes('DANFE NFC-e') && txt.includes('3326 1246 4695'), '2.74 térmica: texto da nota enviado à impressora');
    const ras = rasterDe(bt);
    ok(ras.linhas.length > 100 && ras.larg * 8 <= 576, `2.74 térmica: QR Code como imagem (GS v 0) dentro dos 576 pontos (${ras.larg * 8}×${ras.linhas.length})`);
    if (QRLIB) {
      const pgm = `P5 ${ras.larg * 8} ${ras.linhas.length} 255\n`, px = Buffer.alloc(ras.larg * 8 * ras.linhas.length);
      ras.linhas.forEach((l, y) => { for (let x = 0; x < ras.larg * 8; x++) px[y * ras.larg * 8 + x] = (l[x >> 3] >> (7 - (x & 7))) & 1 ? 0 : 255; });
      const arq = path.join(require('os').tmpdir(), 'nfce_qr_termica.pgm'); fs.writeFileSync(arq, Buffer.concat([Buffer.from(pgm), px]));
      const lido = require('child_process').execFileSync('python3', ['-I', '-c', 'import sys; from PIL import Image; from pyzbar.pyzbar import decode; print(decode(Image.open(sys.argv[1]))[0].data.decode())', arq]).toString().trim();
      ok(lido === await pg.evaluate(() => window.__qr) && lido.endsWith(CHAVE + '|3|2'), '2.74 térmica: QR Code impresso lido de volta (' + lido.slice(-30) + ')');
    }
    await pg.evaluate(() => document.getElementById('dlg2').close());
    // cancelar
    pg.once('dialog', d => d.accept('curto'));
    await pg.click('[data-nfcanc]'); await pg.waitForTimeout(300);
    ok((await pg.locator('#nferr').innerText()).includes('15 caracteres'), 'cancelar exige 15 caracteres');
    pg.once('dialog', d => d.accept('Cliente pediu a nota com outro CPF'));
    await pg.click('[data-nfcanc]'); await pg.waitForTimeout(400);
    ok((await pg.locator('#vnfce').innerText()).includes('cancelada') && await pg.locator('#nfemitir').count() === 1, 'cancelada: pode emitir de novo');
    ok(await pg.locator('#vnfce [data-nfdanfe]').count() === 1 && await pg.locator('#vnfce [data-nfterm]').count() === 1 && await pg.locator('#vnfce [data-nfxmlc]').count() === 1,
      '2.96: nota cancelada tem DANFE, térmica, XML da nota e XML do cancelamento');
    { const [dl] = await Promise.all([pg.waitForEvent('download'), pg.click('#vnfce [data-nfxmlc]')]);
      ok(dl.suggestedFilename().endsWith('-cancelamento.xml'), '2.96: baixa o XML do cancelamento'); }
    { const [pop] = await Promise.all([pg.waitForEvent('popup'), pg.click('#vnfce [data-nfdanfe]')]); await pop.waitForLoadState();
      ok((await pop.content()).includes('NFC-e CANCELADA'), '2.96: DANFE da nota cancelada sai com a tarja CANCELADA'); await pop.close(); }
    // 2.73: venda de R$ 10.000 ou mais sem CPF pede confirmação
    await pg.evaluate(() => document.getElementById('dlg').close());
    await abrirBoleta(pg, 7);
    const antes = await pg.evaluate(() => window.__S.fn.length);
    let msg = '';
    pg.once('dialog', d => { msg = d.message(); d.dismiss(); });
    await pg.click('#nfemitir'); await pg.waitForTimeout(300);
    ok(msg.includes('R$ 10.000') && await pg.evaluate(() => window.__S.fn.length) === antes, '2.73: venda de R$ 12.000 sem CPF pede confirmação e não envia se cancelar');
    await pg.fill('#nfcpf', '123.456.789-09'); msg = '';
    pg.once('dialog', d => { msg = d.message(); d.dismiss(); });
    await pg.click('#nfemitir'); await pg.waitForTimeout(400);
    ok(msg === '' && await pg.evaluate(() => window.__S.fn.length) === antes + 1, '2.73: com CPF não pede confirmação');
    // 2.94: dois emitentes — padrão Linum Ipanema, troca para a Gávea (MEI) na hora de emitir
    await pg.evaluate(() => { const S = window.__S; document.getElementById('dlg').close(); S.cfg.nome = 'Linum Ipanema';
      S.cfg2 = Object.assign({}, S.cfg, { id: 2, nome: 'Linum Gávea (MEI)', cnpj: '65353004000107', crt: '4', cfop: '5102', serie: 1, ie: '99999999' }); });
    await abrirBoleta(pg, 6);
    ok(await pg.locator('#nfemit').count() === 1 && await pg.locator('#nfemit').inputValue() === '1'
      && (await pg.locator('#nfemit option').allInnerTexts()).some(t => t.includes('Gávea') && t.includes('65.353.04/0001-07')), '2.94: "Emitir por" vem em Linum Ipanema e oferece a Gávea com o CNPJ');
    await pg.selectOption('#nfemit', '2'); await pg.waitForTimeout(300);
    ok(await pg.locator('#nfemit').inputValue() === '2', '2.94: troca para a Gávea');
    msg = ''; pg.removeAllListeners('dialog');   // o "once" do teste anterior (com CPF) não chegou a ser usado
    pg.once('dialog', d => { msg = d.message(); d.accept(); });
    await pg.click('#nfemitir'); await pg.waitForTimeout(400);
    const eg = await pg.evaluate(() => window.__S.fn.filter(x => x[1].acao === 'emitir').pop()[1]);
    ok(msg.includes('Gávea') && msg.includes('65353004000107') && eg.venda === 6 && eg.emitente === 2, '2.94: confirma o CNPJ da Gávea e manda emitente 2');
    ok((await pg.locator('#vnfce').innerText()).includes('Linum Gávea (MEI)'), '2.94: a nota aparece com o nome do emitente');
    await pg.click('#nfcfg'); await pg.waitForSelector('#nfc_emit');
    ok(await pg.locator('#nfc_emit').inputValue() === '2' && await pg.locator('#nfc_crt').inputValue() === '4' && await pg.locator('#nfc_cnpj').inputValue() === '65353004000107',
      '2.94: Configurar NFC-e abre no emitente da Gávea (CRT 4)');
    await pg.fill('#nfc_fone', '21 3333-4444');
    await pg.click('#nfcsalvar'); await pg.waitForTimeout(300);
    const cg = await ultimaRpc(pg, 'lin_nfce_config_salvar');
    ok(cg && cg.p.id === 2 && cg.p.crt === '4', '2.94: salva a configuração da Gávea (id 2)');
    await pg.click('#nfcfg'); await pg.waitForSelector('#nfc_emit');
    await pg.selectOption('#nfc_emit', '1'); await pg.waitForTimeout(300);
    ok(await pg.locator('#nfc_cnpj').inputValue() === '46469501000112', '2.94: troca para a configuração de Ipanema');
    await pg.evaluate(() => document.getElementById('dlg2').close());
    // 2.97: venda com nota de TESTE da Ipanema e a Gávea em produção: "Emitir por" continua à vista
    await pg.evaluate(() => { const d = document.getElementById('dlg2'); if (d.open) d.close(); document.getElementById('dlg').close(); window.__S.cfg2.ambiente = 1; });
    await abrirBoleta(pg, 7);
    ok(await pg.locator('#nfemit').count() === 1 && await pg.locator('#nfemitir').count() === 0 && (await pg.locator('#vnfce').innerText()).includes('já tem nota autorizada'),
      '2.97: com nota de teste da Ipanema, "Emitir por" aparece (sem o botão de emitir pela Ipanema)');
    await pg.selectOption('#nfemit', '2'); await pg.waitForTimeout(300);
    ok(await pg.locator('#nfemitir').count() === 1 && (await pg.locator('#vnfce').innerText()).includes('produção'), '2.97: trocando para a Gávea (produção) aparece Emitir NFC-e');
    // 3.0: com nota válida (produção) pela Gávea, a venda não emite mais nada, nem teste
    for (const i of ['dlg2', 'dlg']) await pg.evaluate(i => { const d = document.getElementById(i); if (d.open) d.close(); }, i);
    await pg.evaluate(() => window.__S.nfce.push({ id: 900, venda_id: 7, emitente: 2, ambiente: 1, serie: 1, numero: 1, criado_em: new Date().toISOString(), valor: 100, chave: '33261265353004000107650010000000011000000019', situacao: 'autorizada', protocolo: '233262960059431' }));
    await abrirBoleta(pg, 7);
    { const t = await pg.locator('#vnfce').innerText();
      ok(await pg.locator('#nfemit').count() === 0 && await pg.locator('#nfemitir').count() === 0 && t.includes('já tem nota fiscal válida pela Linum Gávea') && t.includes('cancele essa antes') && t.includes('produção'),
        '3.0: com nota válida pela Gávea, sem "Emitir por" nem Emitir NFC-e (nem teste)'); }
    await pg.evaluate(() => { const S = window.__S; S.nfce = S.nfce.filter(n => n.id !== 900); });
    // 2.96: aba Notas fiscais (só a Dona/admin)
    for (const i of ['dlg2', 'dlg']) await pg.evaluate(i => { const d = document.getElementById(i); if (d.open) d.close(); }, i);
    await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
    ok(await pg.locator('#abaNotas').isVisible(), '2.96: Dona vê a aba Notas fiscais');
    await pg.click('#abaNotas'); await pg.waitForSelector('#nftab');
    ok((await pg.locator('#nftab tbody').innerText()).includes('Nenhuma nota'), '2.96: abre em produção (as notas do teste são de homologação)');
    await pg.selectOption('#nfamb', '2'); await pg.waitForSelector('#nftab [data-nfv]');
    const linhas = await pg.locator('#nftab tbody tr').count(), total = await pg.evaluate(() => window.__S.nfce.length);
    ok(linhas === total && linhas > 1, `2.96: teste lista todas as notas (${linhas})`);
    ok((await pg.locator('#nftab').innerText()).includes('cancelada') && await pg.locator('#nftab [data-nfxmlc]').count() >= 1, '2.96: nota cancelada na lista com o XML do cancelamento');
    await pg.selectOption('#nfsit', 'cancelada'); await pg.waitForSelector('#nftab');  await pg.waitForTimeout(300);
    ok(await pg.locator('#nftab tbody tr').count() === await pg.evaluate(() => window.__S.nfce.filter(x => x.situacao === 'cancelada').length), '2.96: filtro de situação');
    { const [dl] = await Promise.all([pg.waitForEvent('download'), pg.click('#nfcsv')]);
      const t = fs.readFileSync(await dl.path(), 'utf8'); ok(dl.suggestedFilename().startsWith('notas-fiscais-linum') && t.includes('cancelada') && t.includes('Motivo do cancelamento'), '2.96: CSV das notas'); }
    await pg.click('#nftab [data-nfv]'); await pg.waitForSelector('#dlg[open] #vnfce');
    ok(await pg.locator('#dlg[open]').count() === 1, '2.96: o número da venda abre a boleta');
    await pg.evaluate(() => document.getElementById('dlg').close());
    { const v3 = await pagina(ctx, 'vendedora'); await v3.pg.click('.barra .grupo[data-g="vendas"]'); await v3.pg.waitForTimeout(150);
      ok(!(await v3.pg.locator('#abaNotas').isVisible()), '2.96: vendedora não vê a aba Notas fiscais'); await v3.pg.close(); }
    // 2.98/2.99: Estoque vê e imprime as notas (sem emitir, cancelar, inutilizar nem configurar)
    { const e = await pagina(ctx, 'estoque'); e.pg.on('dialog', d => d.accept());
      await e.pg.evaluate(([n, c2]) => { window.__S.nfce = n; window.__S.cfg2 = c2; }, await pg.evaluate(() => [window.__S.nfce, window.__S.cfg2]));
      await e.pg.click('.barra .grupo[data-g="vendas"]'); await e.pg.waitForTimeout(150);
      ok(await e.pg.locator('#abaNotas').isVisible(), '2.98: Estoque vê a aba Notas fiscais');
      await e.pg.click('#abaNotas'); await e.pg.waitForSelector('#nftab'); await e.pg.selectOption('#nfamb', '2'); await e.pg.waitForSelector('#nftab [data-nfv]');
      ok(await e.pg.locator('#nftab tbody tr').count() === await e.pg.evaluate(() => window.__S.nfce.length), '2.98: Estoque vê todas as notas (de todas as vendedoras)');
      ok(await e.pg.locator('#nftab [data-nfterm]').count() >= 1, '2.98: Estoque imprime na térmica pela lista');
      await e.pg.fill('#nfvnum', '7'); await e.pg.click('#nfvabrir'); await e.pg.waitForSelector('#dlg[open] #vnfce .campo'); await e.pg.waitForTimeout(300);
      ok((await e.pg.locator('#dlg[open]').innerText()).includes('Venda nº 7') && (await ultimaRpc(e.pg, 'lin_nfce_venda')).p_venda === 7, '2.98: abre a venda de outra vendedora pelo número');
      ok(await e.pg.locator('#dlg [data-nfcanc]').count() === 0 && await e.pg.locator('#dlg [data-nfinut]').count() === 0 && await e.pg.locator('#nfcfg').count() === 0
        && await e.pg.locator('#dlg [data-nfobs]').count() === 0, '2.98: sem Cancelar, Inutilizar, Configurar nem editar observação interna');
      ok(await e.pg.locator('#dlg [data-nfterm]').count() >= 1 && await e.pg.locator('#dlg [data-nfdanfe]').count() >= 1, '2.98: térmica e DANFE na venda');
      ok(await e.pg.locator('#nfemitir').count() === 0 && await e.pg.locator('#nfemit').count() === 0 && await e.pg.locator('#dlg [data-nfcons]').count() === 0
        && (await e.pg.locator('#vnfce').innerText()).includes('fale com a Dona'), '2.99: Estoque não emite (sem Emitir NFC-e nem Emitir por)');
      ok((await e.pg.locator('label[for="nfvnum"]').textContent()).trim() === 'Ver e imprimir a nota de uma venda', '2.99: caixa da aba diz ver e imprimir');
      await e.pg.click('#vfechar'); await e.pg.waitForSelector('#nftab');
      await e.pg.click('#nftab [data-nfv]'); await e.pg.waitForSelector('#dlg[open] #vnfce');
      ok(await e.pg.locator('#vcanc').count() === 0 && (await ultimaRpc(e.pg, 'lin_nfce_venda')) !== null, '2.98: o nº da venda na lista abre o resumo (sem a boleta completa)');
      ok(e.erros.length === 0, 'sem erro de JavaScript (Estoque) ' + e.erros.join(' | ')); await e.pg.close(); }
    ok(erros.length === 0, 'sem erro de JavaScript (Dona) ' + erros.join(' | '));

    const cel = await b.newContext({ viewport: { width: 390, height: 844 } });
    const m = await pagina(cel, 'dono');
    await abrirBoleta(m.pg, 5);
    ok(await m.pg.evaluate(() => document.getElementById('dlg').scrollWidth <= document.getElementById('dlg').clientWidth + 1), 'celular: boleta com a NFC-e sem rolagem lateral');
    ok(m.erros.length === 0, 'sem erro de JavaScript (celular) ' + m.erros.join(' | '));
  } catch (e) { falhas++; console.log('FALHOU  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
