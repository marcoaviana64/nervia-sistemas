// Teste de tela das peças em cor/tamanho DESATIVADO do Sistema Linum (versão 2.81) com o Playwright do Node e um
// Supabase IMITADO no navegador. Dados FICTÍCIOS. Confere: aviso no Estoque só para Dono/Estoque (vendedora não vê);
// lista; saída exige marcar e motivo; o que vai ao servidor (lin_movimentar saída com a quantidade toda e o motivo);
// some do aviso depois; Reativar chama lin_variante_ativar; desativar cor/tamanho com peça pede confirmação.
// Uso: node testes/linum/tela_desativadas_test.js
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = null;
const PORTA = 8851;
const DADOS = {
  papel: 'estoque', minha_loja: 'l-gav', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [{ id: 'p1', referencia: 'VES-MAR', descricao: 'Vestido Mar', categoria: 'Vestido', preco_venda: 489,
      variantes: [{ id: 'v1', cor: 'Azul', tamanho: 'P', edicao: '' }] }],
  estoque: [['v1', 'l-gav', 5]],
};
const DES = [
  { variante_id: 'd1', produto_id: 'p9', referencia: 'A12', descricao: 'Blusa Chemise', cor: 'Branco', tamanho: 'G', edicao: '', loja_id: 'l-gav', quantidade: 2, variante_ativa: false, produto_ativo: true },
  { variante_id: 'd2', produto_id: 'p9', referencia: 'A12', descricao: 'Blusa Chemise', cor: 'Cru', tamanho: 'P', edicao: 'Gola Padre', loja_id: 'l-gav', quantidade: 1, variante_ativa: false, produto_ativo: true },
  { variante_id: 'd3', produto_id: 'p8', referencia: 'M03', descricao: 'Malha Batik', cor: 'Caqui', tamanho: 'P', edicao: '', loja_id: 'l-gav', quantidade: 1, variante_ativa: true, produto_ativo: false }];
const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, des: ${JSON.stringify(DES)}, rpc: [] };
  S.D.papel = '__PAPEL__';
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const consulta = tab => { const q = { select: () => q, order: () => q, limit: () => q, eq: () => q, in: () => q, gte: () => q, lte: () => q, or: () => q,
      maybeSingle: () => tab === 'perfis' ? ok({ admin: false }) : q, range: () => ok([]), then: (r, j) => Promise.resolve({ data: [], error: null }).then(r, j) }; return q; };
  const controla = () => ['dono', 'estoque'].includes(S.D.papel);
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}), lin_benef_no_estoque: () => ok([]),
    lin_desativadas_estoque: () => controla() ? ok(JSON.parse(JSON.stringify(S.des.filter(x => x.quantidade)))) : erro('Somente o Dono ou o Estoque'),
    lin_movimentar: ({ p_variante, p_loja, p_tipo, p_quantidade }) => { const x = S.des.find(d => d.variante_id === p_variante && d.loja_id === p_loja);
      if (x && p_tipo === 'saida') { x.quantidade -= p_quantidade; return ok(x.quantidade); } return ok(0); },
    lin_variante_ativar: ({ p_variante }) => { S.des = S.des.filter(d => d.variante_id !== p_variante); return ok(null); },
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
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=estoque`);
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



const rpcs = (pg, fn) => pg.evaluate(fn => window.__S.rpc.filter(x => x[0] === fn).map(x => x[1]), fn);
(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    const { pg, erros } = await pagina(ctx, 'estoque');
    await pg.waitForTimeout(300);
    const av = await pg.locator('#dsaviso').innerText().catch(() => '');
    ok(av.includes('4 peça(s)') && av.includes('3 cor(es)'), 'aviso no Estoque com o total de peças desativadas');
    await pg.click('#dsver'); await pg.waitForSelector('#dlg[open]');
    const t = await pg.locator('#dlgf table').innerText();
    ok(t.includes('Blusa Chemise') && t.includes('Gola Padre') && t.includes('Malha Batik') && t.includes('peça desativada'), 'lista com as peças, edição e peça desativada');
    ok(await pg.locator('[data-dsre]').count() === 2, 'Reativar só nas cores/tamanhos de peça ativa');
    pg.on('dialog', d => d.accept());
    await pg.click('#dssai'); await pg.waitForTimeout(150);
    ok((await pg.locator('#dlgf .msg.err').innerText()).includes('Marque'), 'saída exige marcar as peças');
    await pg.check('[data-dsm="0"]'); await pg.check('[data-dsm="2"]');
    await pg.click('#dssai'); await pg.waitForTimeout(150);
    ok((await pg.locator('#dlgf .msg.err').innerText()).includes('motivo'), 'saída exige o motivo');
    await pg.fill('#dsmot', 'não existe na loja, erro da importação'); await pg.click('#dssai'); await pg.waitForTimeout(500);
    const mv = await rpcs(pg, 'lin_movimentar');
    ok(mv.length === 2 && mv.every(m => m.p_tipo === 'saida' && m.p_observacao.includes('erro da importação')) && mv[0].p_quantidade === 2 && mv[0].p_variante === 'd1' && mv[1].p_variante === 'd3',
      'saída com a quantidade toda de cada uma e o motivo');
    ok((await pg.locator('#dlgf .msg.ok').innerText()).includes('3 peça(s)') && (await pg.locator('#dlgf tbody tr').count()) === 1, 'saíram e ficou só a que faltava');
    await pg.click('[data-dsre="0"]'); await pg.waitForTimeout(400);
    ok((await rpcs(pg, 'lin_variante_ativar')).some(a => a.p_variante === 'd2' && a.p_ativo === true), 'Reativar chama lin_variante_ativar');
    ok((await pg.locator('#dlgf .vazio').count()) === 1, 'lista vazia depois');
    await pg.click('#dsx'); await pg.waitForTimeout(300);
    ok(await pg.locator('#dsaviso').count() === 0, 'aviso some quando não há mais peças desativadas');
    ok(!erros.length, 'sem erro de JavaScript ' + erros.join(' | '));
    const v = await pagina(ctx, 'vendedora'); await v.pg.waitForTimeout(300);
    ok(await v.pg.locator('#dsaviso').count() === 0 && !(await rpcs(v.pg, 'lin_desativadas_estoque')).length, 'vendedora não vê o aviso nem pede a lista');
  } finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`); process.exit(falhas ? 1 : 0);
})();
