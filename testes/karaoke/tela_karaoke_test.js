// Tela do karaokê (site/karaoke/): uma TV e dois celulares no mesmo navegador. Imitados: Realtime (BroadcastChannel),
// player do YouTube e a função de busca. Uso: QRLIB=<qrcode.js 1.4.4> node testes/karaoke/tela_karaoke_test.js [pasta_prints]
// VOZ=<voz.wav gerado por voz_test.js> faz o microfone do celular ouvir alguém cantando (sem ele, o teste da nota da voz falha).
const path = require("path"), fs = require("fs"), http = require("http"), os = require("os");
const { chromium } = require("playwright");
const SITE = path.resolve(__dirname, "../../site"), SAIDA = process.argv[2] || fs.mkdtempSync(path.join(os.tmpdir(), "karaoke-"));
// PARTE=celular ou PARTE=app roda só metade: as duas podem rodar ao mesmo tempo.
const parte = process.env.PARTE, PORTA = parte === "app" ? 8862 : 8861;
let falhas = 0, etag = "a"; const ok = (c, n) => { console.log((c ? "ok  " : "FALHOU  ") + n); if (!c) falhas++; };
const SB = `window.supabase={createClient:()=>({removeChannel(c){c.bc.close()},channel(n){const bc=new BroadcastChannel(n);const c={bc,on(a,b,f){bc.onmessage=e=>f({payload:e.data});return c},subscribe(f){setTimeout(()=>f("SUBSCRIBED"),20);return c},send(m){bc.postMessage(m.payload)}};return c}})};`;
const YT = `window.YT={Player:class{constructor(id,o){this.o=o;window.__p=this;this.f=document.createElement("iframe");document.getElementById(id).replaceWith(this.f);setTimeout(()=>{o.events.onReady({target:this});this.loadVideoById(o.videoId)},10)}
loadVideoById(v){this.v=v;(window.__v=window.__v||[]).push(v);this.f.srcdoc="<body style='margin:0;background:#123;color:#fff;font:7vw sans-serif;display:grid;place-content:center;text-align:center;height:100vh'>A letra da música<br>aparece aqui<small style='font-size:1vw'>"+v+"</small></body>";setTimeout(()=>{if((window.__ruins||[]).includes(v))this.o.events.onError({data:150});else this.s(1)},30)}
s(x){this.st=x;this.o.events.onStateChange({data:x})} playVideo(){if(this.st===2)this.s(1)} pauseVideo(){if(this.st===1)this.s(2)} getPlayerState(){return this.st} seekTo(x){(window.__sk=window.__sk||[]).push(x)} getDuration(){return 200} getCurrentTime(){return window.__t||10}}};setTimeout(()=>window.onYouTubeIframeAPIReady&&onYouTubeIframeAPIReady(),5);`;
(async () => {
  const srv = http.createServer((q, r) => { let p = decodeURI(q.url.split("?")[0]); if (p.endsWith("/")) p += "index.html"; fs.readFile(path.join(SITE, p), (e, b) => { if (e) { r.writeHead(404); return r.end(); } r.writeHead(200, { ETag: etag, "Content-Type": { ".html": "text/html", ".js": "text/javascript" }[path.extname(p)] || "application/octet-stream" }); r.end(b); }); }).listen(PORTA);
  const nav = await chromium.launch({ args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream", ...(process.env.VOZ ? ["--use-file-for-fake-audio-capture=" + process.env.VOZ] : [])] });
  const erros = []; let modo = "ok", buscas = 0; const pedidosLista = []; const URL0 = `http://127.0.0.1:${PORTA}/karaoke/`;
  const ctx = await nav.newContext({ deviceScaleFactor: 2, viewport: { width: 1280, height: 720 }, permissions: ["microphone"] });
  await ctx.route(/jsdelivr/, (r) => r.fulfill({ contentType: "text/javascript", body: SB }));
  await ctx.route(/cdnjs/, (r) => process.env.QRLIB ? r.fulfill({ contentType: "text/javascript", body: fs.readFileSync(process.env.QRLIB) }) : r.abort());
  await ctx.route(/youtube\.com\/iframe_api/, (r) => r.fulfill({ contentType: "text/javascript", body: YT }));
  await ctx.route(/karaoke-busca/, (r) => { const c = r.request().postDataJSON() || {}; if (c.lista) { pedidosLista.push(c.pagina); const n = c.pagina ? 60 : 0;
    return r.fulfill({ headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*" }, contentType: "application/json", body: JSON.stringify({ ok: true, ref: "@x", nome: "Cante Karaokê", proxima: n ? "" : "P2", videos: Array.from({ length: 60 }, (_, i) => ({ id: "L" + String(n + i).padStart(10, "0"), titulo: (n ? "" : ["Garota de Ipanema (Karaokê)", "Asa Branca (Karaokê)", "Aquarela (Karaokê)", "Trem das Onze (Karaokê)"][i]) || `Música ${n + i} (Karaokê)`, canal: "Cante Karaokê" })) }) }); }
    buscas++; r.fulfill({ status: modo === "ok" ? 200 : 429, headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*" }, contentType: "application/json",
    body: JSON.stringify(modo === "ok" ? { ok: true, videos: [{ id: "AAAAAAAAAAA", titulo: "Trem Bala karaokê", canal: "Canal A" }, { id: "BBBBBBBBBBB", titulo: "Trem Bala <img src=x onerror=window.__xss=1>", canal: "Canal B" }, { id: "DDDDDDDDDDD", titulo: "Ana Vilela _ Trem Bala _ Karaokê (música original)", canal: "Canal C" }] } : { ok: false, mensagem: "Acabaram as 100 buscas grátis de hoje no YouTube." }) }); });
  await ctx.route(/i\.ytimg\.com/, (r) => r.fulfill({ contentType: "image/svg+xml", body: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 9"><rect width="16" height="9" fill="#123"/><rect x="3" y="3" width="10" height="1" fill="#ffc93c"/><rect x="4" y="5" width="8" height="1" fill="#fff"/></svg>' }));
  // chave de liberação: o banco é imitado (as regras de verdade estão em testes/teste_sql.sql, "karaoke:")
  const donos = new Set(); let semRede = false;
  await ctx.route(/rpc\/kar_/, (q) => { if (semRede) return q.abort(); const b = q.request().postDataJSON(), conf = /conferir/.test(q.request().url());
    const certo = conf ? donos.has(b.p_token) : /BOAB.?OA22/i.test(b.p_codigo); if (certo) donos.add(b.p_token);
    q.fulfill({ headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*" }, contentType: "application/json", body: JSON.stringify(certo ? { ok: true } : { ok: false, mensagem: conf ? "" : "Esta chave já está em uso em outro aparelho. Peça outra à Nervia." }) }); });
  await ctx.route(/rpc\/kar_listas_ler/, (q) => q.fulfill({ headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*" }, contentType: "application/json", body: JSON.stringify([{ id: 1, ref: "@cante_karaoke", nome: "Cante Karaokê" }, { id: 2, ref: "PLabcdefghijkl", nome: "Os Melhores Karaokês" }]) }));
  await ctx.route(/rpc\/kar_buscar/, (q) => q.fulfill({ headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*" }, contentType: "application/json", body: JSON.stringify(/asa branca/i.test(q.request().postDataJSON().p_q) ? [{ id: "L0000000001", titulo: "Asa Branca (Karaokê)", canal: "Cante Karaokê" }] : []) }));
  const avisos = []; const pagina = async (w, h) => { const p = await ctx.newPage(); p.on("dialog", (d) => avisos.push(d.message())); p.on("pageerror", (e) => erros.push(e.message)); p.on("dialog", (d) => d.accept()); await p.setViewportSize({ width: w, height: h }); return p; };
  const tv = await pagina(1280, 720); await tv.goto(URL0); await tv.screenshot({ path: SAIDA + "/0-entrada.png" });
  await tv.click("#abrirTv"); await tv.waitForSelector("#aceite:not([hidden])"); ok(await tv.locator("#trava").isHidden() && await tv.locator("#aceite a[href='privacidade.html']").isVisible(), "antes de usar, pede o aceite da política de privacidade");
  await tv.setViewportSize({ width: 390, height: 760 }); ok(await tv.evaluate(() => document.documentElement.scrollWidth) <= 390, "aceite cabe no celular"); await tv.screenshot({ path: SAIDA + "/0-aceite-celular.png" }); await tv.setViewportSize({ width: 1280, height: 720 });
  await tv.click("#bAceito"); await tv.waitForSelector("#fChave:not([hidden])"); ok(await tv.locator("#tv").isHidden(), "sem chave a tela da TV não abre");
  { const h = await tv.getAttribute(".zap", "href"); ok(/^https:\/\/wa\.me\/5521966869374\?text=/.test(h) && /chave de liberação/.test(decodeURIComponent(h)) && await tv.locator("#qrZap svg").isVisible(), "sem chave: pede pelo WhatsApp da Nervia, com botão e QR code");
    await tv.screenshot({ path: SAIDA + "/0-chave.png" }); await tv.setViewportSize({ width: 390, height: 760 }); ok(await tv.locator("#pedir .zap").isVisible() && await tv.evaluate(() => document.documentElement.scrollWidth) <= 390, "pedido da chave cabe no celular"); await tv.screenshot({ path: SAIDA + "/0-chave-celular.png" }); await tv.setViewportSize({ width: 1280, height: 720 }); }
  await tv.fill("#chave", "NVK-RUIM-RUIM"); await tv.click("#bChave"); await tv.waitForSelector("text=em outro aparelho"); ok(await tv.locator("#tv").isHidden(), "chave de outro aparelho é recusada com o motivo");
  await tv.fill("#chave", "nvk-boab-oa22"); await tv.click("#bChave"); await tv.waitForSelector("#tv:not([hidden])"); ok(true, "chave certa libera o aparelho"); await tv.waitForTimeout(300);
  if (parte !== "app") {
  for (const [w, h, min] of [[1366, 640, 4], [1280, 580, 3], [820, 1180, 6], [390, 760, 3], [1280, 720, 4]]) { await tv.setViewportSize({ width: w, height: h }); await tv.click("#abasTv button:nth-child(1)"); await tv.click("#abasTv button:nth-child(2)"); await tv.waitForTimeout(150);
    const n = await tv.evaluate(() => { const c = document.getElementById("corpoTv").getBoundingClientRect(); return [...document.querySelectorAll("#corpoTv li")].filter((e) => { const r = e.getBoundingClientRect(); return r.top >= c.top - 1 && r.bottom <= Math.min(c.bottom, innerHeight) + 1; }).length; }); ok(n >= min, `Escolher no navegador ${w}x${h}: ${n} músicas à vista`); }
  await tv.click("#abasTv button:nth-child(1)");
  const sala = await tv.textContent("[data-sala]"); ok(/^[A-HJ-NP-Z2-9]{6}$/.test(sala), "TV abre com código da festa");
  if (process.env.QRLIB) ok(await tv.locator("#aEspera .qr svg").isVisible(), "QR code na tela");
  await tv.screenshot({ path: SAIDA + "/1-tv-espera.png" });
  const celular = async (nome) => { const p = await pagina(390, 844); await p.goto(URL0 + "#" + sala); await p.evaluate(() => localStorage.removeItem("karaoke-pid")); await p.evaluate(() => localStorage.removeItem("karaoke-nome")); await p.reload(); await p.fill("#nome", nome); await p.click("#fNome button"); return p; };
  const c1 = await celular("Marco"), c2 = await celular("Gorette");
  await c1.waitForSelector("text=Ligado na TV"); ok(true, "celular liga na TV");
  await c1.waitForTimeout(300); await c1.screenshot({ path: SAIDA + "/2-celular.png" });
  ok(await c1.locator("#corpoCel li").count() === await c1.locator("#corpoCel .orig").count(), "abre nas gravações originais"); await c1.click("text=/^Fábio Jr\\.$/ >> nth=0"); await c1.locator("li", { hasText: "Caça e Caçador" }).getByText("Cantar", { exact: true }).click();
  await tv.waitForSelector("#aChama:not([hidden])"); ok((await tv.textContent("#cNome")) === "Marco", "TV chama o cantor pelo nome");
  await tv.waitForFunction(() => window.__p?.st === 1); { const v = await tv.locator("#video").boundingBox(), n = await tv.locator("#aChama").boundingBox(); ok(v.width >= 200 && v.height >= 200 && n.y >= v.y + v.height - 1, "na espera o começo da música toca, com o nome embaixo do vídeo"); }
  await tv.screenshot({ path: SAIDA + "/3-tv-chamada.png" });
  { const n = buscas; await c2.fill("input[type=search]", "asa branca"); await c2.keyboard.press("Enter"); await c2.waitForSelector("text=Nas nossas listas"); ok(await c2.locator("#corpoCel li", { hasText: "Cante Karaokê" }).count() === 1 && buscas === n, "busca acha nas listas guardadas sem gastar busca do YouTube"); await c2.screenshot({ path: SAIDA + "/18-celular-busca.png" }); }
  await c2.fill("input[type=search]", "trem bala"); await c2.keyboard.press("Enter"); await c2.click("text=Procurar no YouTube"); await c2.waitForSelector("h3:text-is('No YouTube')");
  ok(/Canal C/.test(await c2.textContent("#corpoCel .doYoutube li:first-child")), "busca mostra a gravação original primeiro"); ok(!(await c2.evaluate(() => window.__xss)), "título estranho do YouTube não vira código"); await c2.screenshot({ path: SAIDA + "/4-celular-busca.png" });
  await tv.evaluate(() => { window.__ruins = ["AAAAAAAAAAA"]; });
  await c2.locator("li", { hasText: "Canal A" }).getByText("Cantar", { exact: true }).click(); await c2.waitForSelector("text=Você é o 1º");
  await c2.fill("input[type=search]", ""); await c2.fill("input[type=search]", "evidencias"); await c2.keyboard.press("Enter"); await c2.waitForSelector("text=Prontas para cantar"); ok(true, "busca acha no catálogo sem acento");
  await c2.locator("li", { hasText: "Evidências" }).first().getByText("Cantar", { exact: true }).click(); await tv.waitForSelector("#corpoTv li:nth-child(2)");
  ok(await c2.locator("#bMic").count() === 0, "microfone só aparece para quem canta"); await c1.bringToFront(); await c1.click("#bMic"); await c1.waitForSelector("#medidor"); await tv.waitForFunction(() => /microfone ligado/.test(document.getElementById("bMusica").textContent)); ok(true, "TV sabe que o microfone está ligado");
  await tv.click("#cJa"); await tv.waitForSelector("#video:not([hidden])"); await tv.waitForTimeout(300);
  ok((await tv.evaluate(() => __v.join())) === "hr2KKaY5cbE" && (await tv.evaluate(() => __sk.at(-1))) === 0, "toca o vídeo certo e volta ao começo para valer"); await tv.screenshot({ path: SAIDA + "/5-tv-cantando.png" });
  await c2.waitForSelector("#palma"); for (let i = 0; i < 12; i++) await c2.click("#palma"); await tv.waitForFunction(() => /12 palmas/.test(document.getElementById("bMusica").textContent)); ok(true, "palmas chegam na TV");
  ok(await c1.locator("#palma").count() === 0, "quem canta não aplaude a si mesmo");
  await c1.click("#agora >> text=Pausar"); await tv.waitForFunction(() => __p.st === 2); await c1.click("#agora >> text=Continuar"); await tv.waitForFunction(() => __p.st === 1); ok(true, "pausar e continuar pelo celular");
  await c2.click("#abasCel button:nth-child(2)"); await c1.click("#abasCel button:nth-child(2)");
  ok(await c1.getByText("Tirar", { exact: true }).count() === 0 && await c2.getByText("Tirar", { exact: true }).count() === 2, "cada um só tira as próprias músicas");
  await c2.screenshot({ path: SAIDA + "/6-celular-fila.png" });
  ok(await c1.locator(".estrelas").count() === 0, "quem canta não vota em si mesmo"); await c1.evaluate(() => mandar({ t: "estrelas", k: E.atual.k, pid, n: 5 }));
  await c2.click("[aria-label='4 estrelas']"); await c2.screenshot({ path: SAIDA + "/6b-celular-plateia.png" }); await c1.waitForFunction(() => /Ouvindo a sua voz/.test(document.getElementById("ouvindo").textContent)); await c1.screenshot({ path: SAIDA + "/6c-celular-microfone.png" });
  await tv.waitForFunction(() => T.voz.seg >= 5, null, { timeout: 25000 }); const vozTv = await tv.evaluate(() => T.voz.nota);
  await tv.evaluate(() => __p.s(0)); await tv.waitForSelector("#aNota:not([hidden])"); await tv.waitForTimeout(1500);
  ok(await tv.textContent("#nTipo") === "Nota da voz" && Math.abs(+(await tv.textContent("#nNum")) - vozTv) < 6, "nota vem da voz: " + await tv.textContent("#nNum")); ok(await tv.textContent("#nMedia") === "4,0" && /^1 voto/.test(await tv.textContent("#nVotos")), "nota da plateia: só o voto de quem assiste");
  await c2.click("[aria-label='5 estrelas']"); await tv.waitForFunction(() => document.getElementById("nMedia").textContent === "5,0"); ok(true, "a plateia muda o voto e a TV mostra na hora");
  await c1.waitForSelector("text=Plateia: ★ 5"); ok(await c1.evaluate(() => mic === null), "microfone desliga sozinho no fim"); await c1.screenshot({ path: SAIDA + "/6d-celular-nota.png" });
  const nota = +(await tv.textContent("#nNum")); ok(nota >= 75 && nota <= 100, "nota no final: " + nota); await tv.screenshot({ path: SAIDA + "/7-tv-nota.png" });
  await tv.waitForSelector("#aChama:not([hidden])", { timeout: 40000 }); ok((await tv.textContent("#cNome")) === "Gorette", "passa sozinho para o próximo");
  await tv.waitForFunction(() => __v.at(-1) === "BBBBBBBBBBB", null, { timeout: 40000 }); ok(true, "começa sozinho e troca de versão quando o vídeo não toca fora do YouTube");
  await tv.click("#abasTv button:nth-child(3)"); ok(/Marco/.test(await tv.textContent("#corpoTv")), "placar das notas"); ok(/★ 5/.test(await tv.textContent("#corpoTv")), "placar mostra as estrelas");
  await tv.reload(); ok((await tv.textContent("#abrirTv")) === "Continuar a festa", "recarregar não perde a festa"); await tv.click("#abrirTv"); await tv.waitForSelector("#aChama:not([hidden])");
  ok((await tv.textContent("[data-sala]")) === sala && /Trem Bala/.test(await tv.textContent("#cMusica")), "mesma sala e a música volta");
  await c2.waitForSelector("text=Subindo ao palco"); await c2.locator("li", { hasText: "Evidências" }).getByText("Tirar", { exact: true }).click(); await tv.waitForFunction(() => !document.querySelector("#corpoTv li")); ok(true, "tirar da fila pelo celular");
  await tv.click("#abasTv button:nth-child(2)"); await tv.fill("[aria-label='Quem vai cantar']", "Vovó"); await tv.locator("#corpoTv").getByText("Natal", { exact: true }).click(); await tv.locator("#corpoTv").getByText("Cantar", { exact: true }).first().click();
  ok(/Vovó/.test(await tv.textContent("#corpoTv")), "pedir pela própria TV");
  modo = "cota"; await c1.click("#abasCel button:nth-child(1)"); await c1.fill("input[type=search]", "xyz qualquer"); await c1.keyboard.press("Enter"); await c1.waitForSelector("text=Não achei nas nossas listas"); await c1.click("text=Procurar no YouTube"); await c1.waitForSelector("text=Acabaram as 100"); ok(true, "cota do YouTube acabada é explicada");
  const n = buscas; await c1.fill("input[type=search]", "https://youtu.be/CCCCCCCCCCC?si=x"); await c1.keyboard.press("Enter"); await c1.fill("[aria-label='Nome da música']", "Parabéns"); await c1.locator(".msg").getByText("Cantar", { exact: true }).click(); await c1.waitForSelector("text=/Você é o \\dº/"); ok(buscas === n, "link colado entra na fila sem gastar busca");
  await c1.click("[aria-label^='Guardar']").catch(() => {});
  for (const [p, w] of [[c1, 390], [c2, 390], [tv, 1280]]) ok(await p.evaluate(() => document.documentElement.scrollWidth) <= w, "sem rolagem lateral em " + w);
  await tv.setViewportSize({ width: 390, height: 844 }); ok(await tv.evaluate(() => document.documentElement.scrollWidth) <= 390, "TV aberta num celular não quebra"); await tv.screenshot({ path: SAIDA + "/8-tv-estreita.png" });
  ok(!erros.length, "sem erro na página " + erros.join(" | "));
  // listas e canais do YouTube
  { const n0 = buscas; await c1.fill("input[type=search]", ""); await c1.click("text=Listas do YouTube"); await c1.click("[aria-label='Abrir a lista Cante Karaokê']"); await c1.waitForSelector("text=Música 39 "); ok(await c1.locator("#corpoCel li").count() === 40, "abre a lista do canal em partes"); await c1.screenshot({ path: SAIDA + "/17-celular-lista.png" });
    await c1.click("text=Mostrar mais"); await c1.waitForSelector("text=Música 79 "); ok(pedidosLista.join() === ",P2", "Mostrar mais lê o resto da lista");
    await c1.fill("[aria-label='Procurar nesta lista']", "musica 119"); await c1.keyboard.press("Enter"); await c1.waitForFunction(() => document.querySelectorAll("#corpoCel li").length === 1); ok(true, "procura dentro da lista sem acento");
    await c1.click("[aria-label='Voltar às listas']"); await c1.fill("[aria-label='Música ou cantor']", "https://www.youtube.com/@outro_canal/videos"); await c1.keyboard.press("Enter"); await c1.waitForSelector("text=Música 39 "); ok(buscas === n0, "link de canal colado abre a lista, sem gastar busca"); }
  }
  if (parte !== "celular") {
  // app da TV: só o controle remoto (setas e OK), tela de 960x540 como numa TV 1080p
  const app = await pagina(960, 540); await app.route(/karaoke-nada/, (q) => q.abort());
  semRede = true; await app.goto(URL0 + "?app=1"); await app.waitForSelector("#tv:not([hidden])"); ok(true, "app abre direto na TV e aguenta a conferência sem rede"); semRede = false;
  await app.evaluate(() => { localStorage.removeItem("karaoke-tv"); }); await app.goto("about:blank"); await app.goto(URL0 + "?app=1"); await app.waitForSelector("#tv:not([hidden])"); await app.waitForTimeout(300);
  const tecla = (...ts) => app.evaluate((l) => l.map((t) => karaokeTecla(t)).at(-1), ts), foco = () => app.evaluate(() => document.activeElement.getAttribute("aria-label") || document.activeElement.textContent);
  const larg = () => app.evaluate(() => document.documentElement.scrollWidth <= innerWidth && document.documentElement.scrollHeight <= innerHeight + 1);
  ok(await larg(), "app cabe na tela sem rolagem"); await app.screenshot({ path: SAIDA + "/8-app-espera.png" });
  const ir = async (alvo, max = 30) => { const vistos = new Set(); // chega ao botão só com as setas, como uma pessoa faria
    for (let i = 0; i < max; i++) { const d = await app.evaluate((t) => { const e = [...document.querySelectorAll(document.querySelector(".tc") ? ".tc button" : "#tv button,#tv input")].find((x) => x.getClientRects().length && ((x.getAttribute("aria-label") || x.textContent) === t || x.id === t)); if (!e) return "sumiu"; if (e === document.activeElement) return "ok"; const a = document.activeElement.getBoundingClientRect(), b = e.getBoundingClientRect(); const dx = b.left - a.left, dy = b.top - a.top; const ops = [[Math.abs(dy) > 5 && document.querySelector(".tc") ? 1e4 : Math.abs(dy), dy > 0 ? "baixo" : "cima"], [Math.abs(dx) / 1.5, dx > 0 ? "direita" : "esquerda"]].sort((x, y) => y[0] - x[0]).map((x) => x[1]); return ops; }, alvo);
      if (d === "ok") return true; if (d === "sumiu") return false; const antes = await foco(), volta = vistos.has(antes); vistos.add(antes); await tecla(d[volta ? 1 : 0]); if (await foco() === antes) await tecla(d[volta ? 0 : 1]); } return false; };
  const digitar = async (t) => { for (const l of t) { if (!await ir(l === " " ? "Espaço" : "Letra " + l.toLowerCase())) { await app.screenshot({ path: SAIDA + "/erro.png" }); throw Error("não chega na tecla " + l + ", foco em " + await foco()); }; await tecla("ok"); } };
  const pronto = async () => { await ir("Pronto"); return tecla("ok"); }, aberto = () => app.locator(".tc").isVisible();
  ok(await ir("Escolher"), "setas chegam em Escolher"); await tecla("ok"); ok(await foco() === "Escolher", "o foco não se perde quando a tela é redesenhada");
  ok(await ir("Quem vai cantar") && (await tecla("ok")) === "" && await aberto(), "OK no campo abre o teclado da página, nunca o da TV"); ok(await app.evaluate(() => [...document.querySelectorAll("#tv input,#trava input")].every((c) => c.readOnly)), "campos só leitura: o teclado do sistema não abre");
  await digitar("vovó"); await app.screenshot({ path: SAIDA + "/9b-app-teclado.png" }); ok(await larg() && await app.evaluate(() => { const l = document.querySelector(".tc"); return l.scrollHeight <= l.clientHeight + 1 && l.getBoundingClientRect().left >= document.querySelector(".tela").getBoundingClientRect().right; }), "teclado cabe na tela e não cobre o vídeo"); await pronto(); ok(!await aberto() && (await foco()) === "Cantar", "Pronto fecha o teclado e vai para as músicas");
  await tecla("baixo", "baixo", "baixo"); await app.screenshot({ path: SAIDA + "/9-app-escolher.png" });
  ok(await ir("Cantar"), "setas chegam em Cantar"); await tecla("ok"); await app.waitForSelector("#aChama:not([hidden])"); ok((await app.textContent("#cNome")) === "Vovó", "pedido feito só com o controle");
  await app.screenshot({ path: SAIDA + "/10-app-chamada.png" });
  ok(await ir("cJa"), "setas chegam em Começar agora"); await tecla("ok"); await app.waitForSelector("#video:not([hidden])"); await app.waitForTimeout(300);
  const v = await app.locator("#video").boundingBox(); ok(v.width > 880 && v.height > 420, `cantando, o vídeo ocupa quase tudo (${Math.round(v.width)}x${Math.round(v.height)})`); ok(await larg(), "cantando cabe na tela"); await app.screenshot({ path: SAIDA + "/11-app-cantando.png" });
  await tecla("pausa"); ok(await app.evaluate(() => __p.st === 2), "tecla de pausa do controle"); await tecla("pausa");
  ok(await ir("Ponteiro") && (await tecla("ok")) === "ponteiro", "botão Ponteiro avisa o app"); ok(await ir("Fila e músicas"), "chega em Fila e músicas"); await tecla("ok"); ok(await app.locator("#abasTv").isVisible(), "fila abre durante a música"); await tecla("ok");
  await tecla("fundo"); ok(await app.evaluate(() => __p.st === 2), "sair do app pausa a música");
  // o teclado da TV prendia no nome (22 e 23/12/2026): agora é o da página
  const zerar = async () => { await app.evaluate(() => localStorage.removeItem("karaoke-tv")); await app.goto("about:blank"); await app.goto(URL0 + "?app=1"); await app.waitForSelector("#tv:not([hidden])"); await app.waitForTimeout(300); await ir("Escolher"); await tecla("ok"); };
  await zerar(); await ir("Quem vai cantar"); await tecla("ok"); await pronto(); ok(!await aberto(), "nome vazio: Pronto não prende no teclado");
  await ir("Quem vai cantar"); await tecla("ok"); await digitar("xx"); await ir("Cancelar"); await tecla("ok"); ok(!await aberto() && await app.inputValue("[aria-label='Quem vai cantar']") === "", "Cancelar sai sem gravar");
  await tecla("ok"); await digitar("tia anaa"); await ir("Apagar"); await tecla("ok"); await pronto(); await app.screenshot({ path: SAIDA + "/13-app-nome.png" }); await tecla("ok"); await app.waitForSelector("#aChama:not([hidden])"); ok((await app.textContent("#cNome")) === "Tia Ana", "nome antes da música, com maiúsculas e Apagar");
  await ir("Escolher"); await tecla("ok"); await ir("Quem vai cantar"); await tecla("ok"); await digitar("z"); ok(/^Z▏$/.test(await app.textContent(".tcv")), "outro cantor começa com o nome vazio"); await app.evaluate(() => cantar()); await app.waitForTimeout(300); ok(await aberto() && await app.locator(".tc").evaluate((e) => e.offsetWidth > 300 && e.contains(document.activeElement)), "a música começa e o teclado continua aberto"); await app.screenshot({ path: SAIDA + "/13b-app-teclado-cantando.png" });
  await ir("Tia Ana"); await tecla("ok"); ok(!await aberto() && await app.inputValue("[aria-label='Quem vai cantar']") === "Tia Ana" && (await foco()) === "Cantar", "nome já usado entra com um toque");
  await zerar(); await ir("Cantar"); await tecla("ok"); ok(await aberto(), "música sem nome: abre o teclado no nome");
  await digitar("zé"); await pronto(); await app.waitForSelector("#aChama:not([hidden])"); ok((await app.textContent("#cNome")) === "Zé", "a música escolhida entra sozinha depois do nome");
  await zerar(); await ir("Música ou cantor"); await tecla("ok"); await app.keyboard.type("evidencias"); await app.keyboard.press("Enter"); await app.waitForTimeout(500); ok(!await aberto() && (await foco()) === "Cantar" && /Evidências/.test(await app.textContent("#corpoTv li")), "busca (teclado de verdade) confirma e vai para o resultado");
  // música pedida pela TV: sem microfone vale a nota da sorte; qualquer celular pode assumir o microfone
  await zerar(); await ir("Quem vai cantar"); await tecla("ok"); await digitar("lia"); await pronto(); await tecla("ok"); await app.waitForSelector("#aChama:not([hidden])"); await app.screenshot({ path: SAIDA + "/10-app-chamada.png" });
  const c3 = await pagina(390, 844); await app.evaluate(() => localStorage.setItem("karaoke-nome", '"Bia"')); await c3.goto(URL0 + "#" + await app.evaluate(() => T.sala)); await c3.waitForSelector("text=Sou eu que vou cantar"); ok(true, "música pedida na TV: o celular pode ser o microfone");
  await app.bringToFront(); await ir("cJa"); await tecla("ok"); await app.waitForTimeout(400); await app.evaluate(() => { T.palmas = 12; __p.s(0); }); await app.waitForTimeout(1500); ok(/sorte/.test(await app.textContent("#nTipo")) && +(await app.textContent("#nNum")) >= 72, "sem microfone, nota da sorte"); ok(await larg(), "notas cabem na tela da TV");
  await c3.click("[aria-label='3 estrelas']"); await app.waitForFunction(() => document.getElementById("nMedia").textContent === "3,0"); await app.screenshot({ path: SAIDA + "/14-app-notas.png" });
  // listas pelo controle remoto
  { await zerar(); await ir("Listas do YouTube"); await tecla("ok"); await app.waitForSelector("[aria-label='Abrir a lista Cante Karaokê']"); await ir("Abrir a lista Cante Karaokê"); await tecla("ok"); await app.waitForSelector("text=Música 39 "); ok((await foco()) === "Cantar", "listas pelo controle remoto"); await app.screenshot({ path: SAIDA + "/18-app-lista.png" }); }
  // vídeo sem letra: troca de versão, some das listas e pode voltar
  await zerar(); await app.evaluate(() => entrarNaFila({ ...CATALOGO.find((c) => c.titulo === "Caça e Caçador"), k: uid(), nome: "Lia", pid: "tv" })); await ir("cJa"); await tecla("ok"); await app.waitForFunction(() => __v?.at(-1) === "hr2KKaY5cbE" && __p.st === 1);
  ok(await ir("Sem letra"), "controle chega em Sem letra"); await app.screenshot({ path: SAIDA + "/15-app-semletra.png" }); await tecla("ok"); await app.waitForFunction(() => __v.at(-1) === "9QIVYlYblbo"); ok(true, "Sem letra troca pela próxima versão");
  await c3.goto("about:blank"); await c3.goto(URL0 + "#" + await app.evaluate(() => T.sala)); await c3.waitForSelector("text=Cantando agora"); await c3.click("#agora >> text=Sem letra"); await app.waitForFunction(() => __v.at(-1) === "o_8VFfy6fXg"); ok(true, "Sem letra pelo celular");
  await app.evaluate(() => ouvirTv({ t: "semletra", k: T.atual.k, id: "9QIVYlYblbo" })); ok(await app.evaluate(() => tocando) === "o_8VFfy6fXg", "aviso atrasado de outro celular não troca de novo");
  await app.evaluate(() => semLetra()); ok(await app.evaluate(() => T.fase === "espera" && !T.hist.length), "sem outra versão, passa adiante sem dar nota");
  await c3.waitForSelector("text=O palco está livre"); await c3.click("text=/^Natal$/"); await c3.click("text=/^Fábio Jr\\.$/ >> nth=0"); ok(await c3.locator("li", { hasText: "Caça e Caçador" }).count() === 0 && await c3.locator("li", { hasText: "Alma Gêmea" }).count() === 1, "música toda marcada some da lista do celular"); await c3.screenshot({ path: SAIDA + "/16-celular-lista.png" });
  await app.click("#abasTv button:nth-child(3)"); await app.click("text=Mostrar de novo os vídeos"); ok(await app.evaluate(() => T.semLetra.length === 0 && !!comLetra(CATALOGO[0])), "marcados por engano voltam");
  // versão do app
  ok(avisos.filter((t) => /versão nova do NVKaraoke: [\d.]+/.test(t)).length === 1 && /Versão 1\.0/.test(await app.textContent("#versaoApp")), "app 1.0: a página avisa da versão nova uma vez por dia");
  await app.goto("about:blank"); await app.goto(URL0 + "?app=1&v=1.1"); await app.waitForSelector("#tv:not([hidden])"); await app.waitForTimeout(300); ok(/Versão 1\.1/.test(await app.textContent("#versaoApp")), "a tela mostra a versão do app"); await app.screenshot({ path: SAIDA + "/8-app-espera.png" });
  await ir("Notas"); await tecla("ok"); ok(await ir("Procurar atualização") && (await tecla("ok")) === "atualizar", "Procurar atualização chama o app"); await app.screenshot({ path: SAIDA + "/19-app-versao.png" });
  // Fire TV: arredondar, recortar ou esmaecer qualquer coisa em volta do vídeo deixa a imagem preta (23/12/2026)
  const ruins = await app.evaluate(() => { const r = [], tela = document.querySelector(".tela"), antes = tela.className;
    for (const c of ["tela", "tela previa"]) { tela.className = c;
      for (let e = document.getElementById("video"); e; e = e.parentElement) { const s = getComputedStyle(e); if (parseFloat(s.borderTopLeftRadius) || s.opacity !== "1" || s.transform !== "none" || s.filter !== "none" || s.clipPath !== "none" || (e !== document.body && e !== document.documentElement && s.overflow !== "visible")) r.push(e.id || e.className || e.tagName); } }
    tela.className = antes; return r; });
  ok(!ruins.length, "nada arredonda nem recorta o vídeo no app da TV " + ruins);
  // página nova no site: a TV recarrega ao voltar para o app, mas não no meio da música
  const voltar = () => app.evaluate(() => { window.__antiga = 1; document.dispatchEvent(new Event("visibilitychange")); }); etag = "b";
  await app.evaluate(() => { T.fase = "cantando"; }); await voltar(); await app.waitForTimeout(400); ok(await app.evaluate(() => window.__antiga === 1), "correção publicada não corta a música");
  await app.evaluate(() => { T.fase = "espera"; }); await voltar(); await app.waitForFunction(() => !window.__antiga && !document.getElementById("tv").hidden); ok(true, "ao voltar para o app, a tela se renova sozinha");
  await app.evaluate(() => localStorage.removeItem("karaoke-aceite")); await app.reload(); await app.waitForSelector("#aceite:not([hidden])"); await app.waitForTimeout(300);
  ok(await app.evaluate(() => { const r = document.querySelector("#qrPriv svg").getBoundingClientRect(); return r.width > 70 && document.documentElement.scrollHeight <= innerHeight && document.activeElement.id === "bAceito"; }), "app: aceite inteiro na tela, com QR code da política"); await app.screenshot({ path: SAIDA + "/12a-app-aceite.png" });
  await tecla("ok"); await app.waitForSelector("#tv:not([hidden])"); ok(true, "app: OK do controle aceita e abre");
  { const p = await pagina(390, 844); await p.goto(URL0 + "privacidade.html"); await p.evaluate(() => localStorage.setItem("karaoke-prova", "1")); const antes = await p.evaluate(() => JSON.stringify(Object.entries(localStorage))); ok(await p.evaluate(() => document.documentElement.scrollWidth) <= 390, "política cabe no celular"); await p.screenshot({ path: SAIDA + "/13-privacidade.png", fullPage: true });
    await p.click("#apagar"); ok(await p.evaluate(() => !Object.keys(localStorage).some((k) => k.startsWith("karaoke-"))), "botão apaga os dados do karaokê do aparelho"); await p.evaluate((a) => { for (const [k, v] of JSON.parse(a)) if (k !== "karaoke-prova") localStorage.setItem(k, v); }, antes); await p.close(); }
  donos.clear(); await app.reload(); await app.waitForSelector("#fChave:not([hidden])"); ok(true, "chave retirada trava o aparelho"); ok(await app.evaluate(() => { const r = document.querySelector("#qrZap svg").getBoundingClientRect(); return r.width > 90 && r.bottom <= innerHeight && document.documentElement.scrollHeight <= innerHeight && !document.querySelector(".zap").getClientRects().length; }), "app: QR code do WhatsApp inteiro na tela, sem botão que a TV não abre"); await app.screenshot({ path: SAIDA + "/12-app-chave.png" });
  await app.evaluate(() => document.getElementById("chave").focus()); await tecla("ok"); ok(await aberto(), "chave: OK abre o teclado"); await app.keyboard.type("nvk-boab-oa2"); await tecla("ok"); await app.keyboard.press("Backspace"); await app.keyboard.type("2"); await app.screenshot({ path: SAIDA + "/12b-app-chave-teclado.png" }); ok(await larg(), "teclado da chave cabe na tela"); await app.keyboard.press("Enter"); await app.waitForSelector("#tv:not([hidden])"); ok(true, "chave digitada na TV libera o aparelho");
  }
  await nav.close(); srv.close(); console.log(falhas ? falhas + " FALHA(S)" : "TUDO OK", SAIDA); process.exit(falhas ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
