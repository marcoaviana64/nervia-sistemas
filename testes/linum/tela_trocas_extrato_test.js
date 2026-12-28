// Teste de tela do EXTRATO DAS TROCAS do Sistema Linum (versões 3.28 e 3.29) com o Playwright do Node e um Supabase IMITADO no navegador.
// Dados FICTÍCIOS. Confere: para cada troca, o que voltou e de que venda, o que saiu (na própria troca ou na venda que usou o
// crédito, com as peças), crédito gerado/usado/resta; crédito de duas trocas da mesma cliente gasto do mais antigo; venda cancelada
// devolve o crédito à troca; troca cancelada; ficha da troca com o crédito; impressão; vendedora sem acesso à venda de outra.
// Uso: node testes/linum/tela_trocas_extrato_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8851;
const hoje = new Date().toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' });
const ontem = (() => { const x = new Date(hoje + 'T12:00:00Z'); x.setUTCDate(x.getUTCDate() - 1); return x.toISOString().slice(0, 10); })();


const DADOS = { papel: 'dono', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [{ id: 'p1', referencia: 'A34', descricao: 'Blusa Sol', categoria: 'Blusa', preco_venda: 499, variantes: [{ id: 'v1', cor: 'Coral', tamanho: 'M', edicao: '' }] }],
  estoque: [['v1', 'l-ipa', 3]] };
const V = (id, vend, extra) => Object.assign({ id, data: hoje, loja_id: 'l-gav', vendedora_id: vend, vendedora_nome: vend === 'u-vendedora' ? 'Beatriz' : 'Outra', cliente_id: 'c1',
  valor_bruto: 500, valor_itens: 500, desconto: 0, valor_total: 500, credito_usado: 0, valor_nf: 500, comissao_pct: 0, comissao_valor: 0, pagamentos: [], observacao: '',
  criado_nome: 'X', criado_em: new Date().toISOString(), cancelada_em: null }, extra || {});
const I = (venda_id, ref, desc, cor, tam) => ({ id: venda_id * 10 + ref.length, venda_id, variante_id: 'v1', quantidade: 1, referencia: ref, descricao: desc, cor, tamanho: tam, edicao: '', preco_tabela: 1, desconto_pct: 0, valor_unitario: 1, valor_total: 1 });
const TR = (id, cli, venda, extra) => Object.assign({ id, loja_id: 'l-gav', atendente_id: 'u-vendedora', atendente_nome: 'Beatriz', cliente_id: cli, venda_id: venda, data: hoje,
  valor_devolvido: 0, valor_novas: 0, diferenca: 0, pagamentos: [], devolucao_forma: 'credito_loja', observacao: '', criado_nome: 'Beatriz', criado_em: new Date().toISOString(), cancelada_em: null }, extra || {});
const TI = (troca_id, tipo, ref, desc, cor, tam, val) => ({ id: troca_id * 10 + (tipo === 'nova' ? 1 : 0), troca_id, tipo, variante_id: 'v1', referencia: ref, descricao: desc, cor, tamanho: tam, edicao: '', quantidade: 1, valor_unitario: val, valor_total: val });
const C = (id, cli, tipo, valor, troca_id, venda_id) => ({ id, cliente_id: cli, tipo, valor, troca_id: troca_id || null, venda_id: venda_id || null, observacao: tipo === 'ajuste' ? 'acerto' : null, criado_em: new Date().toISOString() });
const BASE = {
  cli: [{ id: 'c1', nome: 'Ana Teste' }, { id: 'c2', nome: 'Bia Teste' }, { id: 'c3', nome: 'Cora Teste' }, { id: 'c4', nome: 'Dora Teste' }],
  vendas: [V(24, 'u-vendedora', { cliente_id: 'c1' }), V(38, 'u-vendedora', { cliente_id: 'c1', credito_usado: 499 }),
    V(60, 'u-outra', { cliente_id: 'c2', credito_usado: 1000 }), V(61, 'u-vendedora', { cliente_id: 'c2', credito_usado: 500, cancelada_em: new Date().toISOString() }),
    V(70, 'u-vendedora', { cliente_id: 'c3', credito_usado: 400 })],
  itens: [I(24, 'A34', 'Blusa Sol', 'Coral', 'M'), I(38, 'N27', 'Blusa Chemise', 'Coral', 'P'), I(60, 'A45', 'Vestido Regata', 'Cru', 'G'), I(61, 'B02', 'Regata Verão', 'Branca', 'G'), I(70, 'C10', 'Calça Leve', 'Preto', 'M')],
  trocas: [TR(1, 'c1', 24, { valor_devolvido: 499, diferenca: -499 }), TR(2, 'c2', null, { valor_devolvido: 2008, diferenca: -2008 }),
    TR(3, 'c3', null, { valor_devolvido: 300, diferenca: -300 }), TR(4, 'c3', null, { valor_devolvido: 200, diferenca: -200 }),
    TR(5, 'c4', null, { valor_devolvido: 150, diferenca: -150, cancelada_em: new Date().toISOString(), motivo_cancelamento: 'errado' }),
    TR(6, null, null, { valor_devolvido: 100, valor_novas: 100, diferenca: 0, devolucao_forma: null })],
  titens: [TI(1, 'devolvida', 'A34', 'Blusa Sol', 'Coral', 'M', 499), TI(2, 'devolvida', 'A13', 'Bata Básica', 'Marrom', 'M', 2008), TI(3, 'devolvida', 'X1', 'Saia Um', 'Azul', 'P', 300),
    TI(4, 'devolvida', 'X2', 'Saia Dois', 'Azul', 'M', 200), TI(5, 'devolvida', 'X3', 'Saia Três', 'Rosa', 'G', 150), TI(6, 'devolvida', 'X4', 'Blusa Quatro', 'Azul', 'P', 100), TI(6, 'nova', 'X4', 'Blusa Quatro', 'Azul', 'M', 100)],
  cred: [C(1, 'c1', 'devolucao', 499, 1), C(2, 'c1', 'venda', -499, null, 38), C(3, 'c2', 'devolucao', 2008, 2), C(4, 'c2', 'venda', -1000, null, 60),
    C(5, 'c2', 'venda', -500, null, 61), C(6, 'c2', 'venda_cancelada', 500, null, 61), C(7, 'c3', 'devolucao', 300, 3), C(8, 'c3', 'devolucao', 200, 4),
    C(9, 'c3', 'venda', -400, null, 70), C(10, 'c4', 'devolucao', 150, 5), C(11, 'c4', 'devolucao_cancelada', -150, 5)] };

