// Teste de tela do PERFIL DA CLIENTE na ficha (Sistema Linum 3.1) com o Playwright do Node e um Supabase IMITADO
// no navegador. Dados FICTÍCIOS. A regra da rpc lin_cliente_perfil (todas as compras sem valor para quem vende;
// valor e formas só para o Dono) tem testes SQL ("perfil 3.1"). Uso: node testes/linum/tela_perfil_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8861;
const hoje = new Date().toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' });
const dia = n => { const x = new Date(hoje + 'T12:00:00Z'); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
const dm = n => { const d = dia(n); return { aniversario_dia: +d.slice(8), aniversario_mes: +d.slice(5, 7) }; };

const DADOS = { papel: 'vendedora', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [{ id: 'p1', referencia: 'A25', descricao: 'Vestido Artesanal', categoria: 'Vestido', preco_venda: 1799,
      variantes: [{ id: 'v1', cor: 'Natural', tamanho: 'M', edicao: '' }, { id: 'v2', cor: 'Preto', tamanho: 'G', edicao: '' }] },
    { id: 'p2', referencia: 'B10', descricao: 'Vestido Mar', categoria: 'Vestido', preco_venda: 900, variantes: [{ id: 'w1', cor: 'Natural', tamanho: 'M', edicao: '' }, { id: 'w2', cor: 'Azul', tamanho: 'P', edicao: '' }] },
    { id: 'p3', referencia: 'C5', descricao: 'Calça Reta', categoria: 'Calça', preco_venda: 700, variantes: [{ id: 'x1', cor: 'Cru', tamanho: 'M', edicao: '' }] },
    { id: 'p4', referencia: 'D1', descricao: 'Bolsa Palha', categoria: 'Bolsa', preco_venda: 300, variantes: [{ id: 'y1', cor: 'Natural', tamanho: 'U', edicao: '' }] }],
  estoque: [['v1', 'l-ipa', 2], ['w1', 'l-gav', 3], ['w2', 'l-ipa', 5], ['x1', 'l-ipa', 1], ['y1', 'l-ipa', 4]] };
const CLI = [Object.assign({ id: 'c1', nome: 'Ana Souza', telefone: '21999990001', proximo_contato: hoje, responsavel_id: 'u-vendedora', responsavel_nome: 'Rachel' }, dm(0)),
  Object.assign({ id: 'c2', nome: 'Bia Lima', telefone: '' }, dm(2))];
const AJ = [], CD = [], VD = [];
const it = (ref, desc, cor, tam, cat, prod, extra) => Object.assign({ referencia: ref, descricao: desc, cor, tamanho: tam, edicao: '', quantidade: 1, categoria: cat, tecido: 'Linho', tipo: null, produto: prod, promocao: false }, extra || {});
const PERFIL = { c1: {
  compras: [
    { id: 30, data: dia(-100), em: dia(-100) + 'T14:00:00Z', loja: 'Ipanema', vendedora: 'Rachel', valor: 1200, formas: ['credito'], itens: [it('A25', 'Vestido Artesanal', 'Off-white', 'M', 'Vestido', 'p1'), it('E2', 'Blusa Lua', 'Natural', 'M', 'Blusa', 'p9')] },
    { id: 41, data: dia(-60), em: dia(-60) + 'T15:00:00Z', loja: 'Ipanema', vendedora: 'Meire', valor: 800, formas: ['pix'], itens: [it('F3', 'Vestido Sol', 'Natural', 'M', 'Vestido', 'p8', { promocao: true })] },
    { id: 52, data: dia(-20), em: dia(-20) + 'T13:00:00Z', loja: 'Gávea', vendedora: 'Meire', valor: 600, formas: ['credito'], itens: [it('G4', 'Saia Rio', 'Natural', 'G', 'Saia', 'p7', { edicao: 'Bordada' })] }],
  devolvidas: [{ data: dia(-50), referencia: 'F3', descricao: 'Vestido Sol', cor: 'Natural', tamanho: 'P', quantidade: 1 }],
  malinhas: [{ id: 9, tipo: 'malinha', em: dia(-30) + 'T12:00:00Z', situacao: 'concluida', levadas: 4, compradas: 1, devolvidas: 3 }],
  ajustes: [{ servico: 'Bainha', peca: 'A25 Vestido Artesanal', em: dia(-99) + 'T12:00:00Z', situacao: 'entregue' }],
  visitas: [{ data: dia(-5), loja: 'Ipanema', pecas: [{ referencia: 'B10', descricao: 'Vestido Mar', cor: 'Azul', tamanho: 'P' }], gostou: 'muito', observacao: 'Volta com a filha' }] } };

const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, rpc: [], cli: ${JSON.stringify(CLI)}, aj: ${JSON.stringify(AJ)}, cd: ${JSON.stringify(CD)}, vd: ${JSON.stringify(VD)},
    bf: [{ id: 21, servico: 'Bordado', beneficiador: 'Ateliê X', previsto: '${dia(-4)}', loja_id: 'l-ipa', situacao: 'no_beneficiamento' }],
    tr: [{ id: 31, origem_id: 'l-gav', destino_id: 'l-ipa', situacao: 'em_transito' }],
    promos: [{ id: 41, nome: 'Black Friday', loja_id: null, inicio: '${dia(-3)}', fim: '${dia(4)}', cancelada_em: null }], pitens: [], perfil: ${JSON.stringify(PERFIL)} };
  S.D.papel = '__PAPEL__';
  const eu = 'u-' + S.D.papel;
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const tabela = t => ({ lin_clientes: S.cli, lin_ajustes: S.aj, lin_condicionais: S.cd, lin_vendas: S.vd.filter(v => S.D.papel === 'dono' || v.vendedora_id === eu),
    lin_beneficiamentos: ['dono', 'estoque'].includes(S.D.papel) ? S.bf : [], lin_transferencias: S.tr, lin_promocoes: S.promos, lin_promo_itens: S.pitens, lin_contatos: [] }[t] || []);
  const consulta = tab => { const f = []; let head = false, um = false;
    const q = { select: (c, o) => { head = !!(o && o.head); return q; }, order: () => q, limit: () => q, not: () => q,
      eq: (c, v) => { f.push(x => x[c] === v); return q; }, in: (c, v) => { f.push(x => v.includes(x[c])); return q; }, is: (c, v) => { f.push(x => (x[c] ?? null) === v); return q; },
      gte: (c, v) => { f.push(x => x[c] >= v); return q; }, lte: (c, v) => { f.push(x => x[c] <= v); return q; }, lt: (c, v) => { f.push(x => x[c] < v); return q; },
      or: () => q, maybeSingle: () => { if (tab === 'perfis') return ok({ admin: false }); um = true; return q; },
      range: (a, b) => ok(tabela(tab).filter(x => f.every(g => g(x))).slice(a, b + 1)),
      then: (r, j) => { const l = tabela(tab).filter(x => f.every(g => g(x)));
        return Promise.resolve(head ? { data: null, count: l.length, error: null } : { data: um ? (l[0] || null) : l, error: null }).then(r, j); } };
    return q; };
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}),
    lin_benef_no_estoque: () => ok([]), lin_cond_no_estoque: () => ok([]), lin_creditos_saldos: () => ok({}),
    lin_vendas_sem_cliente: () => ok([{ id: 5 }]),
    lin_cliente_credito: () => ok({ saldo: 0, extrato: [] }),
    lin_cliente_perfil: ({ p_cliente }) => { const d = JSON.parse(JSON.stringify(S.perfil[p_cliente] || { compras: [], devolvidas: [], malinhas: [], ajustes: [], visitas: [] }));
      d.dono = S.D.papel === 'dono'; if (!d.dono) d.compras.forEach(v => { v.valor = null; v.formas = null; }); return ok(d); }, lin_costureiras: () => ok([]),
    lin_mais_vendidos: ({ p_dias }) => ['dono', 'estoque'].includes(S.D.papel) ? ok({ de: '', pecas: p_dias === 90 ? 40 : 12, cores: [{ cor: 'Natural', pecas: 7 }, { cor: 'Preto', pecas: 5 }],
      tamanhos: [{ tamanho: 'M', pecas: 6 }, { tamanho: 'G', pecas: 4 }], produtos: [{ referencia: 'A25', descricao: 'Vestido Artesanal', pecas: 8 }] }) : erro('Só a Dona e o Estoque veem o que mais vende'),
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
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/`);
  await pg.waitForSelector('#app:not(.oculto)'); await pg.waitForSelector('#inniver', { timeout: 10000 });
  return { pg, erros };
}
const txt = (pg, s) => pg.locator(s).count().then(c => c ? pg.locator(s).innerText() : '');

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 1000 } });
    const abrir = async (pg, cli) => { await pg.locator(`#inniver [data-incli="${cli}"]`).click(); await pg.waitForSelector('#fcperfil .card', { timeout: 10000 }); return pg.locator('#fcperfil').innerText(); };
    const imprimir = async pg => {
      const [pop] = await Promise.all([pg.context().waitForEvent('page'), pg.locator('#pfimp').click()]);
      await pop.waitForLoadState(); return pop.locator('body').innerText().then(async x => { await pop.close(); return x; }); };
    // ---------------- vendedora
    const v = await pagina(ctx, 'vendedora');
    const t = await abrir(v.pg, 'c1');
    ok(t.includes('Perfil da cliente') && t.includes('Veste M'), 'vendedora: perfil com o tamanho que mais veste (M)');
    ok(t.includes('Natural') && /Cores que mais leva: Natural/.test(t), 'cores que mais leva, Natural primeiro');
    ok(/Mais compra: Vestido/.test(t), 'tipo de peça que mais compra');
    ok(t.includes('a cada ~40 dias') && t.includes('próxima compra prevista'), 'ritmo: volta a cada ~40 dias e próxima prevista');
    ok(t.includes('Aniversário hoje'), 'aniversário em destaque');
    ok(t.includes('peça especial') && t.includes('Bordada'), 'já levou peça especial');
    ok(t.includes('Trocou/devolveu 1 peça') && t.includes('tamanho P'), 'trocas com o tamanho devolvido');
    ok(t.includes('Costuma pedir ajuste: bainha'), 'ajuste que costuma pedir');
    ok(t.includes('levou 4 peça(s) e comprou 1'), 'malinhas: levou e comprou');
    ok(!t.includes('Costuma vir') && !t.includes('na domingo'), 'dia da semana só com 2 ou mais vindas no mesmo dia');
    ok(t.includes('O que já comprou') && t.includes('Saia Rio') && t.includes('Meire') && t.includes('Gávea'), 'lista de compras de todas as vendedoras, com loja e quem atendeu');
    ok(!t.includes('Total comprado') && !t.includes('R$') && !t.includes('Como paga'), 'vendedora não vê valores nem formas de pagamento');
    const sg = t.slice(t.indexOf('Pode gostar'), t.indexOf('O que já comprou'));
    ok(sg.includes('B10') && sg.includes('Natural M (Gávea)') && !sg.includes('A25') && !sg.includes('Bolsa Palha') && !sg.includes('Calça') && !sg.includes('Azul P'),
      'sugestões: vestido no tamanho dela com estoque, sem o que já comprou, sem outra categoria e sem tamanho que não é o dela');
    ok(t.includes('Visitas sem compra') && t.includes('Volta com a filha') && t.includes('Vestido Mar'), 'visitas do fluxo com as peças olhadas');
    if (SAIDA) await v.pg.screenshot({ path: path.join(SAIDA, 'perfil_vendedora.png'), fullPage: true });
    const pv = await imprimir(v.pg);
    ok(pv.includes('FICHA DA CLIENTE') && pv.includes('Ana Souza') && pv.includes('Veste M') && pv.includes('Saia Rio') && pv.includes('Bainha') && pv.includes('Volta com a filha'), 'imprimir: ficha com resumo, compras, ajustes e visitas');
    ok(!pv.includes('R$') && !pv.includes('21999990001') && !pv.includes('99999-0001') && pv.includes('sem valores'), 'imprimir (vendedora): sem valores e sem telefone');
    await v.pg.evaluate(() => document.getElementById('dlg').close());
    const t2 = await abrir(v.pg, 'c2');
    ok(t2.includes('Ainda não comprou') && !t2.includes('O que já comprou') && !t2.includes('Pode gostar'), 'cliente sem compras: aviso, sem lista nem sugestões');
    ok(v.erros.length === 0, 'sem erro de JavaScript (vendedora) ' + v.erros.join(' | '));
    // ---------------- Dona
    const d = await pagina(ctx, 'dono');
    const td = await abrir(d.pg, 'c1');
    ok(td.includes('Total comprado') && td.includes('2.600,00') && td.includes('866,67'), 'Dona vê total e ticket médio');
    ok(td.includes('Como paga') && td.includes('Cartão de crédito'), 'Dona vê como a cliente paga');
    const pd = await imprimir(d.pg);
    ok(pd.includes('2.600,00') && /como paga/i.test(pd) && pd.includes('1.200,00'), 'imprimir (Dona): com total, valores e formas');
    ok(d.erros.length === 0, 'sem erro de JavaScript (Dona) ' + d.erros.join(' | '));
    // ---------------- celular
    const cel = await b.newContext({ viewport: { width: 390, height: 800 }, isMobile: true });
    const m = await pagina(cel, 'vendedora'); await abrir(m.pg, 'c1');
    ok(await m.pg.evaluate(() => { const d = document.querySelector('#dlg'); return d.scrollWidth <= d.clientWidth + 2; }), 'celular: ficha sem rolagem lateral');
    ok(m.erros.length === 0, 'sem erro de JavaScript (celular) ' + m.erros.join(' | '));
  } finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
