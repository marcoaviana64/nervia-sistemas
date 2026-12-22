// Painel de chaves do NVKaraoke (site/karaoke/chaves.html) com o Supabase imitado. Uso: node testes/karaoke/tela_chaves_test.js [pasta]
const path = require("path"), { chromium } = require("playwright");
let falhas = 0; const ok = (c, n) => { console.log((c ? "ok  " : "FALHOU  ") + n); if (!c) falhas++; };
const SB = `window.ks=[{id:1,codigo:"NVK-TKQ7-M2PA",nome:"Fire TV da sala",em_uso:true,aparelho:"Mozilla/5.0 (Linux; Android 11; AFTKM Build/RS8) Chrome/120",criada_em:"2026-12-22T20:00:00Z",ultimo_uso:"2026-12-22T21:00:00Z",valida_ate:null,motivo:null}];
window.supabase={createClient:()=>({auth:{getSession:async()=>({data:{session:window.s||null}}),signInWithPassword:async()=>{window.s={};return{}},signOut:async()=>{window.s=null}},
rpc:async(f,p)=>{if(f==="kar_chaves_ler")return{data:[...ks]};if(f==="kar_chave_criar"){ks.unshift({id:2,codigo:"NVK-XW3R-9HJC",nome:p.p_nome,em_uso:false,criada_em:"2026-12-22T22:00:00Z",valida_ate:p.p_valida_ate,motivo:null});return{data:{id:2,codigo:"NVK-XW3R-9HJC"}}}
const k=ks.find(x=>x.id===p.p_id);if(p.p_acao==="bloquear"){k.bloqueada_em="x";k.motivo="Esta chave foi bloqueada."}if(p.p_acao==="liberar")k.em_uso=false;return{}}})};`;
(async () => {
  const nav = await chromium.launch(), p = await nav.newPage({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 }), erros = [];
  p.on("pageerror", (e) => erros.push(e.message)); p.on("dialog", (d) => d.accept());
  await p.route("**/*", (r) => { const u = new URL(r.request().url()); return /jsdelivr/.test(u.host) ? r.fulfill({ contentType: "text/javascript", body: SB }) : r.fulfill({ path: path.resolve(__dirname, "../../site") + u.pathname }); });
  await p.goto("http://nervia.teste/karaoke/chaves.html"); await p.waitForSelector("#entrar:not([hidden])"); ok(await p.locator("#painel").isHidden(), "sem login não mostra chaves");
  await p.fill("#em", "a@b.com"); await p.fill("#se", "x"); await p.click("#entrar button.p"); await p.waitForSelector("#painel:not([hidden])"); ok(/Fire TV/.test(await p.textContent("li .sit")), "mostra o aparelho em uso");
  await p.fill("#nome", "Casa da <b>avó</b>"); await p.fill("#ate", "2027-01-31"); await p.click("#nova button"); await p.waitForSelector("text=NVK-XW3R-9HJC"); ok(/<b>avó/.test(await p.textContent("#lista")) && /31\/01\/2027/.test(await p.textContent("#lista")), "cria chave com validade");
  await p.evaluate(() => { window.open = (u) => { window.__zap = decodeURIComponent(u); }; }); await p.locator("li", { hasText: "avó" }).getByText("Enviar no WhatsApp").click();
  const zap = await p.evaluate(() => __zap); ok(/NVK-XW3R-9HJC/.test(zap) && /nvkaraoke\.apk/.test(zap) && /\/karaoke,/.test(zap), "mensagem explica o app e o navegador");
  await p.screenshot({ path: (process.argv[2] || "/tmp") + "/chaves.png", fullPage: true });
  ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "cabe no celular");
  await p.click("text=Liberar para outro aparelho"); await p.waitForSelector("text=Feito."); ok(await p.locator("text=Ainda não usada").count() === 2, "libera para outro aparelho");
  await p.locator("li", { hasText: "sala" }).getByText("Bloquear", { exact: true }).click(); await p.waitForSelector("text=Bloqueada"); ok(true, "bloqueia");
  ok(!erros.length, "sem erro na página " + erros.join()); await nav.close(); console.log(falhas ? falhas + " FALHA(S)" : "TUDO OK"); process.exit(falhas ? 1 : 0);
})();
