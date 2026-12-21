// Teste de tela da PRÉ-VENDA do Sistema Linum (versão 3.4) com o Playwright do Node e um Supabase IMITADO no navegador.
// Dados FICTÍCIOS. As regras do banco estão nos testes SQL (testes/teste_sql.sql, "linum 3.4").
// Confere: "Salvar como pré-venda" exige a pendência e guarda o que estava na tela (sem registrar a venda); quadro
// "Pré-vendas em aberto"; Continuar relê preço e estoque de agora e avisa o que mudou; registrar vende pela pré-venda;
// descartar com motivo; Dono continua a de outra pessoa; quem não fez não vê os botões; celular.
// Uso: node testes/linum/tela_prevenda_test.js [pasta_prints]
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
    variantes: [{ id: 'v1', cor: 'Natural', tamanho: 'G', edicao: '' }] },
    { id: 'p2', referencia: 'CO3253', descricao: 'Colar sem preço', categoria: 'Colar', preco_venda: 0,
    variantes: [{ id: 'v2', cor: 'Ouro velho', tamanho: 'Único', edicao: '' }] },
    { id: 'p4', referencia: 'A10', descricao: 'Ordem Saia', categoria: 'Saia', preco_venda: 300, variantes: [{ id: 'v40', cor: 'Rosa', tamanho: 'P', edicao: '' }] },
    { id: 'p3', referencia: 'A3', descricao: 'Ordem Blusa', categoria: 'Blusa', preco_venda: 200,
    variantes: [{ id: 'v30', cor: 'Azul', tamanho: 'G', edicao: '' }, { id: 'v31', cor: 'Verde', tamanho: 'P', edicao: '' },
      { id: 'v32', cor: 'Azul', tamanho: 'P', edicao: '' }, { id: 'v33', cor: 'Azul', tamanho: 'M', edicao: '' }] }],
  estoque: [['v1', 'l-ipa', 5], ['v2', 'l-ipa', 5], ['v40', 'l-ipa', 1], ['v30', 'l-ipa', 2], ['v31', 'l-ipa', 1], ['v32', 'l-ipa', 1], ['v33', 'l-ipa', 1]],
};

