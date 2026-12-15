// Teste de tela do IMPORTAR NF-e DE COMPRA (Sistema Linum 3.9), com o Playwright do Node e um Supabase IMITADO no navegador.
// Dados FICTÍCIOS. Confere: botão na aba Produtos; lista das notas do Buscador (importada, tecido na Produção, só resumo,
// Importar); download do XML e prévia; peça existente reconhecida pelo código do fornecedor; peça nova com referência,
// nome, categoria, classificação pelo NCM, cor e tamanho; "não entra no estoque"; quantidade fracionada exige o número;
// o que vai para a rpc de importação; o Estoque não vê valores e a Dona vê o custo por peça; envio de XML por arquivo.
// Uso: node testes/linum/tela_nfecompra_test.js [pasta para as imagens]
const path = require('path'), fs = require('fs'), http = require('http'), os = require('os');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8854;
const DADOS = { papel: 'estoque', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [{ id: 'p1', referencia: 'CO100', descricao: 'Colar Lua', categoria: 'Colar', preco_venda: 300, variantes: [{ id: 'v1', cor: 'Dourado', tamanho: 'Único', edicao: '', preco_venda: null }] }],
  estoque: [['v1', 'l-ipa', 1]] };
const CAT = {
  produtos: [{ id: 'p1', referencia: 'CO100', descricao: 'Colar Lua', categoria: 'Colar', preco_venda: 300, preco_custo: 90, ativo: true },
             { id: 'p2', referencia: 'A07', descricao: 'Bata Quadrada', categoria: 'Bata', preco_venda: 699, preco_custo: 200, ativo: true }],
  variantes: [{ id: 'v1', produto_id: 'p1', cor: 'Dourado', tamanho: 'Único', edicao: '', ativo: true },
              { id: 'v2', produto_id: 'p2', cor: 'Branco', tamanho: 'P', edicao: '', ativo: true }, { id: 'v3', produto_id: 'p2', cor: 'Branco', tamanho: 'M', edicao: '', ativo: true }] };
const CLS = [{ id: 'c1', grupo: 'Acessórios', tipo_peca: 'Bijuteria', material: 'Metal', ncm: '71171900', ativo: true, ordem: 1 },
             { id: 'c2', grupo: 'Roupas', tipo_peca: 'Bata', material: 'Linho', ncm: '62064000', ativo: true, ordem: 2 }];
const CHAVE = '33261299888777000166550010000123451000012345';
const NOTAS = { buscador: [
    { chave: CHAVE, numero: '12345', emitente: 'BIJU TESTE LTDA 12345678000', data: '2026-12-10', valor: 426, situacao: 'Autorizada', xml_path: '46469501000112/nfe/x.xml', completo: true, rolos: false },
    { chave: '1'.repeat(44), numero: '777', emitente: 'TECIDOS SA', data: '2026-12-01', valor: 1000, situacao: 'Autorizada', xml_path: 'a', completo: true, rolos: true },
    { chave: '2'.repeat(44), numero: '888', emitente: 'COLARES ME', data: '2026-12-02', valor: 1400, situacao: 'Autorizada', xml_path: 'b', completo: true, rolos: false },
    { chave: '3'.repeat(44), numero: '999', emitente: 'RESUMO LTDA', data: '2026-12-03', valor: 50, situacao: 'Autorizada', xml_path: null, completo: false, rolos: false }],
  importadas: [{ id: 1, chave: '2'.repeat(44), numero: '888', emitente: 'COLARES ME', criado_em: '2026-12-09T00:48:00Z', criado_nome: 'Marco Viana', origem: 'manual', pecas: 15, itens: [] }] };
const PREVIA = { chave: CHAVE, numero: '12345', data: '2026-12-10', emitente: 'BIJU TESTE LTDA 12345678000', emit_doc: '99888777000166', destino: '46469501000112',
  para_linum: true, ja_importada: null, rolos: false, valor: 426, itens: [
    { item: 1, cprod: 'CO100', xprod: 'COLAR LUA DOURADO', ncm: '71171900', ucom: 'UN', qcom: 3, valor: 312, custo: 104, produto_id: 'p1', classificacoes: ['c1'] },
    { item: 2, cprod: 'BR200', xprod: 'BRINCO SOL', ncm: '71171900', ucom: 'UN', qcom: 2, valor: 104, custo: 52, produto_id: null, classificacoes: ['c1'] },
    { item: 3, cprod: 'EMB', xprod: 'EMBALAGEM', ncm: '48191000', ucom: 'KG', qcom: 0.5, valor: 10, custo: 20, produto_id: null, classificacoes: [] }] };
