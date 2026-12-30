// Teste de tela do LINUM NO CELULAR (Sistema Linum 3.3, site/apps/linum/celular/) com o Playwright do Node e um
// Supabase IMITADO no navegador. Dados FICTÍCIOS. Uso: node testes/linum/tela_celular_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium, devices } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8871;
const hoje = new Date().toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' });
const dia = n => { const x = new Date(hoje + 'T12:00:00Z'); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };

const DADOS = { papel: 'vendedora', minha_loja: 'l-ipa', comissao_pct: 2,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [
    { id: 'p1', referencia: 'A16', descricao: 'Bata Cadarço', categoria: 'Bata', tecido: 'Linho', preco_venda: 489, codigo_barras: '20260000123',
      variantes: [{ id: 'v1', cor: 'Natural', tamanho: 'M' }, { id: 'v2', cor: 'Natural', tamanho: 'P' }, { id: 'v3', cor: 'Natural', tamanho: 'GG' },
        { id: 'v4', cor: 'Azul', tamanho: 'G' }, { id: 'v5', cor: 'Natural', tamanho: 'M', edicao: 'Bordada', preco_venda: 690, codigo_barras: '20260000999' }] },
    { id: 'p2', referencia: 'B12', descricao: 'Bata Longa', categoria: 'Bata', tecido: 'Linho', preco_venda: 620, variantes: [{ id: 'w1', cor: 'Cru', tamanho: 'M' }] },
    { id: 'p3', referencia: 'C04', descricao: 'Calça Reta', categoria: 'Calça', tecido: 'Linho', preco_venda: 700, variantes: [{ id: 'x1', cor: 'Cru', tamanho: 'M' }] }],
  estoque: [['v1', 'l-ipa', 3], ['v2', 'l-ipa', 2], ['v3', 'l-gav', 1], ['v5', 'l-ipa', 1], ['w1', 'l-gav', 2], ['x1', 'l-ipa', 4]] };
const CLI = [{ id: 'c1', nome: 'Ana Souza', telefone: '21999990001', proximo_contato: dia(-1), responsavel_id: 'u-vendedora', responsavel_nome: 'Silvana', aniversario_dia: 22, aniversario_mes: 12 },
  { id: 'c2', nome: 'Bia Lima', telefone: '' }];
const it = (ref, desc, cor, tam, cat, prod) => ({ referencia: ref, descricao: desc, cor, tamanho: tam, edicao: '', quantidade: 1, categoria: cat, tecido: 'Linho', produto: prod });
const PERFIL = { c1: { compras: [
  { id: 30, data: dia(-80), em: dia(-80) + 'T14:00:00Z', loja: 'Ipanema', vendedora: 'Silvana', valor: 1200, formas: ['credito'], itens: [it('B12', 'Bata Longa', 'Natural', 'M', 'Bata', 'p2')] },
  { id: 41, data: dia(-30), em: dia(-30) + 'T15:00:00Z', loja: 'Gávea', vendedora: 'Meire', valor: 700, formas: ['pix'], itens: [it('C04', 'Calça Reta', 'Natural', 'M', 'Calça', 'p3')] }],
  devolvidas: [], malinhas: [], ajustes: [], visitas: [] } };

