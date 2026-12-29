// Teste de tela dos aparelhos monitorados pelo IP (Monitor de Links 1.6), com o Supabase falso.
// Uso: node testes/monitor/tela_aparelhos_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..'), PRINTS = process.argv[2];
let FALSO = fs.readFileSync(path.join(RAIZ, 'testes', 'supabase_falso.js'), 'utf8');
const MON = `const agora = Date.now(), iso = m => new Date(agora - m * 6e4).toISOString();
  const eq = (id, nome, o) => ({ id, local_id: "L1", nome, modelo: "hEX", intervalo_seg: 60, ativo: true, token_em: iso(9999), token_fim: "abcd", ultimo_contato: iso(0), ros_versao: "6.49.20", uptime: "5d", cpu: 7, ...o });
  const lk = (id, e, chave, nome) => ({ id, equipamento_id: e, chave, nome, operadora: "", contratado: "", alvo: "8.8.8.8", ativo: true, status: "ok", ultimo_rtt: 9, ultima_perda: 0, ordem: 0 });
  const pt = (n, r, v, nome, x) => ({ n: nome || "ether" + n, d: "ether" + n, r, x: !!x, v: v || "" });
  const ap = (id, e, nome, fim, tipo, status, m, o) => ({ id, equipamento_id: e, nome, ip: "192.168.10." + fim, tipo, ativo: true, avisar: true, status, status_desde: iso(m), ultimo_em: iso(0), ...o });
  const db = {
    mon_locais: [{ id: "L1", nome: "Matriz", cliente: "Empresa Exemplo", obs: "", ativo: true }],
    mon_equipamentos: [eq("E1", "RB Matriz"), eq("E2", "RB Filial"), eq("E3", "RB Parado"), eq("E4", "RB Novo", { token_em: null, ultimo_contato: null })],
    mon_links: [lk("K1", "E1", "principal", "Fibra"), lk("K2", "E1", "backup", "Reserva"), lk("K3", "E2", "principal", "Fibra"), lk("K4", "E3", "principal", "Fibra")],
    mon_estado_atual: [
      { equipamento_id: "E1", em: iso(0), dispositivos: 12, portas: [pt(1, true, "1Gbps", "WAN <b>"), pt(2, true, "1Gbps"), pt(3, true, "100Mbps"), pt(4, true, "1Gbps"), pt(5, false)],
        trafego: [{ k: "principal", i: "ether1", rx: 425e6, tx: 119e6 }, { k: "backup", i: "ether2", rx: 5e6, tx: 1e6 }] },
      { equipamento_id: "E3", em: iso(60), dispositivos: null, portas: [pt(1, true, "1Gbps"), pt(2, false, "", "", true)], trafego: [{ k: "principal", i: "ether1", rx: null, tx: null }] }],
    mon_quedas: [], mon_acessos: [], mon_amostras: [], mon_eventos: [], mon_avisos_destinos: [], 
    mon_aparelhos: [ap(1, "E1", "Câmera da entrada", 50, "camera", "ok", 4000), ap(2, "E1", "Câmera do estoque", 51, "camera", "fora", 23), ap(3, "E1", "Gravador", 60, "gravador", "ok", 9000),
      ap(4, "E1", "Access point loja <b>", 70, "access_point", "ok", 700), ap(5, "E1", "Impressora do caixa", 80, "impressora", "ok", 90, { avisar: false }),
      ap(6, "E3", "Servidor", 90, "servidor", "fora", 200, { ultimo_em: iso(60) }), ap(7, "E2", "Câmera nova", 50, "camera", "sem_dados", 0, { ultimo_em: null, status_desde: null })],
    mon_aparelho_quedas: [{ id: 1, aparelho_id: 2, inicio: iso(23), fim: null }, { id: 2, aparelho_id: 4, inicio: iso(3000), fim: iso(2988) }, { id: 3, aparelho_id: 6, inicio: iso(200), fim: null }],`;
