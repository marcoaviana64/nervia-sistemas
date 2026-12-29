// Teste de tela do estado do equipamento (Monitor de Links 1.5): tráfego, portas, dispositivos e script complementar,
// com o Supabase falso. Uso: node testes/monitor/tela_estado_test.js [pasta_prints]
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require('playwright');
const RAIZ = path.resolve(__dirname, '..', '..'), PRINTS = process.argv[2];
let FALSO = fs.readFileSync(path.join(RAIZ, 'testes', 'supabase_falso.js'), 'utf8');
const MON = `const agora = Date.now(), iso = m => new Date(agora - m * 6e4).toISOString();
  const eq = (id, nome, o) => ({ id, local_id: "L1", nome, modelo: "hEX", intervalo_seg: 60, ativo: true, token_em: iso(9999), token_fim: "abcd", ultimo_contato: iso(0), ros_versao: "6.49.20", uptime: "5d", cpu: 7, ...o });
  const lk = (id, e, chave, nome) => ({ id, equipamento_id: e, chave, nome, operadora: "", contratado: "", alvo: "8.8.8.8", ativo: true, status: "ok", ultimo_rtt: 9, ultima_perda: 0, ordem: 0 });
  const pt = (n, r, v, nome, x) => ({ n: nome || "ether" + n, d: "ether" + n, r, x: !!x, v: v || "" });
  const db = {
    mon_locais: [{ id: "L1", nome: "Matriz", cliente: "Empresa Exemplo", obs: "", ativo: true }],
    mon_equipamentos: [eq("E1", "RB Matriz"), eq("E2", "RB Filial"), eq("E3", "RB Parado"), eq("E4", "RB Novo", { token_em: null, ultimo_contato: null })],
    mon_links: [lk("K1", "E1", "principal", "Fibra"), lk("K2", "E1", "backup", "Reserva"), lk("K3", "E2", "principal", "Fibra"), lk("K4", "E3", "principal", "Fibra")],
    mon_estado_atual: [
      { equipamento_id: "E1", em: iso(0), dispositivos: 12, portas: [pt(1, true, "1Gbps", "WAN <b>"), pt(2, true, "1Gbps"), pt(3, true, "100Mbps"), pt(4, true, "1Gbps"), pt(5, false)],
        trafego: [{ k: "principal", i: "ether1", rx: 425e6, tx: 119e6 }, { k: "backup", i: "ether2", rx: 5e6, tx: 1e6 }] },
      { equipamento_id: "E3", em: iso(60), dispositivos: null, portas: [pt(1, true, "1Gbps"), pt(2, false, "", "", true)], trafego: [{ k: "principal", i: "ether1", rx: null, tx: null }] }],
    mon_quedas: [], mon_acessos: [], mon_amostras: [], mon_eventos: [], mon_avisos_destinos: [], mon_aparelhos: [], mon_aparelho_quedas: [],`;