const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, cat: ${JSON.stringify(CAT)}, cls: ${JSON.stringify(CLS)}, notas: ${JSON.stringify(NOTAS)}, previa: ${JSON.stringify(PREVIA)}, rpc: [], baixou: [] };
  S.D.papel = '__PAPEL__';
  const dono = S.D.papel === 'dono';
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const linhas = tab => tab === 'lin_produtos' ? S.cat.produtos : tab === 'lin_variantes' ? S.cat.variantes : tab === 'lin_classificacoes' ? S.cls : [];
  const consulta = tab => { const q = { select: () => q, order: () => q, limit: () => q, eq: () => q, in: () => q, gte: () => q, lte: () => q, or: () => q,
      maybeSingle: () => tab === 'perfis' ? ok({ admin: false }) : q, range: () => ok(linhas(tab)), then: (r, j) => Promise.resolve({ data: linhas(tab), error: null }).then(r, j) }; return q; };
  const semValor = o => { const c = JSON.parse(JSON.stringify(o)); if (!dono) { c.valor = null; (c.itens || []).forEach(i => { delete i.valor; i.custo = null; }); (c.buscador || []).forEach(n => n.valor = null); } return c; };
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}), lin_benef_no_estoque: () => ok([]),
    lin_catalogo: () => ok(JSON.parse(JSON.stringify(S.cat))), lin_cond_no_estoque: () => ok([]), lin_desativadas_estoque: () => ok([]),
    lin_nfe_compras_ler: () => ok(semValor(S.notas)),
    lin_nfe_compra_previa: a => /<infNFe/.test(a.p_xml) ? ok(semValor(S.previa)) : erro('Este XML não é de uma NF-e (não tem infNFe)'),
    lin_nfe_compra_importar: a => { const q = a.p.itens.filter(i => i.acao !== 'pular').reduce((s, i) => s + Number(i.quantidade), 0);
      return ok({ id: 2, numero: '12345', pecas: q, itens: a.p.itens.map(i => ({ ...i, nova: i.acao === 'nova' })) }); },
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u-' + S.D.papel } } } }) },
    from: tab => consulta(tab),
    storage: { from: b => ({ download: async p => { S.baixou.push([b, p]); return { data: new Blob(['<nfeProc><infNFe Id="NFe${CHAVE}"></infNFe></nfeProc>']), error: null }; } }) },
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
  pg.on('pageerror', e => erros.push(String(e)));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO.replace('__PAPEL__', papel), contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=produtos`);
  await pg.waitForSelector('#app:not(.oculto)'); await pg.waitForSelector('#pnfc');
  return { pg, erros };
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const ultimaRpc = (pg, fn) => pg.evaluate(fn => { const l = window.__S.rpc.filter(x => x[0] === fn); return l.length ? l[l.length - 1][1] : null; }, fn);
const item = k => `[data-nfci="${k}"]`;

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    // ---------------------------------------------------------------- Estoque
    let { pg, erros } = await pagina(ctx, 'estoque');
    ok(await pg.isVisible('#pnfc'), 'botão "Importar NF-e de compra" na aba Produtos');
    await pg.click('#pnfc'); await pg.waitForSelector('#dlg[open] [data-nfck]');
    let t = await pg.innerText('#dlg');
    await print(pg, 'nfecompra_notas');
    ok(/12345/.test(t) && /BIJU TESTE/.test(t), 'nota do Buscador na lista');
    ok(/tecido: já importada na Produção/.test(t), 'nota de tecido marcada (vai pela Produção)');
    ok(/importada em 09\/12\/2026 por Marco Viana/.test(t), 'nota já importada (a lançada à mão) marcada');
    ok(/só o resumo/.test(t), 'nota só com resumo não importa');
    ok(await pg.locator('[data-nfck]').count() === 1, 'só a nota pendente tem o botão Importar');
    ok(!/R\$\s*[1-9]/.test(t), 'Estoque não vê valores na lista');
    await pg.click('[data-nfck]'); await pg.waitForSelector(item(0));
    ok(await pg.evaluate(() => JSON.stringify(window.__S.baixou)) === '[["nf-xml","46469501000112/nfe/x.xml"]]', 'baixa o XML do Buscador');
    t = await pg.innerText('#dlg');
    ok(/Importar NF-e nº 12345/.test(t) && new RegExp(CHAVE).test(t), 'cabeçalho com número e chave');
    ok(await pg.inputValue('#nfcforn') === 'Biju Teste Ltda', 'fornecedor sugerido sem o CPF/CNPJ do nome');
    ok(!/custo|R\$/i.test(t), 'Estoque não vê custo dos itens');
    ok(await pg.inputValue(`${item(0)} [data-nfcf="acao"]`) === 'existe' && /Peça: CO100 Colar Lua/.test(await pg.innerText(item(0))), 'item com o código de uma peça existente já vem ligado a ela');
    ok(await pg.inputValue(`${item(0)} [data-nfcf="variante"]`) === 'v1', 'a única cor/tamanho da peça vem escolhida');
    ok(await pg.inputValue(`${item(1)} [data-nfcf="acao"]`) === 'nova' && await pg.inputValue(`${item(1)} [data-nfcf="referencia"]`) === 'BR200'
       && await pg.inputValue(`${item(1)} [data-nfcf="descricao"]`) === 'Brinco Sol', 'peça nova com referência do fornecedor e nome da nota');
    ok(await pg.inputValue(`${item(1)} [data-nfcf="classificacao"]`) === 'c1', 'classificação tributária pelo NCM da nota');
    ok(await pg.inputValue(`${item(1)} [data-nfcf="quantidade"]`) === '2' && await pg.inputValue(`${item(2)} [data-nfcf="quantidade"]`) === '', 'quantidade da nota; fracionada fica em branco');
    await pg.click('#nfcok'); await pg.waitForTimeout(150);
    ok(/Item 3 \(EMBALAGEM\): informe quantas peças/.test(await pg.innerText('#nfcerr2')), 'quantidade fracionada pede o número de peças');
    await pg.selectOption(`${item(2)} [data-nfcf="acao"]`, 'pular'); await pg.waitForTimeout(100);
    ok(await pg.locator(`${item(2)} [data-nfcf="quantidade"]`).count() === 0, '"Não entra no estoque" esconde os campos');
    await pg.fill(`${item(1)} [data-nfcf="categoria"]`, 'Brinco'); await pg.fill(`${item(1)} [data-nfcf="cor"]`, 'Prata');
    // trocar a peça do item 1: procurar outra
    await pg.click(`${item(0)} [data-nfctroca]`); await pg.fill(`${item(0)} [data-nfcf="busca"]`, 'bata'); await pg.waitForTimeout(100);
    ok(await pg.locator(`${item(0)} [data-nfcp]`).count() === 1, 'procura de peça existente por nome (sem acento/maiúscula)');
    ok(await pg.evaluate(() => document.activeElement && document.activeElement.dataset.nfcf) === 'busca', 'foco continua na procura');
    await pg.click(`${item(0)} [data-nfcp="p2"]`); await pg.waitForTimeout(100);
    ok(await pg.inputValue(`${item(0)} [data-nfcf="variante"]`) === '' && await pg.locator(`${item(0)} [data-nfcf="cor"]`).count() === 1, 'peça com várias cores: escolher ou criar cor/tamanho');
    await pg.selectOption(`${item(0)} [data-nfcf="variante"]`, 'v3'); await pg.waitForTimeout(100);
    await pg.selectOption('#nfcloja', 'l-gav');
    await print(pg, 'nfecompra_itens');
    await pg.click('#nfcok'); await pg.waitForTimeout(400);
    const a = await ultimaRpc(pg, 'lin_nfe_compra_importar');
    ok(a && a.p.loja_id === 'l-gav' && a.p.origem === 'buscador' && /<infNFe/.test(a.p.xml) && a.p.fornecedor === 'Biju Teste Ltda', 'importa com a loja, a origem, o XML e o fornecedor');
    ok(a && JSON.stringify(a.p.itens[0]) === JSON.stringify({ item: 1, acao: 'variante', quantidade: '3', variante_id: 'v3', atualizar_custo: false }), 'item 1: peça existente, cor/tamanho escolhido');
    ok(a && a.p.itens[1].acao === 'nova' && a.p.itens[1].referencia === 'BR200' && a.p.itens[1].categoria === 'Brinco' && a.p.itens[1].cor === 'Prata'
       && a.p.itens[1].tamanho === 'Único' && a.p.itens[1].classificacao_id === 'c1' && a.p.itens[1].quantidade === '2', 'item 2: peça nova completa');
    ok(a && a.p.itens[2].acao === 'pular', 'item 3: não entra no estoque');
    ok(!(await pg.isVisible('#dlg[open]')) && /NF-e 12345 importada: 5 peça\(s\) no estoque; 1 peça\(s\) nova\(s\) com preço R\$ 0/.test(await pg.innerText('#msg')), 'mensagem final com peças e aviso do preço R$ 0');
    // arquivo XML que não é NF-e
    await pg.click('#pnfc'); await pg.waitForSelector('#nfcarq');
    const tmp = path.join(os.tmpdir(), 'nao-nfe.xml'); fs.writeFileSync(tmp, '<a>oi</a>');
    await pg.setInputFiles('#nfcarq', tmp); await pg.waitForTimeout(300);
    ok(/não é de uma NF-e/.test(await pg.innerText('#nfcerr')), 'XML enviado que não é NF-e: mensagem');
    const tmp2 = path.join(os.tmpdir(), 'nfe-ok.xml'); fs.writeFileSync(tmp2, `<nfeProc><infNFe Id="NFe${CHAVE}"/></nfeProc>`);
    await pg.setInputFiles('#nfcarq', tmp2); await pg.waitForSelector(item(0));
    await pg.selectOption(`${item(2)} [data-nfcf="acao"]`, 'pular'); await pg.click('#nfcok'); await pg.waitForTimeout(300);
    ok((await ultimaRpc(pg, 'lin_nfe_compra_importar')).p.origem === 'arquivo', 'XML enviado: origem "arquivo"');
    ok(!erros.length, 'sem erros de JavaScript (Estoque) ' + erros.join(' | '));
    await pg.close();
    // ---------------------------------------------------------------- Dona
    ({ pg, erros } = await pagina(ctx, 'dono'));
    await pg.click('#pnfc'); await pg.waitForSelector('[data-nfck]');
    ok(/R\$\s*426,00/.test(await pg.innerText('#dlg')), 'Dona vê o valor da nota');
    await pg.click('[data-nfck]'); await pg.waitForSelector(item(0));
    ok(/custo por peça R\$\s*104,00/.test(await pg.innerText(item(0))) && /total R\$\s*426,00/.test(await pg.innerText('#dlg')), 'Dona vê o custo por peça e o total');
    ok(await pg.locator(`${item(0)} [data-nfcf="custo"]`).count() === 1, 'Dona escolhe atualizar o custo da peça existente');
    await pg.fill(`${item(1)} [data-nfcf="quantidade"]`, '4'); await pg.waitForTimeout(100);
    ok(/custo por peça R\$\s*26,00/.test(await pg.innerText(item(1))), 'custo por peça recalculado com a quantidade');
    await pg.check(`${item(0)} [data-nfcf="custo"]`);
    await pg.fill(`${item(2)} [data-nfcf="quantidade"]`, '1');
    await pg.click('#nfcok'); await pg.waitForTimeout(400);
    const d = await ultimaRpc(pg, 'lin_nfe_compra_importar');
    ok(d && d.p.itens[0].atualizar_custo === true && d.p.itens[2].acao === 'nova' && d.p.itens[2].quantidade === '1', 'Dona: atualizar custo e item com quantidade informada');
    ok(!erros.length, 'sem erros de JavaScript (Dona) ' + erros.join(' | '));
  } catch (e) { falhas++; console.log('ERRO  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
