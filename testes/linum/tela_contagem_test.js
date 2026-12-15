// Teste de tela da CONTAGEM DE ESTOQUE (Sistema Linum 3.10), com o Playwright do Node e um Supabase IMITADO no navegador.
// Dados FICTÍCIOS. Confere: botão na aba Produtos; abrir contagem da loja; grade cor × tamanho com o número do sistema,
// peça especial em grade, quadrado riscado onde a cor/tamanho não existe; digitar só uma parte e salvar (só o digitado vai
// para o servidor); verde/amarelo; continuar outro dia (o salvo volta); apagar um número; filtros "só o que falta" e
// "só com diferença"; aviso ao sair sem salvar; folha impressa no mesmo formato; concluir; vendedora não vê o botão.
// Uso: node testes/linum/tela_contagem_test.js [pasta para as imagens]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8855;
const DADOS = { papel: 'estoque', minha_loja: 'l-ipa', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [], estoque: [['v1', 'l-ipa', 2], ['v2', 'l-ipa', 4], ['v3', 'l-ipa', 1], ['v5', 'l-ipa', 2], ['v6', 'l-ipa', 1], ['v1', 'l-gav', 9]] };
const CAT = {
  produtos: [{ id: 'p1', referencia: 'A07', descricao: 'Bata Quadrada', categoria: 'Bata', tecido: '100% Linho', preco_venda: 699, ativo: true },
             { id: 'p2', referencia: 'C10', descricao: 'Calça Mar', categoria: 'Calça', preco_venda: 500, ativo: true },
             { id: 'p4', referencia: 'X99', descricao: 'Peça Antiga', categoria: 'Bata', preco_venda: 100, ativo: false }],
  variantes: [
    { id: 'v1', produto_id: 'p1', cor: 'Branco', tamanho: 'P', edicao: '', ativo: true }, { id: 'v2', produto_id: 'p1', cor: 'Branco', tamanho: 'M', edicao: '', ativo: true },
    { id: 'v3', produto_id: 'p1', cor: 'Preto', tamanho: 'P', edicao: '', ativo: true },
    { id: 'v5', produto_id: 'p1', cor: 'Cru', tamanho: 'M', edicao: 'Bordada a mão', ativo: true },
    { id: 'v8', produto_id: 'p1', cor: 'Rosa', tamanho: 'GG', edicao: '', ativo: false },
    { id: 'v6', produto_id: 'p2', cor: 'Azul', tamanho: 'M', edicao: '', ativo: true },
    { id: 'v9', produto_id: 'p4', cor: 'Velha', tamanho: 'U', edicao: '', ativo: true }] };