const troca = (a, b) => { if (!FALSO.includes(a)) throw new Error('supabase_falso.js mudou: ' + a); FALSO = FALSO.replace(a, () => b); };
troca('const db = {', MON);
troca('or(expr) {', 'or(expr) { if (/^fim/.test(expr)) return q;');
troca('if (nome === "apps_vitrine")', `if (nome === "mon_trafego_serie") {
      const passo = { 1: 1, 6: 5, 24: 15 }[p.p_horas], n = p.p_equip === "E1" ? p.p_horas * 60 / passo : 0;
      return { data: Array.from({ length: n }, (_, i) => ({ t: iso((n - 1 - i) * passo), rx: Math.round(3e8 + 1.3e8 * Math.sin(i / 3) + i * 1e6), tx: Math.round(1e8 + 3e7 * Math.sin(i / 4)) })), error: null }; }
    if (nome === "apps_vitrine")`);
if (PRINTS) FALSO = FALSO.replaceAll(' <b>', '');   // imagem para mostrar, sem o nome de teste
const CONFIG = 'window.NERVIA_CONFIG={SUPABASE_URL:"https://teste.supabase.co",SUPABASE_ANON_KEY:"chave-x"};';
const TIPOS = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png' };
const srv = http.createServer((req, res) => {
  let f = path.join(RAIZ, 'site', decodeURIComponent(req.url.split('?')[0]));
  if (fs.existsSync(f) && fs.statSync(f).isDirectory()) f = path.join(f, 'index.html');
  if (!fs.existsSync(f)) { res.writeHead(404); return res.end(); }
  res.writeHead(200, { 'Content-Type': TIPOS[path.extname(f)] || 'application/octet-stream' }); res.end(fs.readFileSync(f));
});
const falhas = [], ok = (c, n) => { console.log((c ? 'ok  ' : 'FALHOU ') + n); if (!c) falhas.push(n); };

