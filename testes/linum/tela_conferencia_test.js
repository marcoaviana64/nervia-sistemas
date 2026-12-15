// Teste de tela da CONFERÊNCIA DE PRODUTOS E PREÇOS (Sistema Linum 3.8) e do filtro de tamanho na malinha/reserva,
// com o Playwright do Node e um Supabase IMITADO no navegador. Dados FICTÍCIOS. Confere: botão na aba Produtos;
// folha com categoria, referência, nome, quantidade por cor e por tamanho, peça especial com preço e quantidade,
// "sem preço", referência provisória, sem custo, peça inativa fora; filtros (categoria, loja, só problemas, só com estoque);
// malinha: o tamanho escolhido limita a busca e a linha mostra referência, nome, tamanho e cor.
// Uso: node testes/linum/tela_conferencia_test.js [pasta para as imagens]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8853;
const DADOS = {
  papel: 'estoque', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [
    { id: 'p1', referencia: 'A07', descricao: 'Bata Quadrada', categoria: 'Bata', preco_venda: 699, variantes: [
      { id: 'v1', cor: 'Branco', tamanho: 'P', edicao: '', preco_venda: null }, { id: 'v2', cor: 'Branco', tamanho: 'M', edicao: '', preco_venda: null },
      { id: 'v3', cor: 'Preto', tamanho: 'P', edicao: '', preco_venda: null }, { id: 'v4', cor: 'Preto', tamanho: 'G', edicao: '', preco_venda: null },
      { id: 'v5', cor: 'Cru', tamanho: 'P', edicao: 'Bordada a mão', preco_venda: 999 }] },
    { id: 'p2', referencia: 'NOVA-2026-050', descricao: 'Calça Mar', categoria: 'Calça', preco_venda: 0, variantes: [
      { id: 'v6', cor: 'Azul', tamanho: 'M', edicao: '', preco_venda: null }] },
    { id: 'p3', referencia: 'V10', descricao: 'Vestido Brisa', categoria: 'Vestido', preco_venda: 899, variantes: [
      { id: 'v7', cor: 'Verde', tamanho: 'GG', edicao: '', preco_venda: null }] }],
  estoque: [['v1', 'l-ipa', 2], ['v1', 'l-gav', 1], ['v2', 'l-ipa', 4], ['v3', 'l-gav', 3], ['v5', 'l-ipa', 2], ['v6', 'l-ipa', 1]],
};
const CAT = {
  produtos: [
    { id: 'p1', referencia: 'A07', descricao: 'Bata Quadrada', categoria: 'Bata', tecido: '100% Linho', preco_venda: 699, ativo: true },
    { id: 'p2', referencia: 'NOVA-2026-050', descricao: 'Calça Mar', categoria: 'Calça', tecido: '', preco_venda: 0, ativo: true },
    { id: 'p3', referencia: 'V10', descricao: 'Vestido Brisa', categoria: 'Vestido', tecido: '100% Linho', preco_venda: 899, ativo: true },
    { id: 'p4', referencia: 'X99', descricao: 'Peça Antiga', categoria: 'Bata', preco_venda: 100, ativo: false }],
  variantes: [
    { id: 'v1', produto_id: 'p1', cor: 'Branco', tamanho: 'P', edicao: '', ativo: true }, { id: 'v2', produto_id: 'p1', cor: 'Branco', tamanho: 'M', edicao: '', ativo: true },
    { id: 'v3', produto_id: 'p1', cor: 'Preto', tamanho: 'P', edicao: '', ativo: true }, { id: 'v4', produto_id: 'p1', cor: 'Preto', tamanho: 'G', edicao: '', ativo: true },
    { id: 'v5', produto_id: 'p1', cor: 'Cru', tamanho: 'P', edicao: 'Bordada a mão', preco_venda: 999, ativo: true },
    { id: 'v8', produto_id: 'p1', cor: 'Rosa', tamanho: 'GG', edicao: '', ativo: false },
    { id: 'v6', produto_id: 'p2', cor: 'Azul', tamanho: 'M', edicao: '', ativo: true },
    { id: 'v7', produto_id: 'p3', cor: 'Verde', tamanho: 'GG', edicao: '', ativo: true }],
};
const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, cat: ${JSON.stringify(CAT)}, rpc: [] };
  S.D.papel = '__PAPEL__';
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const consulta = tab => { const q = { select: () => q, order: () => q, limit: () => q, eq: () => q, in: () => q, gte: () => q, lte: () => q, or: () => q,
      maybeSingle: () => tab === 'perfis' ? ok({ admin: false }) : q, range: () => ok([]), then: (r, j) => Promise.resolve({ data: [], error: null }).then(r, j) }; return q; };
  const controla = () => ['dono', 'estoque'].includes(S.D.papel);
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}), lin_benef_no_estoque: () => ok([]),
    lin_catalogo: () => controla() ? ok(JSON.parse(JSON.stringify(S.cat))) : erro('Somente o Dono ou o Estoque'),
    lin_cond_no_estoque: () => ok([]), lin_desativadas_estoque: () => ok([]),
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u-' + S.D.papel } } } }) },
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