const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, cat: ${JSON.stringify(CAT)}, rpc: [], cont: [], itens: [], movs: [{ variante_id: 'v2', tipo: 'venda', efeito: -1, criado_em: '__MOV__', observacao: 'Venda nº 61' }] };
  try { const g = JSON.parse(localStorage.getItem('__ct') || 'null'); if (g) { S.cont = g.cont; S.itens = g.itens; } } catch (e) {}
  const guardar = () => localStorage.setItem('__ct', JSON.stringify({ cont: S.cont, itens: S.itens }));
  S.D.papel = '__PAPEL__';
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const linhas = tab => tab === 'lin_produtos' ? S.cat.produtos : tab === 'lin_variantes' ? S.cat.variantes : tab === 'lin_contagens' ? S.cont : tab === 'lin_contagem_itens' ? S.itens : [];
  const consulta = tab => { const fs = []; let lim = 0; const q = { select: () => q, order: () => q, limit: n => { lim = n; return q; }, gte: () => q, lte: () => q, or: () => q,
      eq: (c, v) => { fs.push(r => r[c] === v); return q; }, in: (c, l) => { fs.push(r => l.includes(r[c])); return q; },
      maybeSingle: () => tab === 'perfis' ? ok({ admin: false }) : q,
      range: () => ok(linhas(tab).filter(r => fs.every(f => f(r)))),
      then: (r, j) => Promise.resolve({ data: linhas(tab).filter(x => fs.every(f => f(x))).slice(0, lim || 1e9), error: null }).then(r, j) }; return q; };
  const qtd = (v, l) => (S.D.estoque.find(e => e[0] === v && e[1] === l) || [0, 0, 0])[2];
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))),
    lin_meu_horario: () => ok({ liberado: true }), lin_minhas_permissoes: () => ok({}), lin_benef_no_estoque: () => ok([]),
    lin_catalogo: () => ok(JSON.parse(JSON.stringify(S.cat))), lin_cond_no_estoque: () => ok([]), lin_desativadas_estoque: () => ok([]),
    lin_contagem_abrir: a => { if (S.cont.some(c => c.loja_id === a.p_loja && c.situacao === 'aberta')) return erro('Já existe a contagem aberta');
      const id = S.cont.length + 1; S.cont.unshift({ id, loja_id: a.p_loja, situacao: 'aberta', observacao: a.p_obs || '', criado_nome: 'Estoquista', criado_em: '2026-12-15T10:00:00Z' }); guardar(); return ok(id); },
    lin_contagem_salvar: a => { let g = 0, t = 0; a.p_itens.forEach(i => { const k = S.itens.findIndex(x => x.contagem_id === a.p_id && x.variante_id === i.variante_id);
        const c = S.cont.find(x => x.id === a.p_id);
        if (i.contado === '' || i.contado == null) { if (k >= 0) { S.itens.splice(k, 1); t++; } return; }
        const em = i.contado_em ? new Date(i.contado_em).toISOString() : new Date().toISOString();
        const depois = S.movs.filter(m => m.variante_id === i.variante_id && m.criado_em > em).reduce((s, m) => s + m.efeito, 0);
        const it = { contagem_id: a.p_id, variante_id: i.variante_id, contado: Number(i.contado), sistema: qtd(i.variante_id, c.loja_id) - depois, contado_em: em };
        if (k >= 0) S.itens[k] = it; else S.itens.push(it); g++; });
      guardar(); return ok({ gravados: g, retirados: t, total: S.itens.filter(x => x.contagem_id === a.p_id).length }); },
    lin_contagem_depois: a => ok(S.movs.filter(m => S.itens.some(i => i.contagem_id === a.p_id && i.variante_id === m.variante_id && m.criado_em > i.contado_em))),
    lin_contagem_ajuste_previa: a => { const c = S.cont.find(x => x.id === a.p_id);
      const its = S.itens.filter(i => i.contagem_id === a.p_id && (S.cat.variantes.find(v => v.id === i.variante_id) || {}).produto_id === a.p_produto).map(i => {
        const v = S.cat.variantes.find(x => x.id === i.variante_id), movs = S.movs.filter(m => m.variante_id === i.variante_id && m.criado_em > i.contado_em);
        const depois = movs.reduce((s, m) => s + m.efeito, 0), atual = qtd(i.variante_id, c.loja_id);
        return { variante_id: i.variante_id, cor: v.cor, tamanho: v.tamanho, edicao: v.edicao, contado: i.contado, contado_em: i.contado_em, sistema: i.sistema, atual, depois, movs, alvo: Math.max(i.contado + depois, 0), negativo: i.contado + depois < 0 }; });
      return ok({ contagem: a.p_id, aberta: c.situacao === 'aberta', itens: its }); },
    lin_contagem_ajustar: a => { const c = S.cont.find(x => x.id === a.p_id);
      return fns.lin_contagem_ajuste_previa(a).then(r => { const its = r.data.itens;
        const mud = its.filter(i => a.p_conferido[i.variante_id] !== undefined && a.p_conferido[i.variante_id] !== i.atual);
        if (mud.length) return erro('O estoque desta peça mudou enquanto você conferia. Confira de novo antes de atualizar.');
        let n = 0; its.forEach(i => { if (i.alvo !== i.atual) { n++; const e = S.D.estoque.find(x => x[0] === i.variante_id && x[1] === c.loja_id); if (e) e[2] = i.alvo; else S.D.estoque.push([i.variante_id, c.loja_id, i.alvo]); }
          const it = S.itens.find(x => x.contagem_id === a.p_id && x.variante_id === i.variante_id); it.ajustado_em = new Date().toISOString(); });
        guardar(); return { data: { ajustes: n, itens: its }, error: null }; }); },
    lin_contagem_encerrar: a => { const c = S.cont.find(x => x.id === a.p_id); c.situacao = a.p_acao === 'concluir' ? 'concluida' : 'cancelada'; c.encerrado_em = '2026-12-16T10:00:00Z'; guardar(); return ok(null); },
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
async function pagina(ctx, papel) {
  const pg = await ctx.newPage(); const erros = [];
  pg.on('pageerror', e => erros.push(String(e)));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO.replace('__PAPEL__', papel).replace('__MOV__', MOV), contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=${papel === 'vendedora' ? 'estoque' : 'produtos'}`);
  await pg.waitForSelector('#app:not(.oculto)');
  return { pg, erros };
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true });  };
const ultimaRpc = (pg, fn) => pg.evaluate(fn => { const l = window.__S.rpc.filter(x => x[0] === fn); return l.length ? l[l.length - 1][1] : null; }, fn);
const pa_n = async pop => (await pop.locator('td .s').allInnerTexts()).join(',') === '2,4,1,2,1';
const cel = v => `[data-ctv="${v}"]`;
const TZ = 'America/Sao_Paulo', ONTEM = new Date(Date.now() - 86400000).toLocaleDateString('en-CA', { timeZone: TZ });
const MOV = new Date(`${ONTEM}T14:05:00-03:00`).toISOString();   // venda de 1 Branco M ontem às 14h05

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 } });
    await ctx.addInitScript(() => { window.print = () => { window.__impresso = true; }; });
    let { pg, erros } = await pagina(ctx, 'estoque');
    await pg.waitForSelector('#pcont');
    ok(await pg.isVisible('#pcont'), 'botão "Contagem de estoque" na aba Produtos');
    await pg.click('#pcont'); await pg.waitForSelector('#ctnova');
    ok(/Nenhuma contagem ainda/.test(await pg.innerText('#dlg')), 'lista vazia no começo');
    // 3.13: só imprimir a folha, sem abrir contagem
    await pg.waitForFunction(() => document.querySelectorAll('#cticat option').length > 1);
    await pg.selectOption('#cticat', 'Bata');
    const [pa] = await Promise.all([pg.waitForEvent('popup'), pg.click('#ctiimp')]);
    await pa.waitForLoadState(); const ta = await pa.innerText('body');
    ok(/Folha avulsa \(sem contagem aberta\)/.test(ta) && /Bata Quadrada/.test(ta) && !/Calça/.test(ta) && await pa.locator('.pr').count() === 1, 'imprime a folha da loja e categoria sem abrir contagem');
    ok(!(await pg.evaluate(() => window.__S.rpc.some(x => x[0] === 'lin_contagem_abrir'))) && /Nenhuma contagem ainda/.test(await pg.innerText('#dlg')), 'folha avulsa não registra contagem');
    await pa.close();
    await pg.fill('#ctobs', 'fim de ano'); await pg.click('#ctnova'); await pg.waitForSelector(cel('v1'));
    let t = await pg.innerText('#dlg');
    ok(/Contagem nº 1 — Ipanema/.test(t) && /fim de ano/.test(t), 'contagem aberta na loja escolhida');
    ok(/Digitados\s*0 de 5 cores\/tamanhos/.test(t), 'resumo: 0 de 5 (desativada sem peça e peça inativa fora)');
    ok(t.indexOf('Bata') < t.indexOf('Calça') && !/X99|Peça Antiga/.test(t), 'por categoria, sem peça inativa');
    ok(await pg.locator('.ctpeca').first().locator('.ctnao').count() === 2, 'quadrado riscado onde a cor/tamanho não existe');
    ok(/★ Bordada a mão/i.test(t) && await pg.locator(cel('v5')).count() === 1, 'peça especial também em grade');
    ok(/sist\. 2/.test(await pg.innerText(`td:has(${cel('v1')})`)) && /sist\. 4/.test(await pg.innerText(`td:has(${cel('v2')})`)), 'número do sistema da loja em cada quadrado');
    ok(await pg.locator(cel('v8')).count() === 0, 'cor/tamanho desativado sem peça fica fora');
    // digita uma parte
    await pg.fill(cel('v1'), '2'); await pg.press(cel('v1'), 'Enter');
    ok(await pg.evaluate(() => document.activeElement.dataset.ctv) === 'v2', 'Enter vai para o próximo quadrado');
    await pg.keyboard.type('3');
    await pg.fill(cel('v5'), 'a0');
    ok(await pg.inputValue(cel('v5')) === '0', 'só aceita números');
    ok(await pg.locator(`td.ctok:has(${cel('v1')})`).count() === 1 && await pg.locator(`td.ctdif:has(${cel('v2')})`).count() === 1, 'verde = igual ao sistema; amarelo = diferente');
    ok(/3 digitado\(s\) ainda não salvo\(s\)/.test(await pg.innerText('#ctsujo')), 'aviso dos não salvos');
    await print(pg, 'contagem_tela');
    await pg.click('#ctsalva'); await pg.waitForSelector('#cterr .msg.ok');
    let a = await ultimaRpc(pg, 'lin_contagem_salvar');
    ok(a.p_id === 1 && a.p_itens.length === 3 && JSON.stringify(a.p_itens.map(i => i.variante_id).sort()) === '["v1","v2","v5"]', 'salva só o que foi digitado');
    t = await pg.innerText('#dlg');
    ok(/Digitados\s*3 de 5/.test(t) && /Com diferença \(salvos\)\s*2/.test(t) && /\+0 \/ −3/.test(t), 'resumo depois de salvar (2 com diferença, 3 a menos)');
    // filtros
    await pg.check('#ctfalta'); await pg.waitForTimeout(150);
    ok(await pg.locator('.ctpeca').count() === 2, '"só o que falta contar" mantém peças com algo em branco');
    await pg.uncheck('#ctfalta'); await pg.check('#ctdif'); await pg.waitForTimeout(150);
    ok(await pg.locator('.ctpeca').count() === 1 && /A07/.test(await pg.innerText('#ctlista')), '"só com diferença"');
    await pg.uncheck('#ctdif'); await pg.waitForTimeout(150);
    // folha
    const [pop] = await Promise.all([pg.waitForEvent('popup'), pg.click('#ctimp')]);
    await pop.waitForLoadState(); const tf = await pop.innerText('body');
    await print(pop, 'contagem_folha');
    ok(/Loja Ipanema/.test(tf) && /Contagem nº 1/.test(tf) && /Contado por/.test(tf) && await pa_n(pop) && /★ Bordada a mão/i.test(tf), 'folha compacta (modelo aprovado), com o número do sistema ao lado de cada quadradinho');
    ok(await pop.locator('.ed').count() === 1 && /Bordada a mão/.test(await pop.innerText('.ed')) && await pop.locator('.ed + table.mx tr:nth-child(2) th.c').innerText() === 'Cru', 'peça especial: uma linha com o nome e a grade cor × tamanho embaixo');
    ok(await pop.locator('.wrap').evaluate(e => getComputedStyle(e).columnCount) === '2', 'folha em 2 colunas');
    ok(await pop.locator('td .bx').count() === 5 && await pop.locator('input').count() === 0 && await pop.locator('.ctok,.ctdif').count() === 0 && !/contado: \d/.test(tf), 'folha com quadrados em branco para escrever');
    await pop.waitForTimeout(500);
    ok(/não estão na folha/i.test(tf) && await pop.evaluate(() => window.__impresso === true), 'quadro de peças fora da folha e impressão chamada');
    ok(/Por que anotar o dia e a hora de cada peça/.test(tf) && /registrar a venda na hora/.test(tf), 'texto final explicando a importância do dia e da hora');
    ok(/counter\(page\) " de " counter\(pages\)/.test(await pop.content()), 'numeração "Página X de Y" no rodapé de cada folha');
    await pop.close();
    // hora da contagem por peça
    ok(await pg.locator('[data-cth="p1"]').count() === 1 && await pg.inputValue('#ctdia') === new Date().toLocaleDateString('en-CA', { timeZone: TZ }), 'campo de hora em cada peça e dia da folha = hoje');
    ok(/hora ____:____/.test(tf), 'folha com o espaço da hora em cada peça');
    await pg.fill('#ctdia', ONTEM); await pg.dispatchEvent('#ctdia', 'change');
    await pg.fill('[data-cth="p1"]', '10:00'); await pg.dispatchEvent('[data-cth="p1"]', 'change');
    ok(/3 digitado\(s\) ainda não salvo\(s\)/.test(await pg.innerText('#ctsujo')), 'mudar a hora marca as cores/tamanhos já digitados da peça para regravar');
    await pg.click('#ctsalva'); await pg.waitForSelector('#cterr .msg.ok');
    a = await ultimaRpc(pg, 'lin_contagem_salvar');
    ok(a.p_itens.length === 3 && a.p_itens.every(i => i.contado_em === `${ONTEM}T10:00:00-03:00`), 'salva com o dia e a hora da contagem');
    ok(/sist\. 5/.test(await pg.innerText(`td:has(${cel('v2')})`)) && /agora 4/.test(await pg.innerText(`td:has(${cel('v2')})`)), 'sistema da hora da contagem (antes da venda) e o estoque de agora');
    ok(await pg.locator(`td.ctdif:has(${cel('v2')})`).count() === 1 && /Depois da contagem: Branco · M: venda −1 em .* às 14:05 \(Venda nº 61\)/.test(await pg.innerText('.ctpeca')), 'mostra a venda feita depois da contagem');
    ok(await pg.inputValue('[data-cth="p1"]') === '10:00' && /em \d\d\/\d\d\/\d{4}/.test(await pg.innerText('.cthora')) === false, 'a hora salva volta no campo');
    await print(pg, 'contagem_hora');
    // 3.12: salvar e atualizar o estoque de uma peça
    ok(await pg.locator('[data-ctaj="p1"]').count() === 1, 'botão "Salvar e atualizar o estoque desta peça" na peça digitada');
    await pg.fill(cel('v5'), '1'); await pg.fill(cel('v6'), '1');
    await pg.click('[data-ctaj="p1"]'); await pg.waitForSelector('#dlg2 .ctajt');
    a = await ultimaRpc(pg, 'lin_contagem_salvar');
    ok(a.p_itens.length === 1 && a.p_itens[0].variante_id === 'v5' && /1 digitado\(s\) ainda não salvo/.test(await pg.innerText('#ctsujo')), 'salva só a peça (o digitado de outra peça continua pendente)');
    let tj = await pg.innerText('#dlg2');
    ok(/Houve movimentação depois da contagem/.test(tj) && /venda −1 às 14:05/.test(tj), 'informa o que mudou depois da contagem');
    const linhaV2 = await pg.innerText('#dlg2 tr:has-text("Branco · M")');
    ok(/\b3\b/.test(linhaV2) && /\b5\b/.test(linhaV2) && /\b4\b/.test(linhaV2) && /2\s*−2/.test(linhaV2), 'contado 3, sistema na hora 5, estoque agora 4, fica 2');
    ok(/Não contadas \(o estoque delas não muda\): Preto · P/.test(tj), 'avisa as cores/tamanhos não contados');
    await print(pg, 'contagem_ajuste');
    await pg.evaluate(() => { window.__S.D.estoque.find(e => e[0] === 'v2' && e[1] === 'l-ipa')[2] = 3; });
    await pg.click('#ctajok'); await pg.waitForSelector('#ctajerr .msg.err');
    ok(/mudou enquanto você conferia/.test(await pg.innerText('#ctajerr')), 'estoque mudou desde a conferência: recusa e oferece conferir de novo');
    await pg.click('#ctajde'); await pg.waitForFunction(() => /2\s*−1/.test((document.querySelector('#dlg2 tr.ctmuda') || {}).innerText || ''));
    await pg.click('#ctajok'); await pg.waitForSelector('#cterr .msg.ok');
    a = await ultimaRpc(pg, 'lin_contagem_ajustar');
    ok(a.p_produto === 'p1' && a.p_conferido.v2 === 3 && /estoque atualizado \(\d ajuste/.test(await pg.innerText('#cterr')) && !(await pg.isVisible('#dlg2')), 'atualiza o estoque da peça');
    ok(/estoque atualizado em/.test(await pg.innerText('.ctpeca')) && /sist\. 2|agora 2/.test(await pg.innerText(`td:has(${cel('v2')})`)), 'peça marcada como atualizada, com o estoque novo');
    await pg.fill(cel('v6'), ''); await pg.waitForTimeout(50);
    // sair sem salvar avisa
    await pg.fill(cel('v3'), '1');
    let perguntou = false; pg.once('dialog', d => { perguntou = /não salvo/.test(d.message()); d.dismiss(); });
    await pg.click('#ctvolta'); await pg.waitForTimeout(150);
    { const ed = pg.locator('.ctpeca tr.ctedl'); const prox = pg.locator('.ctpeca tr.ctedl + tr th.ctcor');
      ok(await ed.count() === 1 && /★ Bordada a mão/.test(await ed.textContent()) && !/Cru/.test(await ed.textContent()) && (await prox.textContent()).trim() === 'Cru', 'tela: peça especial numa linha e a cor embaixo, nas colunas dos tamanhos'); }
    ok(perguntou && await pg.isVisible(cel('v3')), 'sair com digitação não salva pergunta antes');
    await pg.fill(cel('v3'), ''); await pg.waitForTimeout(50);
    ok(await pg.innerText('#ctsujo') === '', 'apagar o que não foi salvo some do aviso');
    await pg.click('#ctvolta'); await pg.waitForSelector('[data-ctab]');
    t = await pg.innerText('#dlg');
    ok(/aberta/i.test(t) && /Continuar/i.test(t) && /Nova contagem/i.test(t), 'lista mostra a contagem aberta para continuar');
    ok(await pg.locator('#ctloja option').count() === 1, 'só a loja sem contagem aberta pode abrir outra');
    await pg.close();
    // dia seguinte: outra página, continua
    ({ pg, erros: e2 } = await pagina(ctx, 'estoque'));
    var e2;
    await pg.click('#pcont'); await pg.waitForSelector('[data-ctab="1"]'); await pg.click('[data-ctab="1"]'); await pg.waitForSelector(cel('v1'));
    ok(await pg.inputValue(cel('v1')) === '2' && await pg.inputValue(cel('v2')) === '3' && await pg.inputValue(cel('v3')) === '', 'outro dia: o que foi salvo volta, o resto em branco');
    await pg.fill(cel('v6'), '1'); await pg.fill(cel('v2'), '');
    await pg.click('#ctsalva'); await pg.waitForSelector('#cterr .msg.ok');
    a = await ultimaRpc(pg, 'lin_contagem_salvar');
    ok(a.p_itens.length === 2 && a.p_itens.find(i => i.variante_id === 'v2').contado === '' && /1 apagado/.test(await pg.innerText('#cterr')), 'apagar um número salvo tira o digitado');
    pg.once('dialog', d => d.accept());
    await pg.click('#ctconc'); await pg.waitForTimeout(300);
    ok((await ultimaRpc(pg, 'lin_contagem_encerrar')).p_acao === 'concluir' && /concluída/.test(await pg.innerText('#dlg')) && await pg.locator(`${cel('v1')}:disabled`).count() === 1, 'concluir: a contagem fica só para ver');
    ok(!erros.length && !e2.length, 'sem erros de JavaScript ' + erros.concat(e2).join(' | '));
    await pg.close();
    ({ pg } = await pagina(ctx, 'vendedora'));
    ok(await pg.locator('#pcont').count() === 0 || !(await pg.isVisible('#pcont')), 'vendedora não vê a contagem');
  } catch (e) { falhas++; console.log('ERRO  ' + (e.stack || e)); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