(async () => {
  await new Promise(r => srv.listen(8826, '127.0.0.1', r));
  const nav = await chromium.launch(), erros = [];
  const abrir = async (papel, viewport, tema) => {
    const pg = await nav.newPage({ viewport, colorScheme: tema || 'light', deviceScaleFactor: PRINTS ? 2 : 1 });
    pg.on('pageerror', e => erros.push(String(e)));
    await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO, contentType: 'text/javascript' }));
    await pg.route('**/config.js', r => r.fulfill({ body: CONFIG, contentType: 'text/javascript' }));
    await pg.goto('http://127.0.0.1:8826/apps/monitor/?papel=' + papel); await pg.waitForSelector('.eq'); return pg;
  };
  const print = (pg, n) => PRINTS && pg.screenshot({ path: path.join(PRINTS, n + '.png'), fullPage: true });
  const semLado = pg => pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1);

  let pg = await abrir('admin', { width: 1280, height: 900 });
  const c1 = await pg.innerText('[data-equip=E1]');
  ok(c1.includes('4/5 aparelhos no ar') && /Câmera do estoque fora do ar\s*· há 23 min/.test(c1), 'Painel: quantos no ar e quem está fora');
  ok(!(await pg.innerText('[data-equip=E3]')).includes('fora do ar'), 'Painel: sem teste recente não aparece como fora do ar');
  ok(/Aparelhos fora do ar\s*1/i.test(await pg.innerText('.kpis')), 'Painel: contagem dos aparelhos fora do ar');
  await print(pg, 'aparelhos_painel');
  await pg.click('[data-equip=E1]'); await pg.waitForSelector('#apCard');
  let t = await pg.innerText('#apCard');
  ok(t.includes('4 de 5 no ar') && (await pg.innerText('.ap >> nth=0')).includes('Câmera do estoque') && t.includes('192.168.10.51'), 'detalhe: fora do ar em primeiro, com IP');
  ok(t.includes(PRINTS ? 'Access point loja' : 'Access point loja <b>') && t.includes('sem e-mail') && t.includes('em aberto') && t.includes('12 min'), 'detalhe: nome sem virar HTML, aviso desligado e histórico');
  await print(pg, 'aparelhos_computador');
  await pg.click('#apCard [data-acao=novoAparelho]');
  ok(await pg.inputValue('#dlg select[name=equip]') === 'E1', 'novo aparelho: roteador já escolhido');
  if (PRINTS) { await pg.fill('#dlg input[name=nome]', 'Câmera do depósito'); await pg.fill('#dlg input[name=ip]', '192.168.10.52'); await pg.screenshot({ path: path.join(PRINTS, 'aparelhos_cadastro.png') }); }
  const tenta = async (nome, ip) => { if (!await pg.evaluate(() => dlg.open)) await pg.click('#apCard [data-acao=novoAparelho]'); await pg.fill('#dlg input[name=nome]', nome); await pg.fill('#dlg input[name=ip]', ip); await pg.click('#dlg button[value=ok]'); await pg.waitForTimeout(250); return pg.innerText('#msg'); };
  ok((await tenta('X', '192.168.10.999')).includes('IP inválido'), 'cadastro: IP inválido recusado');
  ok((await tenta('X', '8.8.8.8')).includes('IP interno'), 'cadastro: IP da internet recusado');
  ok((await tenta('X', '192.168.10.50')).includes('Câmera da entrada'), 'cadastro: IP repetido diz de quem é');
  ok((await tenta('Câmera do depósito', '192.168.10.52')).includes('Aparelho incluído') && await pg.locator('.ap').count() === 6, 'cadastro: incluído na lista');
  await pg.click('[data-acao=voltar]'); await pg.click('[data-equip=E3]'); await pg.waitForSelector('#apCard');
  t = await pg.innerText('#apCard'); ok(t.includes('Sem informação') && !/Fora do ar/.test(t) && !t.includes('em aberto'), 'teste antigo: "Sem informação", nunca "Fora do ar"');
  await pg.click('[data-acao=voltar]'); await pg.click('[data-equip=E2]'); await pg.waitForSelector('#apCard');
  ok((await pg.innerText('#apCard')).includes('cole uma vez'), 'aguardando: orienta a trocar o script do estado');
  await pg.click('#apCard [data-acao=scriptEstado]'); await pg.fill('#dlg input', 'ether1'); await pg.click('#dlg button[value=ok]'); await pg.waitForSelector('#scriptTxt');
  const sc = await pg.textContent('#scriptTxt');
  ok(sc.includes('/rpc/mon_ping') && sc.includes('output=user as-value') && sc.includes('/ping $alvo count=3 interval=500ms') && !sc.includes('192.168.10.'), 'script: busca a lista no cadastro e testa por ping');
  ok((sc.match(/\{/g) || []).length === (sc.match(/\}/g) || []).length && (sc.match(/\[/g) || []).length === (sc.match(/\]/g) || []).length, 'script: chaves e colchetes fechados');
  if (PRINTS) fs.writeFileSync(path.join(PRINTS, 'nervia-estado.rsc'), sc);
  await pg.click('#dlg button[value=cancelar]');
  await pg.click('.aba[data-v=quedas]'); t = await pg.innerText('#tela'); ok(t.includes('Quedas dos aparelhos monitorados') && t.includes('Câmera do estoque'), 'aba Quedas: quedas dos aparelhos à parte'); await print(pg, 'aparelhos_quedas');
  await pg.click('.aba[data-v=admin]'); t = await pg.innerText('#tela'); ok(t.includes('Aparelhos monitorados') && t.includes('não avisa'), 'Equipamentos: lista de todos'); await print(pg, 'aparelhos_equipamentos');
  pg.once('dialog', d => d.accept()); await pg.click('[data-acao=tiraAparelho][data-id="3"]'); await pg.waitForTimeout(250);
  ok((await pg.innerText('#msg')).includes('excluído'), 'excluir com confirmação');
  await pg.close();
  pg = await abrir('admin', { width: 390, height: 844 }); ok(await semLado(pg), 'celular: Painel sem rolagem lateral');
  await pg.click('[data-equip=E1]'); await pg.waitForSelector('#apCard'); ok(await semLado(pg), 'celular: detalhe sem rolagem lateral'); await print(pg, 'aparelhos_celular'); await pg.close();
  pg = await abrir('cliente', { width: 390, height: 844 }, 'dark'); await pg.click('[data-equip=E1]'); await pg.waitForSelector('#apCard');
  ok(await pg.locator('[data-acao=editAparelho],[data-acao=novoAparelho]').count() === 0 && !(await pg.innerText('#apCard')).includes('sem e-mail'), 'cliente só vê'); await print(pg, 'aparelhos_escuro'); await pg.close();
  ok(!erros.length, 'sem erro de JavaScript ' + erros.join('; '));
  await nav.close(); srv.close();
  console.log(falhas.length ? `${falhas.length} FALHA(S)` : 'TODOS OK'); process.exit(falhas.length ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
