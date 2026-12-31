// Teste de tela da aba Etiquetas do Sistema Linum (site/apps/linum/etiquetas.js) com o Playwright do Node e um Supabase
// IMITADO no navegador (só o que a aba usa: lin_estoque_ler, horário e permissões). Produtos FICTÍCIOS.
// Confere a tela (busca, leitor de código, peça especial, digitação à mão, lista guardada) e o PDF de verdade, gerado pelo
// jsPDF: texto, número de folhas e a leitura de TODOS os códigos de barras com o zbar (pyzbar) a 300 dpi.
// Precisa de: Playwright, jsPDF 2.5.1 (JSPDF=caminho do jspdf.umd.min.js; sem ele usa o CDN), pdftoppm/pdftotext e
// python3 com pyzbar + libzbar. Uso: node testes/linum/tela_etiquetas_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http'), os = require('os'), { execFileSync } = require('child_process');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..');
const SAIDA = process.argv[2] || null;
const PORTA = 8832;

const DADOS = {
  papel: 'vendedora', minha_loja: 'l-gav', comissao_pct: 0,
  lojas: [{ id: 'l-ipa', nome: 'Ipanema' }, { id: 'l-gav', nome: 'Gávea' }],
  produtos: [
    { id: 'p1', referencia: 'VES-MAR', descricao: 'Vestido Mar', categoria: 'Vestido', preco_venda: 489, codigo_barras: '20260000101', tecido: '100% Linho',
      variantes: [{ id: 'v1', cor: 'Azul', tamanho: 'P', edicao: '', preco_venda: null, codigo_barras: null },
                  { id: 'v2', cor: 'Azul', tamanho: 'M', edicao: '', preco_venda: null, codigo_barras: null },
                  { id: 'v3', cor: 'Off White', tamanho: 'M', edicao: '', preco_venda: null, codigo_barras: null },
                  { id: 'v4', cor: 'Azul', tamanho: 'G', edicao: '', preco_venda: null, codigo_barras: null }] },
    { id: 'p2', referencia: 'CAL-ARE', descricao: 'Calça Areia', categoria: 'Calça', preco_venda: 1359, codigo_barras: '20260000102', tecido: null,
      variantes: [{ id: 'v5', cor: 'Cru', tamanho: '38', edicao: '', preco_venda: null, codigo_barras: null },
                  { id: 'v8', cor: 'Cru', tamanho: '40', edicao: 'Bordada', preco_venda: 1590, codigo_barras: '20260000318' }] },
    { id: 'p3', referencia: 'CAM-BRI', descricao: 'Camisa Brisa', categoria: 'Camisa', preco_venda: 299, codigo_barras: '20260000103', tecido: 'Linho 100% ou Gaze de linho',
      variantes: [] }],
  estoque: [['v1', 'l-gav', 3], ['v2', 'l-gav', 1], ['v4', 'l-gav', 2], ['v5', 'l-gav', 4], ['v8', 'l-gav', 1], ['v2', 'l-ipa', 5]],
};
const FALSO = `(() => {
  const D = ${JSON.stringify(DADOS)};
  const ok = data => Promise.resolve({ data, error: null });
  const consulta = () => { const q = { select: () => q, eq: () => q, order: () => q, maybeSingle: () => ok({ admin: false }), then: (r, j) => ok([]).then(r, j) }; return q; };
  window.supabase = { createClient: () => ({
    auth: { getSession: async () => ({ data: { session: { user: { id: 'u-vend' } } } }) },
    from: () => consulta(),
    rpc: async fn => fn === 'lin_estoque_ler' ? { data: JSON.parse(JSON.stringify(D)), error: null }
      : fn === 'lin_meu_horario' ? { data: { liberado: true }, error: null }
      : fn === 'lin_minhas_permissoes' ? { data: { producao: false, producao_valores: false }, error: null }
      : { data: null, error: null } }) };
})();`;