const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, rpc: [], ...${JSON.stringify(BASE)} };
  S.D.papel = '__PAPEL__';
  const eu = 'u-' + S.D.papel;
  const ok = data => Promise.resolve({ data, error: null });
  const pode = v => v && (S.D.papel === 'dono' || v.vendedora_id === eu);
  const tabela = t => ({ lin_clientes: S.cli, lin_vendas: S.vendas.filter(pode), lin_venda_itens: S.itens.filter(i => pode(S.vendas.find(v => v.id === i.venda_id))),
    lin_trocas: S.trocas, lin_troca_itens: S.titens, lin_creditos: S.cred }[t] || []);
  const consulta = tab => { const f = []; let head = false, um = false;
    const q = { select: (c, o) => { head = !!(o && o.head); return q; }, order: () => q, limit: () => q, not: () => q,
      eq: (c, v) => { f.push(x => x[c] === v); return q; }, in: (c, v) => { f.push(x => v.includes(x[c])); return q; }, is: (c, v) => { f.push(x => (x[c] ?? null) === v); return q; },
      gte: (c, v) => { f.push(x => x[c] >= v); return q; }, lte: (c, v) => { f.push(x => x[c] <= v); return q; },
      or: () => q, maybeSingle: () => { if (tab === 'perfis') return ok({ admin: false }); um = true; return q; },
      range: (a, b) => ok(tabela(tab).filter(x => f.every(g => g(x))).slice(a, b + 1)),
      then: (r, j) => { const l = tabela(tab).filter(x => f.every(g => g(x)));
        return Promise.resolve(head ? { data: null, count: l.length, error: null } : { data: um ? (l[0] || null) : l, error: null }).then(r, j); } };
    return q; };
  const fns = { lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))), lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}),
    lin_benef_no_estoque: () => ok([]), lin_cond_no_estoque: () => ok([]), lin_vendas_sem_cliente: () => ok([]), lin_vendas_devolucoes: () => ok([]), lin_creditos_saldos: () => ok({}),
    lin_vendedoras: () => ok([{ user_id: 'u-vendedora', nome: 'Beatriz' }, { user_id: 'u-dono', nome: 'Dona' }]) };
  window.supabase = { createClient: () => ({ auth: { getSession: async () => ({ data: { session: { user: { id: eu } } } }) },
    from: tab => consulta(tab), rpc: async (fn, args) => { S.rpc.push([fn, args]); return fns[fn] ? fns[fn](args || {}) : { data: null, error: null }; } }) };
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
  await pg.click('.barra .grupo[data-g="vendas"]'); await pg.waitForTimeout(150);
  await pg.click('#abaVendas'); await pg.waitForSelector('#trimp'); await pg.waitForTimeout(200);
  return { pg, erros };
}
const linha = async (pg, n) => (await pg.locator(`.trow[data-t="${n}"]`).innerText()).replace(/\u00a0/g, ' ');
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    const { pg, erros } = await pagina(ctx, 'dono');
    await print(pg, 'trocas_extrato');
    let t = await linha(pg, 1);
    ok(t.includes('A34 Blusa Sol · Coral · M') && t.includes('da venda nº 24'), 'T1: o que voltou e de que venda');
    ok(t.includes('venda nº 38') && t.includes('N27 Blusa Chemise · Coral · P') && t.includes('gerou R$ 499,00 · usou R$ 499,00 · sem saldo'), 'T1: saiu na venda 38 com a peça, crédito todo usado');
    t = await linha(pg, 2);
    ok(t.includes('venda nº 60') && t.includes('R$ 1.000,00') && !t.includes('nº 61') && t.includes('resta R$ 1.008,00'), 'T2: venda cancelada devolve o crédito à troca (resta 1.008)');
    ok(t.includes('compra sem venda no sistema'), 'T2: compra antiga');
    const t3 = await linha(pg, 3), t4 = await linha(pg, 4);
    ok(t3.includes('venda nº 70') && t3.includes('crédito R$ 300,00') && t3.includes('sem saldo'), 'duas trocas da mesma cliente: a mais antiga é gasta primeiro (T3 300)');
    ok(t4.includes('venda nº 70') && t4.includes('crédito R$ 100,00') && t4.includes('resta R$ 100,00'), 'e o resto da venda sai da seguinte (T4 usou 100, resta 100)');
    t = await linha(pg, 5);
    ok(t.includes('cancelada') && t.includes('crédito de R$ 150,00 desfeito') && t.includes('troca cancelada'), 'T5 cancelada: crédito desfeito');
    t = await linha(pg, 6);
    ok(t.includes('na própria troca') && t.includes('X4 Blusa Quatro · Azul · M') && t.includes('sem diferença'), 'T6 antiga: peça levada na própria troca, sem crédito');
    await pg.click('.trow[data-t="2"]'); await pg.waitForSelector('#dlg[open] #tfechar');
    const f = (await pg.locator('#dlgf').innerText()).replace(/\u00a0/g, ' ');
    ok(f.includes('Crédito da troca') && f.includes('Venda nº 60') && f.includes('A45 Vestido Regata') && f.includes('resta R$ 1.008,00'), 'ficha da troca mostra o crédito e onde foi usado');
    await print(pg, 'trocas_ficha');
    // 3.29: imprimir a troca (ficha A4 no molde da venda) e comprovante na térmica (2 vias)
    const [fa] = await Promise.all([ctx.waitForEvent('page'), pg.click('#timp')]);
    await fa.waitForLoadState(); const fx = (await fa.locator('body').innerText()).replace(/\u00a0/g, ' ');
    ok(fx.includes('FICHA DA DEVOLUÇÃO') && fx.includes('Nº T2') && fx.includes('A13') && fx.includes('Venda nº 60') && fx.includes('R$ 1.008,00') && fx.includes('Cliente'), 'ficha A4 da troca: peças, venda que usou o crédito, saldo e assinatura');
    if (SAIDA) await fa.pdf({ path: path.join(SAIDA, 'troca_ficha.pdf'), format: 'A4' }).catch(() => {});
    await fa.close();
    await pg.click('#tterm'); await pg.waitForSelector('#dlg2[open] #tmprev');
    const tx = (await pg.locator('#tmprev').innerText()).replace(/\u00a0/g, ' ');
    ok(tx.includes('DEVOLUÇÃO Nº T2') && tx.includes('VIA DA LOJA') && tx.includes('VIA DA CLIENTE') && tx.includes('Usado na venda nº 60') && tx.includes('Saldo desta troca') && tx.includes('Bia Teste'), 'térmica: 2 vias com o que voltou, o crédito usado na venda 60 e o saldo');
    await print(pg, 'troca_termica');
    await pg.click('#tmfechar');
    await pg.click('#tfechar');
    const [w] = await Promise.all([ctx.waitForEvent('page'), pg.evaluate(() => { window.__p = window.print; }).then(() => pg.click('#trimp'))]);
    await w.waitForLoadState(); const imp = await w.locator('body').innerText();
    ok(imp.includes('Extrato das trocas') && imp.includes('venda nº 38') && imp.includes('N27 Blusa Chemise') && imp.includes('T6'), 'impressão do extrato com as trocas e as peças');
    if (SAIDA) await w.pdf({ path: path.join(SAIDA, 'trocas_extrato.pdf'), landscape: true }).catch(() => {});
    ok(erros.length === 0, 'sem erro de JavaScript (Dona) ' + erros.join(' | '));

    const v = await pagina(await b.newContext({ viewport: { width: 1280, height: 900 } }), 'vendedora');
    t = await linha(v.pg, 2);
    ok(t.includes('venda nº 60') && t.includes('peças: só quem fez a venda vê'), 'vendedora: venda de outra aparece pelo número, sem as peças');
    ok(v.erros.length === 0, 'sem erro de JavaScript (vendedora) ' + v.erros.join(' | '));

    const cel = await pagina(await b.newContext({ viewport: { width: 390, height: 844 } }), 'dono');
    ok((await linha(cel.pg, 1)).includes('venda nº 38'), 'celular: extrato aparece');
    await print(cel.pg, 'trocas_celular');
    ok(cel.erros.length === 0, 'sem erro de JavaScript (celular) ' + cel.erros.join(' | '));
  } catch (e) { falhas++; console.log('FALHOU  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
