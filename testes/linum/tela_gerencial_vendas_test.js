// Teste de tela do Gerencial — Vendas Rede e Análise de vendas (Sistema Linum 2.37), Playwright do Node, Supabase IMITADO.
// Dados FICTÍCIOS. Confere: KPIs (bruto, taxas, líquido, ticket), tabelas por loja/bandeira/parcelas/horário, mês a mês,
// Análise (outras vendas só nos totais, melhor dia, datas comemorativas, top 15), CSV da Rede (";" e vírgula decimal, hora
// 12 h → +12, cancelada fora, NSU repetido pulado, terminal → loja), Pix do mês, outras vendas, terminais, celular.
// Uso: node testes/linum/tela_gerencial_vendas_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8835;
const DADOS = { papel: 'dono', minha_loja: null, comissao_pct: 0, lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }], produtos: [], estoque: [] };
let ID = 0;
const V = (data, hora, term, loja, modal, tipo, parc, band, bruto, txp, nsu) => ({ id: ++ID, data, hora, terminal: term, loja, modalidade: modal, tipo, parcelas: parc, bandeira: band,
  bruto, mdr_pct: txp, mdr_val: +(bruto * txp / 100).toFixed(2), ant_pct: 0, ant_val: 0, tx_pct: txp, tx_val: +(bruto * txp / 100).toFixed(2), liquido: +(bruto * (1 - txp / 100)).toFixed(2),
  prazo: '', nsu, chave: [data, hora, term, bruto.toFixed(2)].join('|') + '|1', importacao_id: 1, criado_em: '2026-11-06T03:00:00Z', criado_nome: 'Carga (Nervia)' });
const REDE = [
  V('2026-05-10', '15:00:00', 'T1', 'Ipanema', 'crédito', 'parcelado sem juros', 3, 'Visa', 1000, 4, '1'),
  V('2026-05-10', '16:30:00', 'T2', 'Gávea', 'débito', 'à vista', 1, 'Mastercard', 500, 1, '2'),
  V('2026-10-01', '11:20:00', 'T1', 'Ipanema', 'crédito', 'à vista', 1, 'Visa', 300, 3, '3'),
  V('2026-10-02', '18:05:00', 'T2', 'Gávea', 'crédito', 'parcelado sem juros', 6, 'Elo', 1200, 6, '4'),
  V('2026-09-30', null, 'PIX-QR', 'Não identificada', 'Pix', 'à vista', 1, 'Pix', 400, 0, null),
];
const OUTRAS = [{ id: 1, data: '2026-10-31', loja: 'Ipanema', valor: 1000, descricao: 'Venda no caderno', criado_em: '2026-11-06T03:00:00Z', criado_nome: 'Carga' }];
// 2.54: vendas do sistema para a conferência com a Rede (nº 7 pelo CV '3'; nº 8 provável com a de NSU 4; nº 9 sem Rede;
// nº 6 só Pix, de 10/05, faz a conferência começar ali → as duas da Rede de 10/05 ficam "sem venda no sistema")
const pg_ = (forma, valor, cv) => ({ forma, valor, parcelas: 1, ...(cv !== undefined ? { cv } : {}) });
const VENDAS = [
  { id: 6, data: '2026-05-10', loja_id: 'l-ipa', vendedora_nome: 'Vera', valor_total: 90, pagamentos: [pg_('pix', 90)] },
  { id: 7, data: '2026-10-01', loja_id: 'l-ipa', vendedora_nome: 'Vera', valor_total: 300, pagamentos: [pg_('credito', 300, '3')] },
  { id: 8, data: '2026-10-02', loja_id: 'l-gav', vendedora_nome: 'Bia', valor_total: 1200, pagamentos: [pg_('credito', 1200, '')] },
  { id: 9, data: '2026-10-02', loja_id: 'l-ipa', vendedora_nome: 'Vera', valor_total: 50, pagamentos: [pg_('debito', 50, '999888')] },
];
const TERM = [{ terminal: 'T1', loja: 'Ipanema', observacao: '' }, { terminal: 'T2', loja: 'Gávea', observacao: '' }, { terminal: 'SD172674', loja: 'Ipanema', observacao: '' }];