function servidor() {
  return http.createServer((req, res) => {
    let p = decodeURIComponent(req.url.split('?')[0]);
    if (p === '/config.js') { res.end('window.NERVIA_CONFIG={SUPABASE_URL:"http://x",SUPABASE_ANON_KEY:"anon"};'); return; }
    if (p.endsWith('/')) p += 'index.html';
    const f = path.join(RAIZ, 'site', p);
    if (!f.startsWith(path.join(RAIZ, 'site')) || !fs.existsSync(f)) { res.statusCode = 404; res.end('404'); return; }
    res.setHeader('content-type', f.endsWith('.html') ? 'text/html; charset=utf-8' : f.endsWith('.js') ? 'text/javascript' : f.endsWith('.png') ? 'image/png' : 'application/octet-stream');
    fs.createReadStream(f).pipe(res);
  }).listen(PORTA);
}

let falhas = 0, oks = 0;
function ok(cond, nome) { if (cond) { oks++; console.log('ok  ' + nome); } else { falhas++; console.log('FALHOU  ' + nome); } }

// Niimbot D110 imitada: a NiimBlueLib falsa anota o que a tela mandou imprimir (Bluetooth de verdade não existe no teste)
const NIIM_FALSA = `(() => {
  const R = window.__niim = { conexoes: 0, init: 0, fim: 0, paginas: [], opts: null, tipo: null };
  window.niimbluelib = {
    LabelType: { WithGaps: 1 }, PageColorType: { SingleColor: 0 },
    ImageEncoder: { encodeCanvas: (cv, cor, dir) => ({ rows: cv.width, cols: cv.height, dir, cor }) },
    NiimbotBluetoothClient: class { on() {} isConnected() { return !!this.c; } async connect() { this.c = true; R.conexoes++; }
      getPrintTaskType() { return 'D110'; }
      get protocol() { return { newPrintTask: (t, o) => { R.tipo = t; R.opts = o; return {
        printInit: async () => { R.init++; }, printPage: async (img, q) => { R.paginas.push([img.rows, img.cols, img.dir, q]); },
        waitForPageFinished: async () => {}, printEnd: async () => { R.fim++; } }; } }; } } };
})();`;

async function pagina(ctx, bluetooth) {
  const pg = await ctx.newPage(); const erros = [];
  if (bluetooth) await pg.addInitScript(() => { Object.defineProperty(navigator, 'bluetooth', { value: { requestDevice: async () => ({}) } }); });
  await pg.route('**/niimbluelib@*/**', r => r.fulfill({ body: NIIM_FALSA, contentType: 'text/javascript' }));
  pg.on('pageerror', e => erros.push(String(e)));
  await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO, contentType: 'text/javascript' }));
  if (process.env.JSPDF) await pg.route('**/jspdf/2.5.1/**', r => r.fulfill({ body: fs.readFileSync(process.env.JSPDF), contentType: 'text/javascript' }));
  await pg.goto(`http://127.0.0.1:${PORTA}/apps/linum/?aba=estoque`);
  await pg.waitForSelector('#app:not(.oculto)');
  return { pg, erros };
}
const print = async (pg, nome) => { if (SAIDA) await pg.screenshot({ path: path.join(SAIDA, nome + '.png'), fullPage: true }); };
const linhas = pg => pg.$$eval('#etqlista table tr', trs => trs.slice(1).map(tr => [...tr.querySelectorAll('td')].slice(0, 7).map(td => td.querySelector('input') ? td.querySelector('input').value : td.textContent.trim())));