async function pagina(ctx, papel, valores, preset) {
  const pg = await ctx.newPage(); const erros = [];
  pg.on('pageerror', e => erros.push(String(e)));
  const corpo = FALSO.replace('__PAPEL__', papel).replace('__PRESET__', JSON.stringify(preset || {}));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: corpo, contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=produtos`);
  await pg.waitForSelector('#app:not(.oculto)');
  return { pg, erros };
}
async function aba(pg, sel) {
  const g = await pg.getAttribute(sel, 'data-g'); await pg.click(`.barra .grupo[data-g="${g}"]`); await pg.waitForTimeout(150);
  await pg.click(sel); await pg.waitForTimeout(250);
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const estoque = (pg, v, l) => pg.evaluate(([v, l]) => (window.__S.D.estoque.find(e => e[0] === v && e[1] === l) || [0, 0, 0])[2], [v, l]);
const ultimaRpc = (pg, fn) => pg.evaluate(fn => { const l = window.__S.rpc.filter(x => x[0] === fn); return l.length ? l[l.length - 1][1] : null; }, fn);




async function folha(pg, marcar) {
  await pg.click('#pconf'); await pg.waitForSelector('#dlg[open] #cfimp');
  if (marcar) await marcar();
  const [pop] = await Promise.all([pg.waitForEvent('popup'), pg.click('#cfimp')]);
  await pop.waitForLoadState(); return pop;
}
(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    await ctx.addInitScript(() => { window.print = () => { window.__impresso = true; }; });
    const { pg, erros } = await pagina(ctx, 'estoque');
    await pg.waitForSelector('#pconf');
    ok(await pg.isVisible('#pconf'), 'botão "Imprimir conferência de preços" na aba Produtos');
    let pop = await folha(pg);
    let t = await pop.innerText('body');
    await print(pop, 'conferencia_folha');
    ok(/Conferência de produtos e preços/.test(t), 'título da folha');
    ok(/3 produtos/.test(t) && /1 peça especial com preço próprio/.test(t) && /1 sem preço · 1 com referência provisória/.test(t), 'resumo do cabeçalho: ' + t.split('\n').slice(0, 6).join(' | '));
    ok(t.indexOf('Bata') < t.indexOf('Calça') && t.indexOf('Calça') < t.indexOf('Vestido'), 'agrupado por categoria em ordem');
    ok(/Branco\s*\(07\)/.test(t) && /Preto\s*\(03\)/.test(t), 'quantidade por cor (todos os tamanhos, as duas lojas)');
    ok(/P\s*\(06\)/.test(t) && /M\s*\(04\)/.test(t) && /G\s*\(00\)/.test(t), 'quantidade por tamanho (todas as cores)');
    ok(/12 peças no total/.test(t), 'total da peça com a especial');
    ok(/Peça especial: Bordada a mão\s*\(02\)/.test(t) && /R\$\s*999,00/.test(t), 'peça especial com quantidade e preço');
    ok(/R\$\s*699,00/.test(t) && /R\$\s*899,00/.test(t), 'preços de venda');
    ok(/NOVA-2026-050[\s\S]*ref\. provisória/.test(t) && /sem preço/.test(t), 'referência provisória e "sem preço" marcados');
    ok(!/Peça Antiga|X99/.test(t), 'peça inativa fora');
    ok(!/Rosa/.test(t), 'cor/tamanho desativado fora');
    ok(!/custo/i.test(t), 'sem custo');
    ok(/Conferido por/.test(t) && /Correção/.test(t), 'coluna Correção e assinatura');
    ok(await pop.evaluate(() => window.__impresso === true), 'abriu a impressão');
    await pop.close();

    pop = await folha(pg, async () => { await pg.selectOption('#cfloja', 'l-gav'); });
    t = await pop.innerText('body');
    ok(/Branco\s*\(01\)/.test(t) && /Preto\s*\(03\)/.test(t) && /na loja Gávea/.test(t), 'só a Gávea: quantidades da loja');
    await pop.close();
    pop = await folha(pg, async () => { await pg.selectOption('#cfloja', ''); await pg.check('#cfprob'); });
    t = await pop.innerText('body');
    ok(/Calça Mar/.test(t) && !/Bata Quadrada/.test(t) && !/Vestido Brisa/.test(t), 'só peças com problema');
    await pop.close();
    pop = await folha(pg, async () => { await pg.uncheck('#cfprob'); await pg.check('#cfest'); });
    t = await pop.innerText('body');
    ok(/Bata Quadrada/.test(t) && !/Vestido Brisa/.test(t), 'só peças com estoque');
    await pop.close();
    pop = await folha(pg, async () => { await pg.uncheck('#cfest'); await pg.selectOption('#cfcat', 'Vestido'); });
    t = await pop.innerText('body');
    ok(/Vestido Brisa/.test(t) && !/Bata Quadrada/.test(t) && /categoria Vestido/.test(t), 'filtro de categoria');
    await pop.close();
    ok(!erros.length, 'sem erro de JavaScript: ' + erros.join(' | '));

    // malinha: filtro de tamanho
    const { pg: pm, erros: em } = await pagina(ctx, 'estoque');
    await pm.evaluate(() => novaCondicional('malinha'));
    await pm.waitForSelector('#cdtam');
    const opts = await pm.$$eval('#cdtam option', os => os.map(o => o.value));
    ok(JSON.stringify(opts) === JSON.stringify(['', 'P', 'M']), 'tamanhos com peça em Ipanema: ' + opts.join(','));
    await pm.fill('#cdq', 'bata'); await pm.waitForTimeout(100);
    let res = await pm.$$eval('#cdpres [data-cdadd]', bs => bs.map(b => b.innerText));
    ok(res.length === 3, 'sem filtro: 3 peças');
    ok(/^A07 Bata Quadrada — M · Branco/.test(res[0]) || res.some(r => /^A07 Bata Quadrada — P · Branco/.test(r)), 'linha: referência, nome, tamanho e cor: ' + res[0]);
    await pm.selectOption('#cdtam', 'M'); await pm.waitForTimeout(100);
    res = await pm.$$eval('#cdpres [data-cdadd]', bs => bs.map(b => b.innerText));
    ok(res.length === 1 && /— M · Branco/.test(res[0]), 'com tamanho M: só o M');
    ok(await pm.evaluate(() => document.activeElement && document.activeElement.id === 'cdq'), 'volta o cursor para a busca');
    await pm.click('#cdpres [data-cdadd]'); await pm.waitForTimeout(100);
    ok(await pm.$eval('#cdtam', s => s.value) === 'M', 'o tamanho continua escolhido depois de acrescentar');
    await print(pm, 'malinha_tamanho');
    ok(!em.length, 'malinha sem erro de JavaScript: ' + em.join(' | '));
  } catch (e) { falhas++; console.log('ERRO', e); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`); process.exit(falhas ? 1 : 0);
})();