const FALSO = `(() => {
  const D = ${JSON.stringify(DADOS)};
  const db = window.__db = { lin_ger_rede: ${JSON.stringify(REDE)}, lin_ger_outras_vendas: ${JSON.stringify(OUTRAS)}, lin_ger_terminais: ${JSON.stringify(TERM)},
    lin_ger_importacoes: [], lin_ger_lancamentos: [], lin_ger_regras: [], lin_ger_consideracoes: [], lin_vendas: ${JSON.stringify(VENDAS)} };
  window.__rpc = [];
  const ok = data => Promise.resolve({ data, error: null });
  const consulta = tab => { const q = { select: () => q, eq: () => q, neq: () => q, in: () => q, or: () => q, gte: () => q, lte: () => q, order: () => q, limit: () => q, is: () => q,
    range: (a, b) => ok(JSON.parse(JSON.stringify((db[tab] || []).slice(a, b + 1)))),
    maybeSingle: () => ok({ admin: false }), then: (r, j) => ok(JSON.parse(JSON.stringify(db[tab] || []))).then(r, j) }; return q; };
  let seq = 100;
  const fn = {
    lin_estoque_ler: () => JSON.parse(JSON.stringify(D)),
    lin_meu_horario: () => ({ liberado: true }),
    lin_minhas_permissoes: () => ({ producao: false, producao_valores: false }),
    lin_ger_rede_importar: a => { const p = a.p; let novas = 0, rep = 0, sem = 0;
      p.vendas.forEach(v => { if (db.lin_ger_rede.some(x => x.chave === v.chave || (v.nsu && x.nsu === v.nsu))) { rep++; return; }
        const loja = v.loja || (db.lin_ger_terminais.find(t => t.terminal === v.terminal) || {}).loja || 'Não identificada'; if (loja === 'Não identificada') sem++;
        db.lin_ger_rede.push({ id: ++seq, mdr_pct: 0, mdr_val: 0, ant_pct: 0, ant_val: 0, tx_pct: 0, tx_val: 0, prazo: '', tipo: '', bandeira: '', parcelas: 1, ...v, loja, liquido: v.liquido ?? v.bruto }); novas++; });
      db.lin_ger_importacoes.unshift({ id: ++seq, conta: 'rede', arquivo: p.arquivo, novos: novas, repetidos: rep, criado_em: new Date().toISOString(), criado_nome: 'Gorette' });
      return { novas, repetidas: rep, sem_loja: sem }; },
    lin_ger_rede_excluir: a => { if ((a.p_motivo || '').length < 5) throw new Error('Escreva o motivo da exclusão (ao menos 5 letras)'); db.lin_ger_rede = db.lin_ger_rede.filter(r => r.id !== a.p_id); },
    lin_ger_outra_venda_salvar: a => { db.lin_ger_outras_vendas.push({ id: ++seq, ...a.p, valor: Number(a.p.valor) }); return seq; },
    lin_ger_outra_venda_excluir: a => { db.lin_ger_outras_vendas = db.lin_ger_outras_vendas.filter(o => o.id !== a.p_id); },
    lin_ger_terminal_salvar: a => { if (!a.p_terminal) throw new Error('Informe o código do terminal'); db.lin_ger_terminais = db.lin_ger_terminais.filter(t => t.terminal !== a.p_terminal).concat([{ terminal: a.p_terminal, loja: a.p_loja, observacao: a.p_observacao }]); },
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u-dono' } } } }) },
    from: tab => consulta(tab),
    rpc: async (nome, args) => { window.__rpc.push([nome, JSON.parse(JSON.stringify(args || {}))]);
      try { return { data: fn[nome] ? fn[nome](args || {}) : null, error: null }; } catch (e) { return { data: null, error: { message: e.message } }; } } }) };
})();`;
const CHART = 'window.__graficos = 0; window.Chart = class { constructor(el, cfg) { window.__graficos++; this.cfg = cfg; } destroy() {} };';
// CSV fictício no formato do portal: ";" e vírgula decimal; hora 12 h sem AM/PM; uma cancelada; NSU 3 já importado; terminal novo T9
const CSV = ['Relatório de vendas', 'data da venda;hora da venda;status da venda;valor da venda original;modalidade;tipo;número de parcelas;bandeira;taxa MDR;valor MDR;taxa de antecipação;valor da antecipação;valor líquido;NSU/CV;número do terminal',
  '03/11/2026;03:15:00;aprovada;1.250,00;crédito;parcelado sem juros;5;Visa;2,60%;32,50;2,00%;25,00;1.192,50;000777;0172674',
  '03/11/2026;10:40:00;aprovada;180,00;débito;à vista;1;Elo;1,10%;1,98;0,00%;0,00;178,02;000778;T9',
  '04/11/2026;05:00:00;cancelada;99,00;crédito;à vista;1;Visa;3,00%;2,97;0,00%;0,00;96,03;000779;T2',
  '01/10/2026;11:20:00;aprovada;300,00;crédito;à vista;1;Visa;3,00%;9,00;0,00%;0,00;291,00;000003;T1'].join('\r\n');