(async () => {
  const srv = servidor();
  const b = await chromium.launch();
  try {
    const ctx = await b.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true });
    const { pg, erros } = await pagina(ctx, true);
    ok(await pg.locator('#abaEtiquetas').isVisible(), 'vendedora vê a aba Etiquetas');
    await pg.click('#abaEtiquetas');
    ok((await pg.locator('#etqlista').innerText()).includes('Nenhuma etiqueta na lista'), 'lista começa vazia');

    // busca pelo nome, sem acento e em minúsculas
    await pg.fill('#etq', 'calca');
    ok((await pg.locator('#etqres [data-ep]').count()) === 1, 'busca sem acento acha a Calça Areia');
    await pg.fill('#etq', 'vest');
    await pg.click('#etqres [data-ep]');
    ok((await pg.locator('#etqprod [data-eq]').count()) === 4, 'a peça mostra uma linha por variação');
    ok(await pg.inputValue('#ep_tec') === '100% Linho' && await pg.inputValue('#ep_loja') === 'l-gav', 'tecido do cadastro e a loja da vendedora');
    await pg.click('#ep_est');
    ok((await pg.locator('#ep_tot').innerText()) === '6 etiquetas', 'uma por peça em estoque na Gávea: 6');
    await pg.selectOption('#ep_loja', 'l-ipa'); await pg.click('#ep_est');
    ok((await pg.locator('#ep_tot').innerText()) === '5 etiquetas', 'trocando a loja: o estoque de Ipanema (5)');
    await pg.selectOption('#ep_loja', 'l-gav'); await pg.click('#ep_est');
    await print(pg, 'etq_peca');
    await pg.click('#ep_add');
    let l = await linhas(pg);
    ok(l.length === 3 && l.map(x => x[2]).join() === 'P,M,G' && l.every(x => x[4] === 'R$ 489' && x[5] === '20260000101'),
      'entram P, M e G com o preço e o código do produto');
    ok(l.map(x => x[6]).join() === '3,1,2', 'quantidades do estoque');

    // leitor de código de barras (Enter): a peça especial com código, preço e edição próprios
    await pg.fill('#etq', '20260000318'); await pg.press('#etq', 'Enter');
    ok((await pg.locator('#etqprod').innerText()).includes('Calça Areia') && (await pg.locator('#etqprod').innerText()).includes('peça especial'),
      'leitura do código abre a peça (com a peça especial marcada)');
    ok(await pg.inputValue('#ep_tec') === '100% Linho', 'produto sem tecido no cadastro: sugere 100% Linho');
    await pg.fill('#etqprod [data-eq="v8"]', '2');
    await pg.click('#ep_add');
    l = await linhas(pg);
    ok(l.length === 4 && l[3][1] === 'Calça Areia Bordada' && l[3][2] === '40' && l[3][4] === 'R$ 1.590' && l[3][5] === '20260000318',
      'peça especial: descrição com a edição, preço e código próprios');
    // a mesma etiqueta de novo soma a quantidade
    await pg.fill('#etq', 'VES-MAR'); await pg.press('#etq', 'Enter');
    await pg.fill('#etqprod [data-eq="v4"]', '4'); await pg.click('#ep_add');
    l = await linhas(pg);
    ok(l.length === 4 && l[2][6] === '6', 'a mesma etiqueta soma a quantidade (G: 2 + 4)');
    // sem cores e tamanhos
    await pg.fill('#etq', 'brisa'); await pg.click('#etqres [data-ep]');
    ok((await pg.locator('#etqprod').innerText()).includes('ainda não tem cores e tamanhos'), 'peça sem variações: aviso');
    await pg.click('#ep_fechar');

    // à mão
    await pg.click('#em_add');
    ok((await pg.locator('#msg').innerText()).includes('Informe a referência'), 'à mão: referência obrigatória');
    await pg.fill('#em_ref', 'TESTE-1'); await pg.fill('#em_desc', 'Kimono Avulso'); await pg.fill('#em_tam', 'u');
    await pg.fill('#em_val', '1.250,00'); await pg.fill('#em_qtd', '3'); await pg.fill('#em_cod', 'Ação');
    await pg.click('#em_add');
    ok((await pg.locator('#msg').innerText()).includes('código de barras só pode'), 'à mão: código com acento é recusado');
    await pg.fill('#em_cod', ''); await pg.click('#em_add');
    l = await linhas(pg);
    ok(l.length === 5 && l[4][2] === 'U' && l[4][4] === 'R$ 1.250' && l[4][5] === 'sem código', 'à mão: sem código, tamanho em maiúscula, valor arredondado');
    const kp = await pg.locator('#etqlista .kpi b').allInnerTexts();
    ok(kp.join('|') === '15|2|9', 'totais: 15 etiquetas, 2 folhas, 9 espaços vazios');
    await print(pg, 'etq_lista');

    // a lista fica guardada no navegador
    await pg.reload(); await pg.waitForSelector('#app:not(.oculto)'); await pg.click('#abaEtiquetas');
    ok((await linhas(pg)).length === 5, 'a lista continua depois de recarregar a página');

    // Niimbot D110: prévia da 1ª etiqueta (240 × 96 pontos, só preto e branco) sem código de barras
    await pg.waitForFunction(() => window.niimbluelib);
    const prev = await pg.evaluate(() => { const cv = document.getElementById('etqniim_cv'), d = cv.getContext('2d').getImageData(0, 0, cv.width, cv.height).data;
      let cinza = 0; for (let i = 0; i < d.length; i += 4) if (d[i] !== 0 && d[i] !== 255) cinza++;
      return { w: cv.width, h: cv.height, cinza, png: cv.toDataURL() }; });
    ok(prev.w === 240 && prev.h === 96 && prev.cinza === 0, 'Niimbot: prévia de 240 × 96 pontos, só preto e branco');
    const lerMini = png => execFileSync('python3', ['-c', `
import sys, base64, io
from PIL import Image, ImageOps
from pyzbar import pyzbar
im = Image.open(io.BytesIO(base64.b64decode(sys.argv[1].split(',')[1]))).convert('L')
im = ImageOps.expand(im, border=40, fill=255).resize(((240 + 80) * 4, (96 + 80) * 4), Image.NEAREST)
d = pyzbar.decode(im, symbols=[pyzbar.ZBarSymbol.CODE128])
print(d[0].data.decode() if d else '')`, png]).toString().trim();
    ok(lerMini(prev.png) === '', 'Niimbot: a etiqueta pequena sai sem código de barras (nome maior)');
    const altNome = await pg.evaluate(() => { const cv = document.getElementById('etqniim_cv'), d = cv.getContext('2d').getImageData(0, 0, 240, 96).data;
      let a = 96, b = 0; for (let y = 28; y < 96; y++) for (let x = 0; x < 240; x++) if (d[(y * 240 + x) * 4] === 0) { a = Math.min(a, y); b = Math.max(b, y); } return b - a; });
    ok(altNome >= 12, 'Niimbot: o nome da peça aparece na parte de baixo (' + altNome + ' pontos)');
    const borda = await pg.evaluate(() => { const d = document.getElementById('etqniim_cv').getContext('2d').getImageData(0, 0, 240, 96).data;
      let n = 0; for (let y = 0; y < 96; y++) for (let x = 0; x < 240; x++) if ((x < 10 || x >= 230) && d[(y * 240 + x) * 4] === 0) n++; return n; });
    ok(borda === 0, 'Niimbot: nada impresso a menos de 10 pontos das bordas (' + borda + ')');
    const st0 = await pg.locator('#etqniim').innerText();
    ok(st0.includes('Imprimir na Niimbot (15)') && !st0.includes('não fala com impressora'), 'Niimbot: botão com o total da lista');
    await pg.selectOption('#etqniim_dens', '3');
    await pg.click('#etqniim_imp');
    await pg.waitForFunction(() => window.__niim.fim === 1);
    const R = await pg.evaluate(() => window.__niim);
    ok(R.conexoes === 1 && R.tipo === 'D110' && R.opts.totalPages === 15 && R.opts.density === 3 && R.opts.labelType === 1 && R.init === 1,
      'Niimbot: conecta, D110, 15 etiquetas, escuro 3, papel com espaço entre etiquetas');
    ok(JSON.stringify(R.paginas.map(p => p[3])) === JSON.stringify([3, 1, 6, 2, 3]) && R.paginas.every(p => p[0] === 240 && p[1] === 96 && p[2] === 'left'),
      'Niimbot: uma página por etiqueta da lista com a quantidade, deitada');
    ok((await pg.locator('#etqniim_st').innerText()).includes('15 etiquetas impressas'), 'Niimbot: aviso de impressas');
    await pg.click('#etqniim_imp'); await pg.waitForFunction(() => window.__niim.fim === 2);
    ok(await pg.evaluate(() => window.__niim.conexoes) === 1, 'Niimbot: a 2ª impressão usa a mesma conexão');
    // etiqueta sem código de barras: nome em duas linhas, sem barras
    const semCod = await pg.evaluate(() => { const it = ETQ_LISTA.find(i => !i.codigo); const cv = document.createElement('canvas'); cv.width = 240; cv.height = 96;
      etqMini(cv, it); return cv.toDataURL(); });
    ok(lerMini(semCod) === '', 'Niimbot: etiqueta sem código também sai sem barras');
    if (SAIDA) { await pg.locator('#etqniim').screenshot({ path: path.join(SAIDA, 'etq_niimbot.png') });
      fs.writeFileSync(path.join(SAIDA, 'etq_niimbot_mini.png'), Buffer.from(prev.png.split(',')[1], 'base64'));
      fs.writeFileSync(path.join(SAIDA, 'etq_niimbot_semcod.png'), Buffer.from(semCod.split(',')[1], 'base64')); }

    // PDF de verdade
    const [dl] = await Promise.all([pg.waitForEvent('download', { timeout: 30000 }), pg.click('#etq_pdf')]);
    const pasta = fs.mkdtempSync(path.join(os.tmpdir(), 'etq-')), pdf = path.join(pasta, 'etiquetas.pdf');
    await dl.saveAs(pdf);
    ok(/^Etiquetas Linum \d{2}-\d{2}-\d{4}\.pdf$/.test(dl.suggestedFilename()), 'nome do arquivo com a data');
    const info = execFileSync('pdfinfo', [pdf]).toString();
    ok(/Pages:\s+2/.test(info) && /612 x 792/.test(info), 'PDF Carta com 2 folhas');
    const txt = execFileSync('pdftotext', ['-layout', pdf, '-']).toString();
    ok(!/Tam\./.test(txt) && txt.includes('Calça Areia Bordada') && txt.includes('R$ 1.590') && txt.includes('Kimono Avulso'),
      'o PDF sai sem o tamanho, a peça especial e a etiqueta digitada');
    ok((txt.match(/Prazo de troca: 30 dias/g) || []).length === 15, 'um cabeçalho por etiqueta (15)');
    execFileSync('pdftoppm', ['-r', '300', '-png', pdf, path.join(pasta, 'p')]);
    const leitura = execFileSync('python3', ['-c', `
import glob, json
from PIL import Image
from pyzbar import pyzbar
k = 300 / 72; r = []
for f in sorted(glob.glob(${JSON.stringify(pasta)} + '/p-*.png')):
    im = Image.open(f).convert('L')
    for pos in range(12):
        ox, oy = (pos % 4) * 136, (pos // 4) * 216.3
        for y0, y1 in ((150, 205), (205, 258)):
            c = im.crop((int((30 + ox) * k), int((y0 + oy) * k), int((171 + ox) * k), int((y1 + oy) * k)))
            d = pyzbar.decode(c, symbols=[pyzbar.ZBarSymbol.CODE128])
            r.append(d[0].data.decode() if d else '')
print(json.dumps(r))`]).toString();
    const cods = JSON.parse(leitura);
    const esperado = [...Array(3).fill('20260000101'), ...Array(1).fill('20260000101'), ...Array(6).fill('20260000101'), ...Array(2).fill('20260000318'), ...Array(3).fill('')]
      .flatMap(c => [c, c]);
    ok(JSON.stringify(cods.slice(0, esperado.length)) === JSON.stringify(esperado), 'todos os 24 códigos de barras são lidos (e a etiqueta sem código sai sem barras)');
    ok(cods.slice(esperado.length).every(c => c === ''), 'espaços vazios da última folha ficam em branco');
    if (SAIDA) fs.copyFileSync(pdf, path.join(SAIDA, 'etq.pdf'));

    // ajuste da impressão neste computador (16/12/2026: na loja a 2ª e a 3ª fileira saíam abaixo do picote)
    const prazoY = f => [...execFileSync('pdftotext', ['-bbox', '-f', '1', '-l', '1', f, '-']).toString()
      .matchAll(/xMin="([\d.]+)" yMin="([\d.]+)"[^>]*>Prazo</g)].map(m => [+m[1], +m[2]]).filter(m => m[0] < 120).map(m => m[1]).sort((a, b) => a - b);
    const y0 = prazoY(pdf);
    ok(y0.length === 3 && Math.abs(y0[1] - y0[0] - 216.3) < 0.2, 'sem ajuste: fileiras a 216,3 pt (padrão)');
    ok(!(await pg.locator('#etqaj').getAttribute('open') !== null), 'ajuste fechado quando está no padrão');
    await pg.click('#etqaj summary');
    await pg.fill('#etqaj_f', '-1.5'); await pg.dispatchEvent('#etqaj_f', 'change');
    await pg.fill('#etqaj_t', '1'); await pg.dispatchEvent('#etqaj_t', 'change');
    ok(await pg.evaluate(() => localStorage.getItem('linum-etiquetas-ajuste')) === '{"fileiras":-1.5,"tudo":1}', 'ajuste guardado no computador');
    const [dl2] = await Promise.all([pg.waitForEvent('download', { timeout: 30000 }), pg.click('#etq_pdf')]);
    const pdf2 = path.join(pasta, 'ajuste.pdf'); await dl2.saveAs(pdf2);
    const y1 = prazoY(pdf2), mm = 72 / 25.4;
    ok(Math.abs(y1[0] - y0[0] - mm) < 0.2, '"subir ou descer tudo": +1 mm desce a 1ª fileira 1 mm');
    ok(Math.abs((y1[1] - y1[0]) - (216.3 - 1.5 * mm)) < 0.2 && Math.abs((y1[2] - y1[1]) - (216.3 - 1.5 * mm)) < 0.2, '"entre as fileiras": −1,5 mm sobe cada fileira seguinte');
    await pg.reload(); await pg.waitForSelector('#app:not(.oculto)'); await pg.click('#abaEtiquetas'); await pg.waitForSelector('#etqaj');
    ok(await pg.locator('#etqaj').getAttribute('open') !== null && await pg.inputValue('#etqaj_f') === '-1.5' && await pg.inputValue('#etqaj_t') === '1',
      'depois de recarregar o ajuste continua (e o quadro vem aberto)');
    await pg.click('#etqaj_zero');
    ok(await pg.evaluate(() => localStorage.getItem('linum-etiquetas-ajuste')) === '{"fileiras":0,"tudo":0}', 'voltar ao padrão');

    await pg.click('#etq_limpar');
    ok((await pg.locator('#etqlista').innerText()).includes('Nenhuma etiqueta na lista'), 'limpar lista');
    ok(!erros.length, 'sem erro de JavaScript ' + erros.join(' | '));

    // celular
    const cel = await b.newContext({ viewport: { width: 390, height: 844 } });
    const m = await pagina(cel);
    await m.pg.click('#abaEtiquetas');
    await m.pg.fill('#etq', 'vest'); await m.pg.click('#etqres [data-ep]');
    ok(await m.pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'celular: sem rolagem lateral');
    await m.pg.click('#ep_est'); await m.pg.click('#ep_add');
    ok((await m.pg.locator('#etqniim_st').innerText()).includes('não fala com impressora Bluetooth'), 'Niimbot: navegador sem Bluetooth (iPhone) recebe o aviso');
    await print(m.pg, 'etq_celular');
  } catch (e) { falhas++; console.log('FALHOU  ' + e.stack); }
  finally { await b.close(); srv.close(); }
  console.log(`\n${oks} ok, ${falhas} falha(s)`);
  process.exit(falhas ? 1 : 0);
})();