const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, rpc: [], vendas: [], itens: [], cli: [{ id: 'c1', nome: 'Ana Souza', telefone: '21999990000' }],
    pre: [{ id: 7, loja_id: 'l-ipa', vendedora_id: 'u-outra', cliente_id: null, pendencia: 'conferir preço da A10', total: 300, pecas: 1, situacao: 'aberta',
      criado_por: 'u-outra', criado_nome: 'Bia Outra', criado_em: new Date().toISOString(), atualizado_em: null,
      dados: { dia: '${hoje}', data: '${hoje}', loja: 'l-ipa', vend: 'u-outra', itens: [{ vid: 'v40', ref: 'A10', var: 'Rosa P', q: '1', vu: '300,00', tab: 300, manual: false }],
        desconto: '', obs: '', pags: [{ forma: 'pix', valor: '300,00', parcelas: '1', auto: true }], cred: { usar: false, valor: '' } } }] };
  S.D.papel = '__PAPEL__';
  const eu = 'u-' + S.D.papel;
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const vePre = x => S.D.papel === 'dono' || S.D.papel === 'estoque' || x.criado_por === eu;
  const tabela = t => ({ lin_clientes: S.cli, lin_vendas: S.vendas, lin_venda_itens: S.itens, lin_prevendas: S.pre.filter(vePre) }[t] || []);
  const consulta = tab => { const f = []; let head = false, um = false;
    const q = { select: (c, o) => { head = !!(o && o.head); return q; }, order: () => q, limit: () => q, not: () => q,
      eq: (c, v) => { f.push(x => x[c] === v); return q; }, in: (c, v) => { f.push(x => v.includes(x[c])); return q; }, is: (c, v) => { f.push(x => (x[c] ?? null) === v); return q; },
      gte: (c, v) => { f.push(x => x[c] >= v); return q; }, lte: (c, v) => { f.push(x => x[c] <= v); return q; },
      or: () => q, maybeSingle: () => { if (tab === 'perfis') return ok({ admin: false }); um = true; return q; },
      range: (a, b) => ok(tabela(tab).filter(x => f.every(g => g(x))).slice(a, b + 1)),
      then: (r, j) => { const l = tabela(tab).filter(x => f.every(g => g(x)));
        return Promise.resolve(head ? { data: null, count: l.length, error: null } : { data: um ? (l[0] || null) : JSON.parse(JSON.stringify(l)), error: null }).then(r, j); } };
    return q; };
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}),
    lin_benef_no_estoque: () => ok([]), lin_cond_no_estoque: () => ok([]), lin_vendas_sem_cliente: () => ok([]), lin_vendas_devolucoes: () => ok([]), lin_vendas_com_nf: () => ok([]),
    lin_cliente_credito: () => ok({ saldo: 0, extrato: [] }),
    lin_vendedoras: () => ok([{ user_id: 'u-vendedora', nome: 'Beatriz' }, { user_id: 'u-outra', nome: 'Bia Outra' }, { user_id: 'u-dono', nome: 'Dona' }]),
    lin_venda_registrar: ({ p }) => { const id = 100 + S.vendas.length; S.vendas.push({ id, data: p.data, loja_id: p.loja_id, vendedora_id: p.vendedora_id || eu, pagamentos: p.pagamentos, valor_total: 0, credito_usado: 0 }); return ok(id); },
    lin_prevenda_salvar: ({ p }) => {
      if (!p.pendencia || p.pendencia.length < 3) return erro('Escreva o que precisa ser conferido');
      if (p.id) { const x = S.pre.find(y => y.id === p.id); Object.assign(x, { loja_id: p.loja_id, cliente_id: p.cliente_id, pendencia: p.pendencia, total: p.total, dados: p.dados, atualizado_em: new Date().toISOString() }); return ok(x.id); }
      const id = 20 + S.pre.length; S.pre.push({ id, loja_id: p.loja_id, vendedora_id: p.vendedora_id, cliente_id: p.cliente_id, pendencia: p.pendencia, total: p.total,
        pecas: p.dados.itens.reduce((s, i) => s + Number(i.q), 0), situacao: 'aberta', criado_por: eu, criado_nome: 'Beatriz', criado_em: new Date().toISOString(), atualizado_em: null, dados: p.dados });
      return ok(id); },
    lin_prevenda_vender: ({ p_id, p }) => { const x = S.pre.find(y => y.id === p_id); const r = fns.lin_venda_registrar({ p }); return r.then(v => { x.situacao = 'vendida'; x.venda_id = v.data; return v; }); },
    lin_prevenda_descartar: ({ p_id, p_motivo }) => { if (!p_motivo || p_motivo.length < 3) return erro('Escreva o motivo'); const x = S.pre.find(y => y.id === p_id); x.situacao = 'descartada'; x.motivo = p_motivo; return ok(null); },
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: eu } } } }) },
    from: tab => consulta(tab),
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
  await pg.evaluate(() => { const d = document.getElementById('dlg2'); if (d.open) d.close(); });
  await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
  await pg.click('#abaVendas'); await pg.waitForSelector('#vnova'); await pg.waitForTimeout(200);
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const ultimaRpc = (pg, fn) => pg.evaluate(fn => { const l = window.__S.rpc.filter(x => x[0] === fn); return l.length ? l[l.length - 1][1] : null; }, fn);
async function vendas(pg, abrir = true) {
  await pg.evaluate(() => { ['dlg', 'dlg2'].forEach(i => { const d = document.getElementById(i); if (d.open) d.close(); }); });
  await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
  await pg.click('#abaVendas'); await pg.waitForSelector('#vnova'); await pg.waitForTimeout(250);
  if (abrir) for (const s of await pg.locator('details.qfecha:not([open]) > summary').all()) { await s.click(); await pg.waitForTimeout(50); }
}
const add = async (pg, busca, k = 0) => { await pg.fill('#nvpq', busca); await pg.waitForTimeout(200); await pg.locator('#nvres [data-add]').nth(k).click(); await pg.waitForTimeout(150); };

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    const { pg, erros } = await pagina(ctx, 'vendedora');
    await vendas(pg);
    ok(await pg.locator('#vprevendas').count() === 0, 'vendedora não vê a pré-venda de outra pessoa');
    await pg.click('#vnova'); await pg.waitForSelector('#dlg[open] #nvpre');
    ok((await pg.locator('#nvpre').innerText()) === 'Salvar como pré-venda', 'nova venda tem "Salvar como pré-venda"');
    await pg.click('#nvpre'); await pg.waitForTimeout(150);
    ok((await pg.locator('#nverr').innerText()).includes('ao menos uma peça'), 'sem peça não salva a pré-venda');
    await add(pg, 'a25'); await add(pg, 'a25');
    await add(pg, 'ordem blusa', 3);
    await pg.fill('[data-i="0"][data-k="vu"]', '1.700,00'); await pg.dispatchEvent('[data-i="0"][data-k="vu"]', 'input');
    await pg.fill('#nvobs', 'cliente volta às 16h'); await pg.dispatchEvent('#nvobs', 'input');
    await pg.click('#nvpre'); await pg.waitForSelector('#dlg2[open] #pvok');
    await pg.click('#pvok'); await pg.waitForTimeout(150);
    ok((await pg.locator('#pverr').innerText()).includes('conferido'), 'pendência é obrigatória');
    await pg.fill('#pvpend', 'A3 Azul G está na Gávea, falta transferir'); await print(pg, 'prevenda_salvar');
    await pg.click('#pvok'); await pg.waitForTimeout(500);
    const s1 = await ultimaRpc(pg, 'lin_prevenda_salvar');
    ok(s1 && !s1.p.id && s1.p.dados.itens.length === 2 && s1.p.dados.itens[0].q === '2' && s1.p.dados.itens[0].manual && s1.p.dados.itens[0].vu === '1.700,00'
      && s1.p.dados.obs === 'cliente volta às 16h' && s1.p.total === 3600, 'pré-venda guarda peças, quantidades, valor digitado, observação e total');
    ok(await pg.evaluate(() => !window.__S.rpc.some(x => x[0] === 'lin_venda_registrar')), 'salvar a pré-venda não registra venda');
    ok(!(await pg.locator('#dlg').evaluate(x => x.open)), 'a janela da venda fecha');
    if (!(await pg.locator('#vprevendas').evaluate(d => d.open))) await pg.click('#vprevendas > summary');
    const card = await pg.locator('#vprevendas').innerText();
    ok(card.includes('Nº 21') && card.includes('falta transferir') && card.includes('3 peças'), 'quadro "Pré-vendas em aberto" com a pendência');
    await print(pg, 'prevenda_quadro');

    // enquanto isso: a Dona mudou o preço da A25 e a A3 Azul G acabou na loja
    await pg.evaluate(async () => { const D = window.__S.D; D.produtos[0].preco_venda = 1899; D.estoque = D.estoque.map(e => e[0] === 'v30' ? ['v30', 'l-ipa', 0] : e);
      D.produtos[2].preco_venda = 350; await carregar(); });
    await pg.click('[data-pvcont="21"]'); await pg.waitForSelector('#dlg[open] #nvpvinfo');
    const info = (await pg.locator('#nvpvinfo').innerText()).replace(/\s+/g, ' ');
    ok(info.includes('Pré-venda') || (await pg.locator('#dlgf h3').innerText()).includes('Pré-venda nº 21'), 'continua como "Pré-venda nº 21"');
    ok(info.includes('falta transferir') && info.includes('preço mudou de R$ 1.799,00 para R$ 1.899,00') && info.includes('valor digitado na pré-venda foi mantido'),
      'avisa o preço que mudou (e que o valor digitado foi mantido)');
    ok(info.includes('a loja tem 0 e a pré-venda tem 1'), 'avisa a peça que falta na loja');
    const itens = (await pg.locator('#nvitens').innerText()).replace(/\s+/g, ' ');
    ok(itens.includes('preço mudou: era R$ 1.799,00') && itens.includes('falta na loja'), 'etiquetas na peça ' + itens.replace(/\s+/g, ' '));
    ok(await pg.inputValue('[data-i="0"][data-k="q"]') === '2' && await pg.inputValue('[data-i="0"][data-k="vu"]') === '1.700,00' && await pg.inputValue('#nvobs') === 'cliente volta às 16h',
      'quantidade, valor digitado e observação voltam');
    await print(pg, 'prevenda_continuar');
    // atualizar a pré-venda (sem a A3)
    await pg.click('[data-rm="1"]'); await pg.waitForTimeout(100);
    await pg.click('#nvpre'); await pg.waitForSelector('#dlg2[open] #pvok');
    ok(await pg.inputValue('#pvpend') === 'A3 Azul G está na Gávea, falta transferir', 'ao salvar de novo, a pendência vem preenchida');
    await pg.fill('#pvpend', 'esperando a cliente decidir'); await pg.click('#pvok'); await pg.waitForTimeout(500);
    const s2 = await ultimaRpc(pg, 'lin_prevenda_salvar');
    ok(s2.p.id === 21 && s2.p.dados.itens.length === 1, 'salvar de novo atualiza a mesma pré-venda');
    // continuar e registrar
    await pg.click('[data-pvcont="21"]'); await pg.waitForSelector('#dlg[open] #nvok');
    ok((await pg.locator('#nvpvinfo').innerText()).includes('esperando a cliente'), 'pendência nova na pré-venda');
    await pg.selectOption('[data-pg="0"][data-k="forma"]', 'pix'); await pg.waitForTimeout(100);
    await pg.click('#nvok'); await pg.waitForTimeout(600);
    const v = await ultimaRpc(pg, 'lin_prevenda_vender');
    ok(v && v.p_id === 21 && v.p.itens.length === 1 && v.p.itens[0].quantidade === 2 && Number(v.p.itens[0].valor_unitario) === 1700 && v.p.observacao === 'cliente volta às 16h',
      'Registrar venda vende pela pré-venda (lin_prevenda_vender) ' + JSON.stringify(v) + (await pg.locator('#nverr').innerText().catch(() => '')));
    await vendas(pg);
    ok(await pg.locator('#vprevendas').count() === 0, 'pré-venda vendida sai do quadro');
    // descartar
    await pg.click('#vnova'); await pg.waitForSelector('#dlg[open] #nvpre'); await add(pg, 'a25');
    await pg.click('#nvpre'); await pg.waitForSelector('#dlg2[open] #pvok'); await pg.fill('#pvpend', 'cliente foi buscar o cartão'); await pg.click('#pvok'); await pg.waitForTimeout(500);
    await pg.click('[data-pvdesc="22"]'); await pg.waitForSelector('#dlg2[open] #pvdok');
    await pg.click('#pvdok'); await pg.waitForTimeout(150);
    ok((await pg.locator('#pvderr').innerText()).includes('motivo'), 'descartar exige o motivo');
    await pg.fill('#pvdmot', 'a cliente desistiu'); await pg.click('#pvdok'); await pg.waitForTimeout(500);
    ok(await pg.locator('#vprevendas').count() === 0 && (await ultimaRpc(pg, 'lin_prevenda_descartar')).p_motivo === 'a cliente desistiu', 'pré-venda descartada sai do quadro');
    ok(erros.length === 0, 'sem erro de JavaScript (vendedora) ' + erros.join(' | '));

    // Dono: vê e continua a pré-venda de outra pessoa
    const d = await pagina(ctx, 'dono');
    await vendas(d.pg);
    ok((await d.pg.locator('#vprevendas').innerText()).includes('Bia Outra') && await d.pg.locator('[data-pvcont="7"]').count() === 1, 'Dono vê e pode continuar a pré-venda de outra pessoa');
    await d.pg.click('[data-pvcont="7"]'); await d.pg.waitForSelector('#dlg[open] #nvpvinfo');
    ok((await d.pg.locator('#nvpvinfo').innerText()).includes('Preços e estoque iguais'), 'sem mudança: "Preços e estoque iguais aos da pré-venda"');
    ok(await d.pg.inputValue('#nvvend') === 'u-outra', 'a vendedora da pré-venda continua escolhida');
    ok(d.erros.length === 0, 'sem erro de JavaScript (Dono) ' + d.erros.join(' | '));

    // Estoque: vê o que está pendente, sem os botões
    const e = await pagina(ctx, 'estoque');
    await vendas(e.pg);
    ok(await e.pg.locator('#vprevendas').count() === 1 && await e.pg.locator('[data-pvcont]').count() === 0, 'Estoque vê a pendência, sem continuar a de outra pessoa');
    // 3.21: o Estoque digita vendas das vendedoras e escolhe quem vendeu
    await e.pg.click('#vnova'); await e.pg.waitForSelector('#dlg[open] #nvvend');
    ok(await e.pg.evaluate(() => document.getElementById('nvvend').tagName === 'SELECT' && [...document.querySelectorAll('#nvvend option')].some(o => o.value === 'u-outra')), 'Estoque escolhe a vendedora na nova venda (3.21)');
    await e.pg.selectOption('#nvvend', 'u-outra');
    ok(await e.pg.inputValue('#nvvend') === 'u-outra', 'Estoque: vendedora escolhida fica marcada');
    await e.pg.evaluate(() => document.getElementById('dlg').close());
    ok(e.erros.length === 0, 'sem erro de JavaScript (Estoque) ' + e.erros.join(' | '));

    const cel = await b.newContext({ viewport: { width: 390, height: 844 } });
    const m = await pagina(cel, 'dono');
    await vendas(m.pg);
    ok(await m.pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'celular: quadro sem rolagem lateral');
    await m.pg.click('[data-pvcont="7"]'); await m.pg.waitForSelector('#dlg[open] #nvpvinfo');
    ok(await m.pg.evaluate(() => document.getElementById('dlg').scrollWidth <= document.getElementById('dlg').clientWidth + 1), 'celular: pré-venda sem rolagem lateral');
    await print(m.pg, 'prevenda_celular');
    ok(m.erros.length === 0, 'sem erro de JavaScript (celular) ' + m.erros.join(' | '));
  } catch (e) { falhas++; console.log('FALHOU  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