// formato de 11/2026 (cabeçalho igual ao do portal; linhas fictícias): terminal em "código da maquininha", antecipação = "recebimento automático"
const CAB2 = 'data da venda;hora da venda;status da venda;valor da venda original;valor da venda atualizado;modalidade;tipo;pré-autorizado;número de parcelas;bandeira;taxa MDR;valor MDR;taxa de recebimento automático;valor taxa de recebimento automático;taxas descontadas (MDR+recebimento automático);valor total das taxas descontadas (MDR+recebimento automático);valor líquido;NSU/CV;Prazo de recebimento;resumo de vendas/número do lote;número da autorização (Auto);número do estabelecimento;nome do estabelecimento;CNPJ;número do cartão;id carteira digital;meio de pagamento;tipo de maquininha;código da maquininha;TID;número do pedido;taxa de embarque;cancelada pelo estabelecimento;data do cancelamento;valor cancelado;em disputa de chargeback;data que entrou em disputa de chargeback;resolução do chargeback;data da resolução do chargeback;nacionalidade do cartão;moeda estrangeira (DCC);cartão pré-pago;ID Transação';
const CSV2 = [CAB2,
  '14/11/2026;05:32:54;aprovada;1.000,00;1.000,00;crédito;parcelado sem juros;-;8;Visa;2,62%;26,20;5,39%;53,90;8,01%;80,10;919,90;11111111;No dia Seguinte;1;X;1;LOJA TESTE;0;4900******0000;;maquininha;POO;SD172674;;;0,00;não;;;não;;;;nacional;não;não;',
  '13/11/2026;11:30:05;aprovada;200,00;200,00;débito;à vista;-;1;Elo;1,04%;2,08;-;0,00;1,04%;2,08;197,92;22222222;1  dia útil;1;X;1;LOJA TESTE;0;4900******0001;;maquininha;POO;T2;;;0,00;não;;;não;;;;nacional;não;não;',
  '13/11/2026;10:00:00;aprovada;300,00;300,00;crédito;à vista;-;1;Visa;1,64%;4,92;1,26%;3,78;2,90%;8,70;291,30;33333333;No dia Seguinte;1;X;1;LOJA TESTE;0;4900******0002;;maquininha;POO;T2;;;0,00;sim;13/11/2026;300,00;não;;;;nacional;não;não;'].join('\r\n');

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
  pg.on('pageerror', e => erros.push(String(e)));
  pg.on('dialog', d => d.accept(pg.__resposta || ''));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO.replace('"papel":"dono"', `"papel":"${papel}"`), contentType: 'text/javascript' }));
  await pg.route('**/cdnjs.cloudflare.com/**', r => r.fulfill({ body: CHART, contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=estoque`);
  await pg.waitForSelector('#app:not(.oculto)');
  return { pg, erros };
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const kpis = pg => pg.locator('.kpis .kpi b').allInnerTexts();
const TIT = { ger_rede: 'Vendas Rede', ger_analise: 'Análise de vendas', ger_geral: 'Visão geral', ger_cat: 'Categorias', ger_lanc: 'Lançamentos', ger_cons: 'Considerações', ger_imp: 'Importar extratos' };
const aba = async (pg, v) => { await pg.click('#grp_gerencial'); await pg.click(`.aba[data-v="${v}"]`); await pg.waitForSelector(`.cabtela h2:has-text("${TIT[v]}")`); };
const rpc = (pg, nome) => pg.evaluate(n => window.__rpc.filter(x => x[0] === n).map(x => x[1]), nome);
const brl = t => t.replace(/\s/g, ' ');

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true });
    const v = await pagina(ctx, 'vendedora');
    ok(!(await v.pg.locator('.aba[data-v="ger_rede"]').isVisible()), 'vendedora não vê Vendas Rede');
    await v.pg.close();
    const { pg, erros } = await pagina(ctx, 'dono');
    await aba(pg, 'ger_rede');
    ok(await pg.locator('#tela canvas').count() === 4, '4 gráficos em Vendas Rede');
    await pg.selectOption('#gvano', '');
    let k = (await kpis(pg)).map(brl);
    const cf = (await pg.locator('#gvconf .kpi b').allInnerTexts());
    ok(cf.join('|') === '1|1|2|1', 'conferência: 1 pelo CV, 1 provável, 2 da Rede sem venda, 1 venda sem Rede ' + cf.join('|'));
    ok((await pg.locator('#gvsemrede').innerText()).includes('Venda nº 9') && (await pg.locator('#gvredesem').innerText()).includes('10/05/2026'), 'listas da conferência');
    const det = await pg.locator('.card:has(> .cabtela h2:text-is("Detalhamento"))').innerText();
    ok(det.includes('nº 7 ✓') && det.includes('nº 8 ?'), 'detalhamento mostra a venda ligada (✓ pelo CV, ? provável)');
    // bruto 1000+500+300+1200+400 = 3400; taxas 40+5+9+72 = 126; líquido 3274; ticket 680
    ok(k[0] === 'R$ 3.400,00' && k[1] === 'R$ 126,00' && k[2] === 'R$ 3.274,00' && k[3] === 'R$ 680,00', 'KPIs: bruto, taxas, líquido e ticket ' + k.join(' | '));
    const lojas = await pg.locator('.card:has(> h2:text-is("Por loja"))').innerText();
    ok(lojas.includes('Gávea') && lojas.includes('1.700,00') && lojas.includes('Não identificada'), 'tabela por loja');
    ok((await pg.locator('.card:has(> h2:text-is("Por número de parcelas"))').innerText()).includes('6x'), 'por parcelas');
    ok((await pg.locator('.card:has(> h2:text-is("Mês a mês por ano"))').innerText()).includes('1.500'), 'mês a mês por ano (maio: 1.500)');
    await pg.selectOption('#gvloja', 'Gávea');
    k = (await kpis(pg)).map(brl);
    ok(k[0] === 'R$ 1.700,00', 'filtro de loja');
    await pg.selectOption('#gvloja', '');
    const [dl] = await Promise.all([pg.waitForEvent('download'), pg.click('#gvcsv')]);
    ok(fs.readFileSync(await dl.path(), 'utf8').split('\r\n').length === 6, 'CSV do detalhamento');
    await print(pg, 'gv_rede');
    // 2.87: relatório diário (padrão = último dia importado, 02/10/2026)
    await pg.click('#gvdiario');
    await pg.waitForSelector('#gvdkpis');
    ok((await pg.locator('#gvdtit').innerText()).includes('Sexta, 02/10/2026'), 'diário abre no último dia importado');
    k = (await kpis(pg)).map(brl);
    ok(k[0] === 'R$ 1.200,00' && k[1] === 'R$ 72,00' && k[2] === 'R$ 1.128,00' && k[4] === 'R$ 1.500,00', 'diário: bruto, taxas, líquido e mês até o dia ' + k.join(' | '));
    const cmp = (await pg.locator('#gvdcomp').innerText()).replace(/\s+/g, ' ');
    ok(cmp.includes('▲ 300%') && cmp.includes('01/10/2026') && cmp.includes('(sexta, 25/09/2026): sem venda'), 'diário: comparação com o dia anterior e a semana anterior ' + cmp);
    const vd = await pg.locator('#gvdvendas').innerText();
    ok(vd.includes('18:05') && vd.includes('Elo') && vd.includes('nº 8 ?') && !vd.includes('11:20'), 'diário: vendas só do dia, com a venda do sistema');
    ok((await pg.locator('#gvdconf').innerText()).includes('Venda nº 9'), 'diário: conferência do dia (venda no cartão sem a Rede)');
    const dm = await pg.locator('#gvdmes').innerText();
    ok(dm.includes('01/10/2026') && dm.includes('02/10/2026') && dm.includes('1.500,00'), 'diário: dia a dia do mês com o total');
    await pg.click('#gvdant');
    ok((await pg.locator('#gvdtit').innerText()).includes('01/10/2026') && (await kpis(pg)).map(brl)[0] === 'R$ 300,00', 'diário: ◀ vai ao dia anterior com venda');
    await pg.click('.gvdlin[data-d="2026-10-02"]');
    ok((await pg.locator('#gvdtit').innerText()).includes('02/10/2026'), 'diário: clique no dia a dia abre o dia');
    await pg.fill('#gvddia', '2026-05-10'); await pg.dispatchEvent('#gvddia', 'change');
    ok((await pg.locator('#gvdtit').innerText()).includes('Dia das Mães') && (await pg.locator('#gvdvendas tbody tr').count()) === 3, 'diário: escolher a data (10/05, Dia das Mães, 2 vendas + total)');
    await pg.selectOption('#gvdloja', 'Gávea');
    ok((await kpis(pg)).map(brl)[0] === 'R$ 500,00', 'diário: filtro de loja');
    await pg.selectOption('#gvdloja', '');
    const [dd] = await Promise.all([pg.waitForEvent('download'), pg.click('#gvdcsv')]);
    ok(dd.suggestedFilename() === 'linum-vendas-rede-2026-05-10.csv' && fs.readFileSync(await dd.path(), 'utf8').split('\r\n').length === 3, 'diário: CSV do dia');
    await print(pg, 'gv_rede_diario');
    await pg.click('#gvvoltar');
    await pg.waitForSelector('#gvdiario');
    ok(await pg.locator('#gvdkpis').count() === 0, 'diário: voltar para Vendas Rede');
    // importar CSV
    await pg.setInputFiles('#gvarq', { name: 'Rede_Rel_Vendas_11_2026.csv', mimeType: 'text/csv', buffer: Buffer.from(CSV, 'utf8') });
    await pg.waitForSelector('#gvok');
    const conf = await pg.locator('.card', { hasText: 'Confira' }).innerText();
    ok(conf.includes('1 cancelada(s)/negada(s) fora') && conf.includes('15:15') && conf.includes('10:40'), 'CSV: cancelada fora; hora 03 vira 15h, 10 fica');
    ok(conf.includes('sem loja') && conf.includes('já importada'), 'terminal sem cadastro e NSU já importado');
    ok(conf.includes('SD172674') && (await pg.locator('#gvtsl').innerText()).includes('T9') && !(await pg.locator('#gvtsl').innerText()).includes('172674'),
      'terminal "0172674" do arquivo reconhecido como SD172674; só o T9 pede cadastro');
    await pg.selectOption('#gvtsl0', 'Gávea'); await pg.click('[data-gvtsl="0"]');
    await pg.waitForFunction(() => !document.querySelector('#gvtsl'));
    ok((await rpc(pg, 'lin_ger_terminal_salvar'))[0].p_terminal === 'T9', 'terminal cadastrado na própria conferência');
    await pg.click('#gvok');
    await pg.waitForFunction(() => !document.querySelector('#gvok'));
    const im = (await rpc(pg, 'lin_ger_rede_importar'))[0].p.vendas.sort((x, y) => y.bruto - x.bruto);
    ok(im.length === 2 && im[0].bruto === 1250 && im[0].tx_val === 57.5 && im[0].liquido === 1192.5 && im[0].nsu === '777' && im[0].hora === '15:15:00' && im[0].loja === 'Ipanema'
      && im[0].terminal === 'SD172674' && im[0].chave === '2026-11-03|15:15:00|SD172674|1250.00|1' && im[1].loja === 'Gávea', 'vendas enviadas com taxas, NSU sem zeros, chave e loja pelo terminal ' + JSON.stringify(im[0]));
    ok(!(await pg.locator('.msg.ok').innerText()).includes('sem loja'), 'sem aviso de venda sem loja depois do cadastro');
    // formato novo do portal (11/2026)
    const r2 = await pg.evaluate(t => gvLerRede(t), CSV2);
    const a2 = r2.linhas.find(l => l.nsu === '11111111'), b2 = r2.linhas.find(l => l.nsu === '22222222');
    ok(r2.linhas.length === 2 && r2.fora === 1 && !r2.semColTerminal, 'formato 11/2026: cancelada pelo estabelecimento fica fora ' + JSON.stringify(r2.fora));
    ok(a2.terminal === 'SD172674' && a2.loja === 'Ipanema' && b2.loja === 'Gávea' && a2.hora === '17:32:54' && a2.parcelas === 8,
      'formato 11/2026: loja pelo "código da maquininha" ' + JSON.stringify(a2));
    ok(a2.mdr_pct === 2.62 && a2.ant_pct === 5.39 && a2.ant_val === 53.9 && a2.tx_pct === 8.01 && a2.tx_val === 80.1 && a2.liquido === 919.9,
      'formato 11/2026: MDR, recebimento automático e total de taxas');
    if (process.env.REDE_CSV) { // conferência local com um arquivo real (não vai para o GitHub)
      const rr = await pg.evaluate(t => gvLerRede(t), fs.readFileSync(process.env.REDE_CSV, 'utf8'));
      const pl = {}; rr.linhas.forEach(l => { pl[l.loja || 'SEM LOJA'] = (pl[l.loja || 'SEM LOJA'] || 0) + l.bruto; });
      console.log('REDE_CSV:', rr.linhas.length, 'vendas, fora', rr.fora, 'sem coluna terminal', rr.semColTerminal, JSON.stringify(pl),
        'taxas', rr.linhas.reduce((a, l) => a + l.tx_val, 0).toFixed(2), 'líquido', rr.linhas.reduce((a, l) => a + l.liquido, 0).toFixed(2), 'erros de soma',
        rr.linhas.filter(l => Math.abs(l.bruto - l.tx_val - l.liquido) > 0.011).length);
    }
    // Pix do mês e outras vendas
    await pg.click('#gvpix');
    await pg.fill('#gvfm', '2026-10'); await pg.fill('#gvfv', '5.167,00'); await pg.click('#gvfok');
    await pg.waitForFunction(() => !document.querySelector('#dlg[open]'));
    const px = (await rpc(pg, 'lin_ger_rede_importar'))[1].p.vendas[0];
    ok(px.chave === 'pix|2026-10' && px.data === '2026-10-31' && px.bruto === 5167 && px.terminal === 'PIX-QR', 'Pix do mês no último dia do mês');
    await pg.click('#gvout');
    await pg.fill('#gvfm', '2026-02'); await pg.selectOption('#gvfl', 'Gávea'); await pg.fill('#gvfv', '2.000'); await pg.click('#gvfok');
    await pg.waitForFunction(() => !document.querySelector('#dlg[open]'));
    const ov = (await rpc(pg, 'lin_ger_outra_venda_salvar'))[0].p;
    ok(ov.data === '2026-02-28' && ov.loja === 'Gávea' && ov.valor === 2000, 'outra venda no último dia de fevereiro');
    // terminais
    await pg.click('#gvter');
    await pg.fill('#gvtt', 'T9'); await pg.selectOption('#gvtl', 'Gávea'); await pg.click('#gvtok');
    await pg.waitForSelector('#dlg[open] td:has-text("T9")');
    ok((await rpc(pg, 'lin_ger_terminal_salvar'))[0].p_loja === 'Gávea', 'cadastrar terminal');
    await pg.click('#gvtx');
    // Análise de vendas
    await aba(pg, 'ger_analise');
    await pg.selectOption('#gvano', '2026'); await pg.selectOption('#gvmes', '10');
    k = (await kpis(pg)).map(brl);
    // out/26: maquininha 300 + 1200 + Pix 5167 (31/10) = 6667; outras 1000 → 7667; 3 dias
    ok(k[0] === 'R$ 7.667,00' && k[1] === '3' && k[3] === '31/10/2026', 'Análise: total com outras vendas, dias com venda e melhor dia ' + k.join(' | '));
    await pg.selectOption('#gvmes', '05');
    const comem = await pg.locator('.card', { hasText: 'Datas comemorativas' }).innerText();
    ok(comem.includes('Dia das Mães') && comem.includes('10/05/2026'), 'Dia das Mães calculado (2º domingo de maio)');
    ok((await pg.locator('.card', { hasText: 'Top 15' }).innerText()).includes('Dia das Mães'), 'top 15 com a data comemorativa');
    ok(await pg.locator('#tela canvas').count() === 4, '4 gráficos na Análise');
    await print(pg, 'gv_analise');
    const cel = await b.newContext({ viewport: { width: 390, height: 844 } });
    const c = await pagina(cel, 'dono');
    await aba(c.pg, 'ger_rede');
    ok(await c.pg.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1), 'celular: sem rolagem lateral (Vendas Rede)');
    await c.pg.click('#gvdiario'); await c.pg.waitForSelector('#gvdkpis');
    ok(await c.pg.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1), 'celular: sem rolagem lateral (relatório diário)');
    await c.pg.click('#gvvoltar');
    await aba(c.pg, 'ger_analise');
    ok(await c.pg.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1), 'celular: sem rolagem lateral (Análise)');
    await print(c.pg, 'gv_celular');
    ok(erros.length === 0 && c.erros.length === 0, 'sem erro de JavaScript ' + erros.concat(c.erros).join(' | '));
  } catch (e) { falhas++; console.log('FALHOU  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