const FALSO = `(() => {
  const S = window.__S = { D: ${JSON.stringify(DADOS)}, rpc: [], cli: ${JSON.stringify(CLI)}, perfil: ${JSON.stringify(PERFIL)}, logado: __LOGADO__,
    vendas: [], itens: [], nfce: [], pres: [], contatos: [{ id: 1, cliente_id: 'c1', em: '${dia(-3)}T13:00:00Z', por: 'u-vendedora', por_nome: 'Silvana', canal: 'whatsapp', resultado: 'vai_a_loja', texto: 'Vem semana que vem' }] };
  S.D.papel = '__PAPEL__';
  const eu = 'u-' + S.D.papel;
  const ok = data => Promise.resolve({ data, error: null }), erro = m => Promise.resolve({ data: null, error: { message: m } });
  const tabela = t => ({ lin_clientes: S.cli, lin_contatos: S.contatos, lin_vendas: S.vendas, lin_venda_itens: S.itens, lin_prevendas: S.pres, lin_nfce: S.D.papel === 'vendedora' ? [] : S.nfce }[t] || []);
  const consulta = tab => { const f = []; let um = false;
    const q = { select: () => q, order: () => q, limit: () => q, eq: (c, v) => { f.push(x => x[c] === v); return q; },
      gte: (c, v) => { f.push(x => x[c] >= v); return q; }, in: (c, l) => { f.push(x => l.includes(x[c])); return q; },
      maybeSingle: () => { if (tab === 'perfis') return ok({ admin: false }); um = true; return q; },
      range: (a, b) => ok(tabela(tab).filter(x => f.every(g => g(x))).slice(a, b + 1)),
      then: (r, j) => { const l = tabela(tab).filter(x => f.every(g => g(x))); return Promise.resolve({ data: um ? (l[0] || null) : l, error: null }).then(r, j); } };
    return q; };
  const fns = {
    lin_estoque_ler: () => ok(JSON.parse(JSON.stringify(S.D))), lin_meu_horario: () => ok(S.fora ? { liberado: false, horario: {} } : { liberado: true }),
    lin_benef_no_estoque: () => ok([]), lin_cond_no_estoque: () => ok([{ variante_id: 'v4', loja_id: 'l-ipa', pecas: 1, itens: [{ pecas: 1, tipo: 'malinha', n: 7, cliente: 'Bia', prazo: '${dia(2)}' }] }]),
    lin_videos_produtos: () => ok({ p1: 'https://drive.google.com/drive/folders/x' }), lin_vendedoras: () => ok([{ user_id: 'u-vendedora', nome: 'Silvana Costa' }]),
    lin_cliente_credito: ({ p_cliente }) => ok({ saldo: p_cliente === 'c1' ? 120 : 0, extrato: [] }),
    lin_cliente_perfil: ({ p_cliente }) => { const d = JSON.parse(JSON.stringify(S.perfil[p_cliente] || { compras: [], devolvidas: [], malinhas: [], ajustes: [], visitas: [] }));
      d.dono = S.D.papel === 'dono'; if (!d.dono) d.compras.forEach(v => { v.valor = null; v.formas = null; }); return ok(d); },
    lin_venda_registrar: ({ p }) => { if (!p.itens.length) return erro('sem peças'); const id = 77 + S.vendas.length;
      S.vendas.push({ id, loja_id: p.loja_id, data: p.data, vendedora_nome: 'Silvana Costa', cliente_id: p.cliente_id, valor_bruto: 1189, valor_itens: 1150, desconto: 0, valor_total: 1150,
        credito_usado: 120, valor_nf: 1030, pagamentos: p.pagamentos });
      p.itens.forEach((i, k) => S.itens.push({ id: k, venda_id: id, referencia: 'REF' + k, descricao: 'Peça', cor: 'Natural', tamanho: 'M', quantidade: i.quantidade, valor_unitario: i.valor_unitario, valor_total: i.valor_unitario * i.quantidade, preco_tabela: i.valor_unitario, desconto_pct: i.desconto_pct }));
      return ok(id); },
    lin_prevenda_salvar: ({ p }) => { if ((p.pendencia || '').length < 3) return erro('Escreva o que precisa ser conferido');
      const x = p.id ? S.pres.find(y => y.id === p.id) : { id: 40 + S.pres.length, situacao: 'aberta', criado_por: 'u-' + S.D.papel, criado_nome: 'Silvana Costa', criado_em: new Date().toISOString() };
      Object.assign(x, { loja_id: p.loja_id, vendedora_id: p.vendedora_id, cliente_id: p.cliente_id, pendencia: p.pendencia, total: p.total, dados: p.dados, pecas: p.dados.itens.reduce((a, i) => a + Number(i.q), 0) });
      if (!p.id) S.pres.push(x); return ok(x.id); },
    lin_prevenda_vender: ({ p_id, p }) => { const x = S.pres.find(y => y.id === p_id); const r = fns.lin_venda_registrar({ p }); x.situacao = 'vendida'; x.venda_id = r.data; return r; },
    lin_prevenda_descartar: ({ p_id, p_motivo }) => { if ((p_motivo || '').length < 3) return erro('motivo'); S.pres.find(y => y.id === p_id).situacao = 'descartada'; return ok(null); },
    lin_cliente_salvar: ({ p }) => { const id = 'c9' + S.cli.length; S.cli.push({ id, nome: p.nome, telefone: p.telefone }); return ok(id); },
    lin_nfce_da_venda: ({ p_venda }) => ok(S.nfce.filter(x => x.venda_id === p_venda)),
    lin_vendas_com_nf: ({ p_vendas }) => ok(S.nfce.filter(x => p_vendas.includes(x.venda_id) && x.situacao === 'autorizada').map(x => ({ venda_id: x.venda_id, ambiente: x.ambiente }))),
    lin_contato_registrar: ({ p }) => { S.contatos.unshift({ id: 9, cliente_id: p.cliente_id, em: new Date().toISOString(), por: eu, por_nome: 'Silvana', canal: p.canal, resultado: p.resultado, texto: p.texto }); return ok(9); },
  };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: S.logado ? { user: { id: eu } } : null } }),
      signInWithPassword: async ({ email, password }) => { if (password !== 'certa') return { error: { message: 'Invalid login credentials' } }; S.logado = true; return { error: null }; },
      signOut: async () => { S.logado = false; } },
    from: tab => consulta(tab),
    functions: { invoke: async () => ({ data: { arquivos: [] }, error: null }) },
    rpc: async (fn, args) => { S.rpc.push([fn, args]); return fns[fn] ? fns[fn](args || {}) : { data: null, error: null }; } }) };
})();`;