const troca = (a, b) => { if (!FALSO.includes(a)) throw new Error('supabase_falso.js mudou: ' + a); FALSO = FALSO.replace(a, () => b); };
troca('const db = {', MON);
troca('if (nome === "apps_vitrine")', `if (nome === "mon_trafego_serie") {
      const passo = { 1: 1, 6: 5, 24: 15 }[p.p_horas], n = p.p_equip === "E1" ? p.p_horas * 60 / passo : 0;
      return { data: Array.from({ length: n }, (_, i) => ({ t: iso((n - 1 - i) * passo), rx: Math.round(3e8 + 1.3e8 * Math.sin(i / 3) + i * 1e6), tx: Math.round(1e8 + 3e7 * Math.sin(i / 4)) })), error: null }; }
    if (nome === "apps_vitrine")`);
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
  await new Promise(r => srv.listen(8824, '127.0.0.1', r));
  const nav = await chromium.launch(), erros = [];
  const abrir = async (papel, viewport, tema) => {
    const pg = await nav.newPage({ viewport, colorScheme: tema || 'light', deviceScaleFactor: PRINTS ? 2 : 1 });
    pg.on('pageerror', e => erros.push(String(e)));
    await pg.route('**/supabase-js@*/**', r => r.fulfill({ body: FALSO, contentType: 'text/javascript' }));
    await pg.route('**/config.js', r => r.fulfill({ body: CONFIG, contentType: 'text/javascript' }));
    await pg.goto('http://127.0.0.1:8824/apps/monitor/?papel=' + papel); await pg.waitForSelector('.eq'); return pg;
  };
  const print = (pg, n) => PRINTS && pg.screenshot({ path: path.join(PRINTS, n + '.png'), fullPage: true });
  const semLado = pg => pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1);

  let pg = await abrir('admin', { width: 1280, height: 900 });
  const c1 = await pg.innerText('[data-equip=E1]');
  ok(c1.includes('430 Mbps') && c1.includes('120 Mbps') && c1.includes('4/5 portas') && c1.includes('12 dispositivos'), 'cartão do Painel: resumo com a soma dos links');
  ok(!(await pg.innerText('[data-equip=E3]')).includes('portas'), 'cartão: dado velho não aparece como atual');
  await print(pg, 'estado_painel');
  await pg.click('[data-equip=E1]'); await pg.waitForSelector('.estado');
  let t = await pg.innerText('#tela');
  ok(t.includes('Rede ativa') && /430\s*Mbps/.test(t) && /120\s*Mbps/.test(t) && t.includes('4 portas ativas'), 'detalhe: situação, recebimento, envio e portas ativas');
  ok(await pg.locator('.porta').count() === 5 && await pg.locator('.porta.on').count() === 4, 'detalhe: 5 portas, 4 verdes');
  ok((await pg.locator('.porta').first().getAttribute('title')) === 'WAN <b>: com cabo conectado, 1 Gbps', 'porta: nome (sem virar HTML) e velocidade');
  ok(t.includes('Fibra') && /425\s*Mbps/.test(t), 'detalhe: tráfego de cada link quando há mais de um');
  ok(t.includes('Latência — últimas 24 h'), 'detalhe: a latência dos links continua embaixo');
  await pg.hover('.esgraf'); ok(/↓ [\d,]+ Mbps · ↑/.test(await pg.innerText('#esPonto')), 'gráfico: valores do momento apontado');
  await print(pg, 'estado_computador');
  await pg.click('[data-acao=serie][data-id="24"]'); await pg.waitForSelector('.esper.on[data-id="24"]');
  ok(await pg.evaluate(() => __chamadas.some(c => c[0] === 'rpc:mon_trafego_serie' && c[1].p_horas === 24)), 'gráfico: 24 h pede a série de 24 h');
  await pg.click('[data-acao=voltar]'); await pg.click('[data-equip=E3]'); await pg.waitForSelector('.estado.velho');
  t = await pg.innerText('#tela');
  ok(t.includes('Sem dados novos') && t.includes('não dá para contar') && t.includes('desligada') && !t.includes('com endereço'), 'dado velho: aviso; sem DHCP: explica; porta desligada');
  // roteador sem o script complementar: a equipe Nervia gera daqui
  await pg.click('[data-acao=voltar]'); await pg.click('[data-equip=E2]'); await pg.click('.esvazio [data-acao=scriptEstado]');
  await pg.click('#dlg button[value=ok]'); await pg.waitForTimeout(200);
  ok((await pg.innerText('#msg')).includes('Informe a interface'), 'script: exige a interface');
  await pg.click('.esvazio [data-acao=scriptEstado]'); await pg.fill('#dlg input', 'ether1"]; /x'); await pg.click('#dlg button[value=ok]'); await pg.waitForTimeout(200);
  ok((await pg.innerText('#msg')).includes('não aceito'), 'script: nome de interface perigoso recusado');
  await pg.click('.esvazio [data-acao=scriptEstado]'); await pg.fill('#dlg input', 'ether1-WAN'); await pg.click('#dlg button[value=ok]');
  await pg.waitForSelector('#scriptTxt'); const sc = await pg.textContent('#scriptTxt');
  ok(sc.includes('{"principal"="ether1-WAN"}') && sc.includes('/rest/v1/rpc/mon_estado') && sc.includes('":local token \\""') && sc.includes('chave-x'), 'script: interface, endereço, chave e leitura do token do nervia-monitor');
  ok(!/remove \[find name="nervia-monitor"\]/.test(sc) && !(await pg.evaluate(() => __chamadas.some(c => c[0] === 'rpc:mon_gerar_token'))), 'script: não mexe no nervia-monitor nem troca o token');
  const abre = (sc.match(/\{/g) || []).length, fecha = (sc.match(/\}/g) || []).length;
  ok(abre === fecha && [...sc].every(ch => ch.charCodeAt(0) < 128 || sc.split('\n')[0].includes(ch)), 'script: chaves fechadas e sem acento');
  if (PRINTS) fs.writeFileSync(path.join(PRINTS, 'nervia-estado.rsc'), sc);
  await pg.close();

  pg = await abrir('admin', { width: 390, height: 844 });
  await pg.click('[data-equip=E1]'); await pg.waitForSelector('.estado');
  ok(await semLado(pg), 'celular sem rolagem lateral'); await print(pg, 'estado_celular'); await pg.close();
  pg = await abrir('admin', { width: 390, height: 844 }, 'dark');
  await pg.click('[data-equip=E1]'); await pg.waitForSelector('.estado'); await print(pg, 'estado_escuro'); await pg.close();
  pg = await abrir('cliente', { width: 390, height: 844 });
  await pg.click('[data-equip=E2]'); await pg.waitForSelector('.escab');
  ok(await pg.locator('[data-acao=scriptEstado]').count() === 0, 'cliente não vê o gerador de script'); await pg.close();
  ok(!erros.length, 'sem erro de JavaScript ' + erros.join('; '));
  await nav.close(); srv.close();
  console.log(falhas.length ? `${falhas.length} FALHA(S)` : 'TODOS OK'); process.exit(falhas.length ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