function servidor() {
  return http.createServer((req, res) => {
    let p = decodeURIComponent(req.url.split('?')[0]);
    if (p === '/config.js') { res.end('window.NERVIA_CONFIG={SUPABASE_URL:"http://x",SUPABASE_ANON_KEY:"anon"};'); return; }
    if (p.endsWith('/')) p += 'index.html';
    const f = path.join(RAIZ, 'site', p);
    if (!f.startsWith(path.join(RAIZ, 'site')) || !fs.existsSync(f)) { res.statusCode = 404; res.end('404'); return; }
    res.setHeader('content-type', f.endsWith('.html') ? 'text/html; charset=utf-8' : f.endsWith('.js') ? 'text/javascript' : f.endsWith('.webmanifest') ? 'application/manifest+json' : 'image/png');
    fs.createReadStream(f).pipe(res);
  }).listen(PORTA);
}

let falhas = 0, oks = 0;
function ok(cond, nome) { if (cond) { oks++; console.log('ok  ' + nome); } else { falhas++; console.log('FALHOU  ' + nome); } }
async function pagina(ctx, papel, logado = true, bt = false) {
  const pg = await ctx.newPage(); const erros = [];
  await pg.addInitScript(() => { window.LINUM_VIDEOS_LIGADO = true; });
  if (bt) await pg.addInitScript(() => {   // impressora Bluetooth imitada: guarda o que foi impresso
    window.__imp = { escolhas: 0, bytes: [] };
    const car = { properties: { write: true }, writeValueWithResponse: async b => { window.__imp.bytes.push(...b); } };
    const dev = { name: 'YY0808', addEventListener() {}, gatt: { connected: false, connect: async () => { dev.gatt.connected = true; return { getPrimaryServices: async () => [{ getCharacteristics: async () => [car] }] }; }, disconnect() { dev.gatt.connected = false; } } };
    Object.defineProperty(navigator, 'bluetooth', { value: { requestDevice: async () => { window.__imp.escolhas++; return dev; } } });
  });   // 3.18: vídeos desligados no app; o teste liga
  await pg.route('**/qrcode-generator/**', r => r.fulfill({ contentType: 'text/javascript', body: 'window.qrcode=()=>({addData(){},make(){},getModuleCount:()=>21,isDark:(y,x)=>(x+y)%2===0,createDataURL:()=>""})' }));
  pg.on('pageerror', e => erros.push(String(e.stack || e).slice(0, 300)));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO.replace('__PAPEL__', papel).replace('__LOGADO__', String(logado)), contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/celular/`);
  return { pg, erros };
}
const semRolagem = pg => pg.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1);

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    for (const [nomeAp, ap] of [['Android', devices['Pixel 7']], ['iPhone', devices['iPhone 13']]]) {
      const ctx = await b.newContext({ ...ap });
      // ---------------- login
      const l = await pagina(ctx, 'vendedora', false, nomeAp === 'Android');
      await l.pg.waitForSelector('#vLogin:not(.oculto)');
      await l.pg.fill('#lEmail', 'silvana@exemplo.com'); await l.pg.fill('#lSenha', 'errada'); await l.pg.click('#lOk');
      await l.pg.waitForSelector('#lErr .msg');
      ok((await l.pg.locator('#lErr').innerText()).includes('E-mail ou senha incorretos'), `${nomeAp}: senha errada avisa em português`);
      await l.pg.fill('#lSenha', 'certa'); await l.pg.click('#lOk');
      await l.pg.waitForSelector('#vApp:not(.oculto)');
      ok((await l.pg.locator('#quem').innerText()) === 'Ipanema', `${nomeAp}: entrou e mostra a loja dela`);
      const pg = l.pg;
      ok((await pg.locator('#tela').innerText()).includes('código de barras'), `${nomeAp}: sem busca, só a dica (não abre lista)`);
      if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, `cel_${nomeAp}_inicio.png`) });
      // ---------------- busca
      await pg.fill('#q', 'bata');
      await pg.waitForSelector('.res');
      let t = await pg.locator('#tela').innerText();
      ok(t.includes('A16 Bata Cadarço') && t.includes('B12 Bata Longa') && !t.includes('Calça'), `${nomeAp}: busca "bata" acha as batas`);
      ok(/6 aqui/.test(t) && /1 na Gávea/.test(t), `${nomeAp}: quantidade na loja dela ("aqui") e na outra (A16: 6 aqui, 1 na Gávea)`);
      ok(/0 aqui/.test(t) && /2 na Gávea/.test(t), `${nomeAp}: peça só na outra loja aparece com 0 aqui`);
      await pg.fill('#q', 'cadarco'); await pg.waitForTimeout(300);
      ok((await pg.locator('#tela').innerText()).includes('A16'), `${nomeAp}: busca sem acento`);
      await pg.locator('[data-f="l:l-ipa"]').click(); await pg.fill('#q', 'longa'); await pg.waitForTimeout(300);
      ok((await pg.locator('#tela').innerText()).includes('Nenhuma peça'), `${nomeAp}: filtro da loja + só com estoque esconde a peça zerada aqui`);
      await pg.locator('[data-f="l:l-ipa"]').click(); await pg.fill('#q', 'bata'); await pg.waitForTimeout(300);
      if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, `cel_${nomeAp}_busca.png`) });
      ok(await semRolagem(pg), `${nomeAp}: busca sem rolagem lateral`);
      // ---------------- peça
      await pg.locator('[data-p="p1"]').click();
      await pg.waitForSelector('#pvolta');
      t = await pg.locator('#tela').innerText();
      ok(t.includes('A16 Bata Cadarço') && t.includes('R$') && t.includes('489,00'), `${nomeAp}: ficha da peça com preço`);
      ok(t.includes('Natural') && t.includes('Azul') && t.includes('Bordada') && t.includes('690,00'), `${nomeAp}: cores e peça especial com preço próprio`);
      ok(t.includes('malinha com Bia'), `${nomeAp}: peça em malinha aparece com o aviso`);
      ok(await pg.locator('#pvid').count() === 1, `${nomeAp}: botão Mostrar à cliente (produto com vídeos)`);
      ok(await semRolagem(pg), `${nomeAp}: peça sem rolagem lateral`);
      if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, `cel_${nomeAp}_peca.png`), fullPage: true });
      await pg.goBack(); await pg.waitForSelector('.res');
      ok(await pg.locator('.res').count() >= 2, `${nomeAp}: Voltar do celular volta à busca`);
      // ---------------- código de barras (lido pela câmera: o resultado entra por scanAchou)
      await pg.evaluate(() => scanAchou('20260000999'));
      await pg.waitForSelector('#pvolta');
      ok((await pg.locator('#tela').innerText()).includes('A16 Bata Cadarço'), `${nomeAp}: código da peça especial abre a peça`);
      await pg.evaluate(() => scanAchou('123'));
      await pg.waitForSelector('.msg.err');
      ok((await pg.locator('.msg.err').innerText()).includes('não encontrado'), `${nomeAp}: código desconhecido avisa`);
      // ---------------- clientes
      await pg.click('#nClientes');
      await pg.waitForSelector('#topoCli:not(.oculto)');
      t = await pg.locator('#tela').innerText();
      ok(t.includes('Para você contatar hoje') && t.includes('Ana Souza') && !t.includes('Bia Lima'), `${nomeAp}: sem busca, só as clientes dela para contatar`);
      await pg.fill('#qc', '0001'); await pg.waitForTimeout(300);
      ok((await pg.locator('#tela').innerText()).includes('Ana Souza'), `${nomeAp}: busca de cliente pelo telefone`);
      await pg.fill('#qc', 'bi'); await pg.waitForTimeout(300);
      ok((await pg.locator('#tela').innerText()).includes('Bia Lima'), `${nomeAp}: busca de cliente pelo nome`);
      // 3.36: cadastrar cliente pela aba Clientes
      await pg.fill('#qc', 'Joana 21977776666'); await pg.waitForTimeout(300); await pg.waitForSelector('#cnova');
      ok((await pg.locator('#tela').innerText()).includes('Nenhuma cliente'), `${nomeAp}: cliente que não existe mostra "Cadastrar cliente"`);
      await pg.click('#cnova');
      ok((await pg.inputValue('#ncnome')) === 'Joana' && (await pg.inputValue('#nctel')) === '21977776666', `${nomeAp}: cadastro já com nome e telefone`);
      await pg.click('#ncok'); await pg.waitForFunction(() => location.hash.startsWith('#cliente/c9'));
      await pg.waitForSelector('#cperfil .card', { timeout: 10000 });
      ok((await pg.locator('#tela').innerText()).includes('Joana'), `${nomeAp}: cliente cadastrada abre a ficha`);
      await pg.click('#nClientes'); await pg.waitForSelector('#topoCli:not(.oculto)');
      await pg.fill('#qc', 'ana'); await pg.waitForTimeout(300);
      await pg.locator('[data-c="c1"]').click();
      await pg.waitForSelector('#cperfil .card', { timeout: 10000 });
      t = await pg.locator('#tela').innerText();
      ok(t.includes('Ana Souza') && t.includes('crédito na loja') && t.includes('120,00'), `${nomeAp}: ficha com o crédito da cliente`);
      ok(t.includes('Perfil da cliente') && t.includes('Veste M') && t.includes('Bata Longa'), `${nomeAp}: perfil da cliente (tamanho, compras)`);
      ok(!t.includes('Total comprado') && !t.includes('1.200'), `${nomeAp}: vendedora não vê valores das compras`);
      ok(t.includes('Vem semana que vem') && t.includes('atrasado'), `${nomeAp}: contatos e próximo contato atrasado`);
      const wa = await pg.locator('a.bt.wa').getAttribute('href');
      ok(wa.startsWith('https://wa.me/5521999990001') && decodeURIComponent(wa).includes('Aqui é Silvana'), `${nomeAp}: WhatsApp com mensagem pronta e o nome dela`);
      ok(await semRolagem(pg), `${nomeAp}: ficha sem rolagem lateral`);
      if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, `cel_${nomeAp}_cliente.png`), fullPage: true });
      await pg.click('#ctok');
      ok((await pg.locator('#cterr').innerText()).includes('resultado'), `${nomeAp}: contato sem resultado é recusado na tela`);
      await pg.selectOption('#ctres', 'conversou'); await pg.fill('#cttxt', 'Mostrei a bata nova'); await pg.click('[data-dias="3"]'); await pg.click('#ctok');
      await pg.waitForSelector('.msg.ok');
      const rc = await pg.evaluate(() => window.__S.rpc.find(r => r[0] === 'lin_contato_registrar'));
      ok(rc && rc[1].p.resultado === 'conversou' && rc[1].p.proximo_contato > rc[1].p.proximo_contato.slice(0, 0) && (await pg.locator('#tela').innerText()).includes('Mostrei a bata nova'), `${nomeAp}: registrar contato grava e aparece na ficha`);
      // ---------------- venda rápida (3.30)
      await pg.evaluate(() => ir('#venda')); await pg.waitForSelector('#vok');
      await pg.click('#vok'); await pg.waitForSelector('#verr .msg');
      ok((await pg.locator('#verr').innerText()).includes('vazia'), `${nomeAp}: venda sem peça é recusada na tela`);
      ok(await pg.locator('#vvend').evaluate(e => e.readOnly), `${nomeAp}: vendedora vende só em nome próprio`);
      // 3.37: "Cancelar esta venda" sempre à vista; com a sacola vazia sai direto para o Estoque
      ok((await pg.locator('#vlimpa').innerText()).includes('Cancelar esta venda'), `${nomeAp}: botão Cancelar esta venda com a sacola vazia`);
      await pg.click('#vlimpa'); await pg.waitForFunction(() => location.hash === '#buscar');
      ok(true, `${nomeAp}: cancelar a venda vazia volta ao Estoque`);
      await pg.evaluate(() => ir('#peca/p1')); await pg.waitForSelector('#pvolta');
      ok(await pg.locator('[data-addv="v3"]').count() === 0 && await pg.locator('[data-addv="v1"]').count() === 1, `${nomeAp}: na peça, só o tamanho com peça na loja da venda põe na sacola`);
      await pg.click('[data-addv="v1"]'); await pg.waitForSelector('.msg.ok');
      ok((await pg.locator('#nSac').innerText()) === '1', `${nomeAp}: sacola com 1 peça no menu`);
      await pg.click('#nVenda'); await pg.waitForSelector('#vpq');
      await pg.fill('#vpq', 'calca'); await pg.waitForSelector('[data-add]');
      await pg.click('[data-add]'); await pg.waitForSelector('[data-vu="1"]');
      const txt = async () => (await pg.locator('#tela').innerText()).replace(/\u00a0/g, ' ');
      t = await txt();
      ok(t.includes('A16') && t.includes('C04') && t.includes('R$ 1.189,00'), `${nomeAp}: sacola com as duas peças e o total`);
      await pg.evaluate(() => { VENDA = { loja: null }; vendaAbrir(); return telaVenda(); }); await pg.waitForSelector('[data-vu="1"]');   // como ao abrir de novo: relê do aparelho
      ok((await txt()).includes('R$ 1.189,00'), `${nomeAp}: a sacola fica guardada no aparelho`);
      let pergunta = ''; pg.once('dialog', d => { pergunta = d.message(); d.dismiss(); });
      await pg.click('#vlimpa'); await pg.waitForTimeout(200);
      ok(pergunta.includes('Cancelar esta venda') && (await txt()).includes('R$ 1.189,00'), `${nomeAp}: cancelar com peças pergunta antes e "não" mantém a sacola`);
      await pg.fill('[data-vu="0"]', '450'); await pg.waitForTimeout(100);
      t = await txt();
      ok(t.includes('R$ 1.150,00') && t.includes('−7,98%'), `${nomeAp}: desconto na peça pelo valor (mostra o %)`);
      await pg.fill('#vcq', 'an'); await pg.waitForSelector('[data-cli="c1"]');
      await pg.click('[data-cli="c1"]'); await pg.waitForSelector('#vcred');
      await pg.check('#vcred'); await pg.waitForTimeout(100);
      ok((await txt()).includes('R$ 1.030,00'), `${nomeAp}: crédito da cliente desconta do a pagar`);
      await pg.selectOption('[data-pg="0"][data-k="parcelas"]', '3'); await pg.fill('[data-pg="0"][data-k="cv"]', '189435334');
      if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, `cel_${nomeAp}_venda.png`), fullPage: true });
      ok(await semRolagem(pg), `${nomeAp}: venda sem rolagem lateral`);
      await pg.click('#vok'); await pg.waitForSelector('#vpsim');
      ok((await pg.locator('#dlgf').innerText()).includes('Imprimir o extrato'), `${nomeAp}: antes de registrar, pergunta se imprime o extrato`);
      ok(!(await pg.evaluate(() => window.__S.rpc.some(r => r[0] === 'lin_venda_registrar'))), `${nomeAp}: a pergunta ainda não registra a venda`);
      await pg.click('#vpsim'); await pg.waitForSelector('#vnova');
      if (nomeAp === 'Android') {
        await pg.waitForSelector('#vimp .msg.ok', { timeout: 10000 });
        const imp = await pg.evaluate(() => ({ e: window.__imp.escolhas, t: new TextDecoder('latin1').decode(new Uint8Array(window.__imp.bytes)) }));
        ok(imp.e === 1 && imp.t.includes('EXTRATO DA VENDA') && imp.t.includes('189435334'), `${nomeAp}: escolheu a impressora uma vez e imprimiu o extrato sozinho (com o CV)`);
      } else {
        await pg.waitForSelector('#dlg2[open] #tmprev', { timeout: 10000 });
        ok((await pg.locator('#tmprev').innerText()).includes('EXTRATO DA VENDA Nº 77'), `${nomeAp}: sem Bluetooth (iPhone), abre o extrato para imprimir pelo navegador`);
        await pg.click('#tmfechar');
      }
      const rv = await pg.evaluate(() => window.__S.rpc.find(r => r[0] === 'lin_venda_registrar')[1].p);
      ok(rv.loja_id === 'l-ipa' && rv.vendedora_id === 'u-vendedora' && rv.cliente_id === 'c1' && rv.data === hoje && rv.itens.length === 2
        && rv.itens[0].valor_unitario === 450 && rv.itens[0].desconto_pct === 7.98 && rv.itens[1].valor_unitario === 700, `${nomeAp}: venda gravada com loja, vendedora, cliente, peças e valores`);
      ok(JSON.stringify(rv.pagamentos) === JSON.stringify([{ forma: 'credito', valor: 1030, parcelas: 3, cv: '189435334' }, { forma: 'credito_loja', valor: 120, parcelas: 1 }]), `${nomeAp}: pagamento no crédito 3x com CV + crédito da cliente`);
      ok((await txt()).includes('Venda nº 77 registrada') && (await pg.locator('#nSac').innerText()) === '', `${nomeAp}: venda registrada e sacola vazia`);
      // 2ª venda: não imprime; impressora já escolhida não pergunta de novo
      await pg.click('#vnova'); await pg.evaluate(() => ir('#peca/p3')); await pg.waitForSelector('[data-addv="x1"]'); await pg.click('[data-addv="x1"]');
      await pg.click('#nVenda'); await pg.waitForSelector('#vok'); await pg.click('#vok'); await pg.waitForSelector('#vpnao');
      if (nomeAp === 'Android') ok((await pg.locator('#dlgf').innerText()).includes('conectada: YY0808') || (await pg.locator('#dlgf').innerText()).includes('Impressora conectada'), `${nomeAp}: 2ª venda já mostra a impressora conectada`);
      const antes = nomeAp === 'Android' ? await pg.evaluate(() => window.__imp.bytes.length) : 0;
      await pg.click('#vpnao'); await pg.waitForSelector('#vnova');
      ok((await txt()).includes('Venda nº 78 registrada') && (nomeAp !== 'Android' || await pg.evaluate(() => window.__imp.bytes.length) === antes) && !(await pg.locator('#dlg2[open]').count()), `${nomeAp}: "Não" só registra e mostra o número`);
      await pg.click('#vnova'); await pg.waitForSelector('#vcq');
      await pg.fill('#vcq', 'Carla 21988887777'); await pg.waitForSelector('#vcnova'); await pg.click('#vcnova');
      ok((await pg.inputValue('#ncnome')) === 'Carla' && (await pg.inputValue('#nctel')) === '21988887777', `${nomeAp}: nova cliente já com nome e telefone separados`);
      await pg.click('#ncok'); await pg.waitForSelector('#vctroca');
      ok((await txt()).includes('Carla'), `${nomeAp}: nova cliente cadastrada e escolhida na venda`);
      // ---------------- vendas: lista e reimpressão (3.32)
      await pg.click('#nVendas'); await pg.waitForSelector('[data-vda="78"]');
      t = await txt();
      ok(t.includes('Nº 78') && t.includes('Nº 77') && t.includes('Ana Souza') && t.includes('Hoje,') && await pg.locator('details[data-dobra][open]').count() === 1, `${nomeAp}: Vendas por dia, o dia de hoje aberto, com a cliente`);
      await pg.click('details[data-dobra] summary'); await pg.waitForTimeout(150);
      ok(!(await pg.locator('[data-vda="78"]').isVisible()), `${nomeAp}: tocar no dia fecha a lista`);
      await pg.click('details[data-dobra] summary'); await pg.waitForSelector('[data-vda="78"]', { state: 'visible' });
      await pg.fill('#vdnum', '77'); await pg.waitForTimeout(700);
      ok(await pg.locator('[data-vda]').count() === 1, `${nomeAp}: busca pelo nº da venda`);
      await pg.click('[data-vda="77"]'); await pg.waitForSelector('#vdext');
      t = await txt();
      ok(t.includes('Venda nº 77') && t.includes('CV 189435334') && t.includes('Sem nota fiscal'), `${nomeAp}: ficha da venda com pagamentos e sem nota`);
      await pg.click('#vdext'); await pg.waitForSelector('#dlg2[open] #tmprev');
      ok((await pg.locator('#tmprev').innerText()).includes('EXTRATO DA VENDA Nº 77'), `${nomeAp}: reimprime o extrato da venda`);
      if (nomeAp === 'Android') {
        const a0 = await pg.evaluate(() => window.__imp.bytes.length);
        await pg.click('#tmimp'); await pg.waitForFunction(a => window.__imp.bytes.length > a, a0);
        ok(true, `${nomeAp}: extrato reimpresso na térmica`);
      }
      await pg.click('#tmfechar');
      // 3.33: a vendedora reimprime a nota já emitida da venda dela
      await pg.evaluate(() => { window.__S.nfce.push({ id: 5, venda_id: 77, numero: 12, serie: 1, ambiente: 1, situacao: 'autorizada', chave: '33261200000000000000650010000000121000000012',
        xml: '<nfeProc xmlns="http://www.portalfiscal.inf.br/nfe"><NFe><infNFe><ide><nNF>12</nNF><serie>1</serie><tpAmb>1</tpAmb><dhEmi>2026-12-28T10:00:00-03:00</dhEmi></ide><emit><CNPJ>11222333000181</CNPJ><xNome>LINUM TESTE</xNome><IE>1</IE><enderEmit><xLgr>Rua</xLgr><xMun>Rio</xMun><UF>RJ</UF></enderEmit></emit><det><prod><cProd>A1</cProd><xProd>Blusa</xProd><qCom>1</qCom><uCom>UN</uCom><vUnCom>100.00</vUnCom><vProd>100.00</vProd></prod></det><total><ICMSTot><vProd>100.00</vProd><vDesc>0</vDesc><vNF>100.00</vNF></ICMSTot></total><pag><detPag><tPag>03</tPag><vPag>100.00</vPag></detPag></pag></infNFe><infNFeSupl><qrCode>https://x/?p=1</qrCode><urlChave>www.fazenda.rj.gov.br/nfce/consulta</urlChave></infNFeSupl></NFe><protNFe><infProt><chNFe>33261200000000000000650010000000121000000012</chNFe><nProt>333</nProt><dhRecbto>2026-12-28T10:00:01-03:00</dhRecbto></infProt></protNFe></nfeProc>' }); return telaVendaVer(77); });
      await pg.waitForSelector('[data-nf="5"]');
      await pg.click('[data-nf="5"]'); await pg.waitForSelector('#dlg2[open] #tmprev');
      t = await pg.locator('#tmprev').innerText();
      ok(t.includes('DANFE NFC-e') && t.includes('NFC-e nº 12'), `${nomeAp}: vendedora reimprime a nota fiscal da venda dela na térmica`);
      await pg.click('#tmfechar');
      // ---------------- pré-venda (3.34): salvar, continuar e vender; descartar
      await pg.evaluate(() => ir('#peca/p3')); await pg.waitForSelector('[data-addv="x1"]'); await pg.click('[data-addv="x1"]');
      await pg.click('#nVenda'); await pg.waitForSelector('#vpre');
      await pg.fill('.vv[data-vu="0"]', '300'); await pg.dispatchEvent('.vv[data-vu="0"]', 'change'); await pg.waitForTimeout(200);
      await pg.click('#vpre'); await pg.waitForSelector('#pvok'); await pg.click('#pvok');
      ok((await pg.locator('#pverr').innerText()).includes('conferido'), `${nomeAp}: pré-venda sem a pendência é recusada`);
      await pg.fill('#pvpend', 'conferir o preço da calça'); await pg.click('#pvok'); await pg.waitForSelector('#vdpres');
      ok(!(await pg.locator('#vdpres').getAttribute('open')) && !(await pg.locator('[data-pvc]').first().isVisible()), `${nomeAp}: pré-vendas começam fechadas`);
      await pg.click('#vdpres summary'); await pg.waitForSelector('[data-pvc]', { state: 'visible' });
      t = await txt();
      const pv = await pg.evaluate(() => window.__S.pres[0]);
      ok(t.includes('Pré-vendas em aberto (1)') && t.includes('conferir o preço da calça') && (await pg.locator('#nSac').innerText()) === '' && pv.dados.itens[0].vu === '300,00' && pv.dados.itens[0].manual === true && !!pv.dados.itens[0].ref,
        `${nomeAp}: pré-venda salva no formato do sistema completo e a sacola fica vazia`);
      ok(!(await pg.evaluate(() => window.__S.rpc.some(r => r[0] === 'lin_venda_registrar' && r[1].p.itens.some(i => i.valor_unitario === 300)))), `${nomeAp}: salvar a pré-venda não registra venda`);
      await pg.click(`[data-pvc="${pv.id}"]`); await pg.waitForSelector('#vpvinfo');
      t = await txt();
      ok(t.includes(`Pré-venda nº ${pv.id}`) && t.includes('Preços e estoque iguais') && (await pg.inputValue('.vv[data-vu="0"]')) === '300,00', `${nomeAp}: continuar abre a pré-venda na sacola com o valor digitado`);
      await pg.click('#vok'); await pg.waitForSelector('#vpnao'); await pg.click('#vpnao'); await pg.waitForSelector('#vnova');
      ok((await txt()).includes(`A pré-venda nº ${pv.id} virou esta venda`) && await pg.evaluate(i => window.__S.pres.find(x => x.id === i).situacao === 'vendida' && window.__S.rpc.some(r => r[0] === 'lin_prevenda_vender' && r[1].p_id === i), pv.id),
        `${nomeAp}: registrar a pré-venda chama a venda da pré-venda e ela fecha`);
      await pg.click('#vnova'); await pg.evaluate(() => ir('#peca/p3')); await pg.waitForSelector('[data-addv="x1"]'); await pg.click('[data-addv="x1"]');
      await pg.click('#nVenda'); await pg.waitForSelector('#vpre'); await pg.click('#vpre'); await pg.fill('#pvpend', 'cliente volta amanhã'); await pg.click('#pvok'); await pg.waitForSelector('[data-pvd]', { state: 'visible' });
      const pv2 = await pg.evaluate(() => window.__S.pres.find(x => x.situacao === 'aberta').id);
      await pg.click(`[data-pvd="${pv2}"]`); await pg.waitForSelector('#pvdok'); await pg.fill('#pvdmot', 'desistiu'); await pg.click('#pvdok');
      await pg.waitForFunction(() => !document.querySelector('#vdpres'));
      ok(await pg.evaluate(i => window.__S.pres.find(x => x.id === i).situacao === 'descartada', pv2), `${nomeAp}: descartar a pré-venda com o motivo`);
      await pg.goBack(); await pg.waitForTimeout(300);
      ok(l.erros.length === 0, `${nomeAp}: sem erro de JavaScript ` + l.erros.join(' | '));
      await ctx.close();
    }
    // ---------------- fora do horário
    const ctx = await b.newContext({ ...devices['Pixel 7'] });
    const f2 = await pagina(ctx, 'vendedora'); await f2.pg.waitForSelector('#vApp:not(.oculto)');
    await f2.pg.evaluate(() => { window.__S.fora = true; return iniciar(); });
    await f2.pg.waitForSelector('#vAviso:not(.oculto)');
    ok((await f2.pg.locator('#avisoTxt').innerText()).includes('Fora do seu horário'), 'fora do horário: não abre o estoque');
    // ---------------- manifesto
    const man = await (await fetch(`http://127.0.0.1:${PORTA}/apps/linum/celular/manifest.webmanifest`)).json();
    ok(man.display === 'standalone' && man.icons.some(i => i.sizes === '512x512') && man.start_url === '/apps/linum/celular/', 'manifesto para instalar (tela cheia, ícone 512)');
    await ctx.close();
  } finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
