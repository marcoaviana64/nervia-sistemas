// Teste de ponta a ponta do NVFidelidade (site/apps/fidelidade/ e site/fidelidade/) com as TELAS reais e o BANCO real: Postgres
// com todas as migrações e uma ponte mínima no lugar do PostgREST (RLS, grants e funções fid_* valem). Dados FICTÍCIOS.
// Uso: PGHOST=127.0.0.1 PGUSER=postgres PGPASSWORD=… SUPABASE_JS=<supabase.js umd> NODE_PATH=<pg, qrcode-generator, jsqr, @zxing/library>
//      node testes/fidelidade/tela_fidelidade_test.js [pasta_prints]
const path = require("path"), fs = require("fs"), http = require("http"), os = require("os"), { execFileSync } = require("child_process");
const { chromium } = require("playwright");
const { Pool } = require("pg");
const RAIZ = path.resolve(__dirname, "..", ".."), SITE = path.join(RAIZ, "site");
const SAIDA = process.argv[2] || fs.mkdtempSync(path.join(os.tmpdir(), "fidelidade-"));
const PORTA = +(process.env.PORTA || 8871), DB = "teste_fidelidade_" + PORTA;
const ADMIN = "00000000-0000-0000-0000-0000000000a1", GESTORA = "00000000-0000-0000-0000-0000000000c1", OUTRA = "00000000-0000-0000-0000-0000000000c2", VEND = "00000000-0000-0000-0000-0000000000c3";
const PGC = { host: process.env.PGHOST || "127.0.0.1", port: +(process.env.PGPORT || 5432), user: process.env.PGUSER || "postgres", password: process.env.PGPASSWORD };
let falhas = 0, oks = 0;
const ok = (c, nome) => { if (c) { oks++; console.log("ok  " + nome); } else { falhas++; console.log("FALHOU  " + nome); } };

async function prepararBanco() {
  const adm = new Pool({ ...PGC, database: "postgres" });
  await adm.query(`drop database if exists ${DB}`); await adm.query(`create database ${DB}`); await adm.end();
  const migs = fs.readdirSync(path.join(RAIZ, "supabase", "migrations")).filter(f => f.endsWith(".sql")).sort();
  const sql = fs.readFileSync(path.join(RAIZ, "testes", "stubs_supabase.sql"), "utf8") + "\n" +
    migs.map(f => fs.readFileSync(path.join(RAIZ, "supabase", "migrations", f), "utf8").split("\n").filter(x => !x.startsWith("create extension")).join("\n")).join("\n");
  const tmp = path.join(SAIDA, "_migracoes.sql"); fs.writeFileSync(tmp, sql);
  execFileSync("psql", ["-h", PGC.host, "-p", String(PGC.port), "-U", PGC.user, "-d", DB, "-v", "ON_ERROR_STOP=1", "-q", "-f", tmp],
    { env: { ...process.env, PGPASSWORD: PGC.password }, stdio: ["ignore", "ignore", "pipe"] }); fs.unlinkSync(tmp);
  const pool = new Pool({ ...PGC, database: DB });
  await pool.query(`insert into auth.users (id, email) values ($1, 'marco@nervia.com.br'), ($2, 'gestora@linum.com'), ($3, 'dona@outro.com'), ($4, 'vendedora@linum.com')`, [ADMIN, GESTORA, OUTRA, VEND]);
  await pool.query(`update perfis set admin = true where user_id = $1`, [ADMIN]);
  return pool;
}

// ---------------------------------------------------------------- ponte: PostgREST + Storage mínimos
const ID = /^[a-z_][a-z0-9_]*$/;
function servidor(pool) {
  const tipos = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".svg": "image/svg+xml" };
  async function comoUsuario(sub, fn) {
    const c = await pool.connect();
    try {
      await c.query("begin"); await c.query(sub ? "set local role authenticated" : "set local role anon");
      await c.query("select set_config('request.jwt.claim.sub', $1, true)", [sub || ""]);
      const r = await fn(c); await c.query("commit"); return r;
    } catch (e) { await c.query("rollback").catch(() => {}); throw e; } finally { c.release(); }
  }
  return http.createServer(async (req, res) => {
    const corpo = await new Promise(r => { const p = []; req.on("data", d => p.push(d)); req.on("end", () => r(Buffer.concat(p))); });
    const url = new URL(req.url, "http://x");
    const json = (st, o) => { res.writeHead(st, { "content-type": "application/json", "access-control-allow-origin": "*" }); res.end(o === undefined ? "" : JSON.stringify(o)); };
    try {
      let sub = null; try { sub = JSON.parse(Buffer.from((req.headers.authorization || "").split(" ")[1].split(".")[1], "base64url")).sub; } catch {}
      if (url.pathname.startsWith("/rest/v1/rpc/")) {
        const fn = url.pathname.slice(13); if (!ID.test(fn)) return json(404, { message: "função" });
        const args = corpo.length ? JSON.parse(corpo) : {};
        const meta = (await pool.query(`select p.proargnames as nomes, array(select format_type(t, null) from unnest(p.proargtypes) t) as tipos, format_type(p.prorettype, null) as ret, p.proretset as conj
          from pg_proc p where p.proname = $1 and p.pronamespace = 'public'::regnamespace`, [fn])).rows[0];
        if (!meta) return json(404, { message: "Could not find the function " + fn });
        const vals = [], partes = [];
        (meta.nomes || []).slice(0, meta.tipos.length).forEach((n, i) => {
          if (!(n in args)) return;
          const t = meta.tipos[i]; vals.push(t === "jsonb" ? JSON.stringify(args[n]) : (args[n] === "" || args[n] === null) && t !== "text" ? null : args[n]);
          partes.push(`${n} => $${vals.length}::${t}`);
        });
        const chamada = `public.${fn}(${partes.join(", ")})`;
        const q = meta.conj ? `select coalesce(jsonb_agg(to_jsonb(t)), '[]') as r from ${chamada} t`
          : meta.ret === "void" ? `select ${chamada} is null as r` : `select to_jsonb(${chamada}) as r`;
        const r = await comoUsuario(sub, c => c.query(q, vals));
        return meta.ret === "void" ? json(204) : json(200, r.rows[0].r);
      }
      if (url.pathname.startsWith("/rest/v1/")) {
        const tab = url.pathname.slice(9); if (!ID.test(tab)) return json(404, { message: "tabela" });
        if (req.method !== "GET" && req.method !== "HEAD") return json(405, { message: "a ponte do teste só lê tabelas" });
        const cols = (url.searchParams.get("select") || "*").split(",").map(s => s.trim()).filter(Boolean);
        if (!cols.every(c => c === "*" || ID.test(c))) return json(400, { message: "select" });
        const where = [], vals = [];
        for (const [k, v] of url.searchParams) {
          if (["select", "order", "limit", "offset"].includes(k)) continue;
          if (!ID.test(k)) return json(400, { message: "filtro " + k });
          if (v === "is.null") { where.push(`${k} is null`); continue; }
          const [, op, val] = v.match(/^(eq|neq|gte|lt)\.(.*)$/) || []; if (!op) return json(400, { message: "filtro " + k });
          vals.push(val); where.push(`${k} ${{ eq: "=", neq: "<>", gte: ">=", lt: "<" }[op]} $${vals.length}`);
        }
        const ord = (url.searchParams.get("order") || "").split(",").filter(Boolean).map(o => { const [c, d] = o.split("."); if (!ID.test(c)) throw new Error("order"); return `${c} ${d === "desc" ? "desc" : "asc"}`; });
        const q = `select coalesce(json_agg(t), '[]') as r from (select ${cols.join(", ")} from public.${tab}${where.length ? " where " + where.join(" and ") : ""}` +
          `${ord.length ? " order by " + ord.join(", ") : ""} limit ${parseInt(url.searchParams.get("limit") || 1000)} offset ${parseInt(url.searchParams.get("offset") || 0)}) t`;
        if (req.method === "HEAD") {   // contagem (select com head: true, count: exact)
          const n = (await comoUsuario(sub, c => c.query(`select count(*)::int n from public.${tab}${where.length ? " where " + where.join(" and ") : ""}`, vals))).rows[0].n;
          res.writeHead(200, { "content-range": "*/" + n, "access-control-expose-headers": "content-range" }); return res.end();
        }
        const r = await comoUsuario(sub, c => c.query(q, vals));
        return json(200, r.rows[0].r);
      }
      if (url.pathname === "/config.js") { res.writeHead(200, { "content-type": "text/javascript" }); return res.end(`window.NERVIA_CONFIG={SUPABASE_URL:"http://127.0.0.1:${PORTA}",SUPABASE_ANON_KEY:"anon"};`); }
      let f = path.join(SITE, path.normalize(url.pathname)); if (!f.startsWith(SITE)) return json(403, {});
      if (fs.existsSync(f) && fs.statSync(f).isDirectory()) f = path.join(f, "index.html");
      if (!fs.existsSync(f)) { res.writeHead(404); return res.end("nao achado"); }
      res.writeHead(200, { "content-type": tipos[path.extname(f)] || "application/octet-stream" }); res.end(fs.readFileSync(f));
    } catch (e) { json(400, { code: e.code || "", message: e.message, details: e.detail || null, hint: e.hint || null }); }
  });
}

// ---------------------------------------------------------------- tela
function token(uid) {
  const b = o => Buffer.from(JSON.stringify(o)).toString("base64url");
  return b({ alg: "HS256", typ: "JWT" }) + "." + b({ sub: uid, role: "authenticated", aud: "authenticated", exp: Math.floor(Date.now() / 1000) + 3600 }) + ".x";
}
async function pagina(browser, uid, largura = 1300) {
  const ctx = await browser.newContext({ viewport: { width: largura, height: 900 }, acceptDownloads: true });
  if (uid) {
    const s = { access_token: token(uid), refresh_token: "x", token_type: "bearer", expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, user: { id: uid, aud: "authenticated", role: "authenticated" } };
    await ctx.addInitScript(`localStorage.setItem('sb-127-auth-token', ${JSON.stringify(JSON.stringify(s))});`);
  }
  await ctx.addInitScript("window.__abertos = []; window.open = u => { window.__abertos.push(u); return null; }; window.alert = m => { window.__alerta = m; };");
  const pg = await ctx.newPage(), erros = [];
  pg.on("pageerror", e => erros.push(String(e)));
  if (process.env.SUPABASE_JS) await pg.route("**/supabase-js@*/**", r => r.fulfill({ path: process.env.SUPABASE_JS, contentType: "text/javascript" }));
  await pg.route("**/qrcode-generator/**", r => r.fulfill({ path: require.resolve("qrcode-generator"), contentType: "text/javascript" }));
  await pg.route("**/@zxing/library@*/**", r => r.fulfill({ path: require.resolve("@zxing/library/umd/index.min.js"), contentType: "text/javascript" }));
  return { pg, erros, ctx };
}
const espera = (pg, s, t) => pg.waitForFunction(([s, t]) => (document.querySelector(s) || {}).textContent?.includes(t), [s, t], { timeout: 8000 }).then(() => true, () => false);
const aba = (pg, v) => pg.click(`.orelhas .aba[data-v="${v}"]`);

// lê o QR desenhado na página, de verdade
async function lerQr(pg, sel) {
  await pg.waitForSelector(sel + " svg"); if (!(await pg.evaluate(() => !!window.jsQR))) await pg.addScriptTag({ path: require.resolve("jsqr") });
  return pg.evaluate(async sel => { const svg = document.querySelector(sel + " svg"), i = new Image(); i.src = "data:image/svg+xml," + encodeURIComponent(new XMLSerializer().serializeToString(svg)); await i.decode(); const c = document.createElement("canvas"); c.width = c.height = 480; const x = c.getContext("2d"); x.fillStyle = "#fff"; x.fillRect(0, 0, 480, 480); x.drawImage(i, 0, 0, 480, 480);
    const d = x.getImageData(0, 0, 480, 480), r = window.jsQR(d.data, 480, 480); return { texto: r && r.data, cinza: Array.from({ length: 480 * 480 }, (_, k) => d.data[k * 4]) }; }, sel);
}
const larg = pg => pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth);

(async () => {
  const pool = await prepararBanco(), srv = servidor(pool); await new Promise(r => srv.listen(PORTA, "127.0.0.1", r));
  let browser = await chromium.launch(); const U = `http://127.0.0.1:${PORTA}`, APP = U + "/apps/fidelidade/", PUB = U + "/fidelidade/?e=linum";
  const todos = []; const nova = async (u, l, b = browser) => { const p = await pagina(b, u, l); p.pg.on("dialog", d => { p.dlg = d.message(); p.nega ? d.dismiss() : d.accept(); }); todos.push(p); return p; };
  const foto = (p, n) => p.pg.screenshot({ path: path.join(SAIDA, n + ".png"), fullPage: true });
  try {
    const c = await nova(null, 390); await c.pg.goto(APP); ok(await espera(c.pg, "#entrar:not([hidden])", "Esqueci minha senha"), "sem sessão: tela de entrar");
    await c.pg.goto(PUB); ok(await espera(c.pg, "#tela", "ainda não está aberto"), "Linum nasce com o cadastro fechado");
    const a = await nova(ADMIN); await a.pg.goto(APP); await a.pg.waitForSelector("#app:not([hidden])"); await aba(a.pg, "empresas"); await a.pg.waitForSelector("#membros"); await espera(a.pg, "#membros", "Nenhum login");
    for (const [m, p] of [["gestora@linum.com", "gestor"], ["vendedora@linum.com", "atendente"]]) { await a.pg.fill("#mEmail", m); await a.pg.selectOption("#mPapel", p); await a.pg.click("#fMem button"); ok(await espera(a.pg, "#membros", m), "equipe Nervia dá acesso: " + p); }
    await a.pg.fill("#nNome", "Outra Loja"); await a.pg.fill("#nSlug", "outra-loja"); await a.pg.click("#fEmp button"); ok(await espera(a.pg, "#tela", "Quem usa: Outra Loja"), "cria outra empresa");
    await a.pg.fill("#mEmail", "dona@outro.com"); await a.pg.selectOption("#mPapel", "gestor"); await a.pg.click("#fMem button"); await espera(a.pg, "#membros", "dona@outro.com");

    // gestora define as regras
    const g = await nova(GESTORA); await g.pg.goto(APP); await g.pg.waitForSelector("#app:not([hidden])");
    ok(await g.pg.isHidden("#selEmp") && !(await g.pg.$('[data-v="empresas"]')) && await g.pg.textContent("#nomeEmp") === "LINUM", "a gestora vê só a empresa dela");
    await aba(g.pg, "config"); await g.pg.waitForSelector("#fConf"); ok(await g.pg.inputValue("#cBv") === "20" && /100 pontos/.test(await g.pg.textContent("#cPprEx")), "começa com 20 pontos de boas-vindas e mostra um exemplo");
    await g.pg.check("#cAb"); await g.pg.click("#fConf .btn:not(.sec)"); ok(await espera(g.pg, "#aviso", "pelo menos um desconto"), "não abre sem desconto cadastrado");
    await g.pg.fill("#cPpr", "0,5"); ok(/50 pontos/.test(await g.pg.textContent("#cPprEx")), "exemplo muda ao digitar");
    for (const [p, t, d, m] of [["100", "percentual", "7,5", ""], ["400", "valor", "80,00", "300,00"]]) { await g.pg.click('[data-faixa=""]'); await g.pg.fill("#xP", p); await g.pg.selectOption("#xT", t); await g.pg.fill("#xD", d); if (m) await g.pg.fill("#xM", m); await g.pg.click("#dOk"); await espera(g.pg, "#tela", p + " pontos: "); }
    ok(await g.pg.inputValue("#cPpr") === "0,5" && await g.pg.isChecked("#cAb") && /100 pontos: 7,5% de desconto/.test(await g.pg.textContent("#tela")) && /R\$\s80,00 de desconto/.test(await g.pg.textContent("#tela")), "cadastrar desconto não perde o que estava sendo mudado");
    const png = Buffer.from(await g.pg.evaluate(() => { const k = document.createElement("canvas"); k.width = 1600; k.height = 500; const x = k.getContext("2d"); x.fillStyle = "#223"; x.font = "bold 300px serif"; x.fillText("LINUM", 200, 350); return k.toDataURL("image/png").split(",")[1]; }), "base64");
    await g.pg.setInputFiles("#cLogo", { name: "logo.png", mimeType: "image/png", buffer: png }); await g.pg.waitForSelector("#cLogoV img"); await g.pg.fill("#cCor", "#7a5c3e"); await g.pg.fill("#cZap", "21 98888-7777"); await g.pg.fill("#cVal", "12"); await g.pg.fill("#cReg", "Não vale para <b>promoção");
    await g.pg.click("#fConf .btn:not(.sec)"); ok(await espera(g.pg, "#aviso", "Configuração salva") && await g.pg.isChecked("#cAb"), "configuração salva e cadastro aberto"); await foto(g, "config");
    await aba(g.pg, "qr"); ok((await lerQr(g.pg, ".qq")).texto === PUB, "QR code da loja leva ao cadastro"); await foto(g, "qr");
    await g.pg.evaluate(() => { window.print = () => { window.__imp = true; }; }); await g.pg.click('[data-imp="cartaz"]'); await g.pg.waitForFunction(() => window.__imp); const pdf = await g.pg.pdf({ format: "A4", printBackground: true }); fs.writeFileSync(path.join(SAIDA, "cartaz.pdf"), pdf);
    ok((pdf.toString("latin1").match(/\/Type\s*\/Page[^s]/g) || []).length === 1, "cartaz em uma folha A4");
    const [dl] = await Promise.all([g.pg.waitForEvent("download"), g.pg.click("[data-baixar]")]); ok(/qr-fidelidade-linum\.png/.test(dl.suggestedFilename()), "baixa o QR code em imagem");

    // vendedora com a tela aberta; cliente se cadastra no próprio celular
    const v = await nova(VEND, 390); await v.pg.goto(APP); await v.pg.waitForSelector("#app:not([hidden])"); ok(await v.pg.$$eval(".orelhas .aba", l => l.length) === 2, "a atendente só tem Atender e QR code");
    await c.pg.goto(PUB); await c.pg.reload(); await c.pg.waitForSelector("#f"); ok(/20/.test(await c.pg.textContent(".ganha")) && /100 pontos: 7,5% de desconto/.test(await c.pg.textContent(".regras")) && /Não vale para <b>promoção/.test(await c.pg.textContent(".regras")), "cadastro mostra os pontos e as regras"); await foto(c, "cadastro");
    ok(await larg(c.pg), "cadastro: celular sem rolagem lateral");
    await c.pg.fill("#n", "Ana <i>Souza"); await c.pg.fill("#z", "(21) 99999-0001"); await c.pg.selectOption("#d", "29"); await c.pg.selectOption("#m", "2"); await c.pg.check("#ac"); await c.pg.click("#ok");
    ok(await espera(c.pg, "#pts", "20") && await espera(c.pg, ".cartao", "Ana <i>Souza") && /Faltam 80 pontos/.test(await c.pg.textContent("#tela")), "cliente cadastrada com 20 pontos"); await foto(c, "cartao"); ok(await larg(c.pg), "cartão: celular sem rolagem lateral");
    const qr = await lerQr(c.pg, "#qr"); ok(/\/apps\/fidelidade\/#cartao\/[A-Z2-9]{8}$/.test(qr.texto), "QR do cartão pode ser lido");
    await v.pg.waitForSelector('#recentes [data-cli]', { timeout: 15000 }); ok(/Ana <i>Souza/.test(await v.pg.textContent("#recentes")), "a cadastrada aparece sozinha na tela da vendedora");
    await v.pg.click("#recentes [data-cli]"); await v.pg.waitForSelector("#fCompra"); await v.pg.fill("#aVal", "259,90"); ok(/Cobrar\s*R\$\s259,90/.test(await v.pg.textContent("#conta")) && /\+129 pontos/.test(await v.pg.textContent("#conta")) && await v.pg.$$eval(".op.nao", l => l.length) === 2, "compra: mostra a cobrar e os pontos; descontos ainda travados");
    await foto(v, "atender"); ok(await larg(v.pg), "atender: celular sem rolagem lateral");
    await v.pg.route("**/rpc/fid_compra", async r => { await r.fetch(); await r.abort(); }, { times: 1 });   // grava, mas a resposta se perde
    await v.pg.click("#bLancar"); ok(await espera(v.pg, "#cMsg", "não duplica"), "falha de rede avisa"); await v.pg.click("#bLancar");
    ok(await espera(v.pg, ".feito", "149 pontos") && (await pool.query("select count(*)::int n from fid_compras")).rows[0].n === 1, "tentar de novo não lança duas vezes"); await foto(v, "feito");
    await c.pg.reload(); ok(await espera(c.pg, "#pts", "149") && /Você já tem 7,5% de desconto/.test(await c.pg.textContent("#tela")), "o cartão da cliente mostra os pontos e o desconto liberado");
    await v.pg.click("[data-voltar]"); await v.pg.fill("#busca", "aná"); await v.pg.click("#achados [data-cli]"); await v.pg.waitForSelector("#fCompra"); await v.pg.fill("#aVal", "133,33"); await v.pg.check('[name=fx]:not([value=""])'); await v.pg.fill("#aDoc", "V-10");
    ok(/Cobrar\s*R\$\s123,33/.test(await v.pg.textContent("#conta")) && /Fica com\s*110 pontos/.test(await v.pg.textContent("#conta")), "desconto de 7,5% com a conta na tela"); await foto(v, "atender-desconto");
    await v.pg.click("#bLancar"); ok(await espera(v.pg, ".feito", "123,33") && await espera(v.pg, ".feito", "110 pontos"), "compra com desconto: o servidor confere a mesma conta");
    await v.pg.click("[data-cli]"); await v.pg.waitForSelector("[data-cancelar]"); ok(/venda V-10/.test(await v.pg.textContent("#tela")), "compra aparece no cartão"); await v.pg.click("[data-cancelar] >> nth=0"); await v.pg.fill("#kMot", "cliente devolveu"); await v.pg.click("#dOk"); ok(await espera(v.pg, "#aviso", "Saldo: 149 pontos"), "cancelar devolve os pontos");
    ok(!(await v.pg.$("[data-ajustar]")), "atendente não ajusta pontos"); const href = await v.pg.getAttribute('a[href*="wa.me"]', "href"); ok(decodeURIComponent(href).includes("/fidelidade/?e=linum#"), "envia o cartão por WhatsApp");

    // mesmo número em outro aparelho; link do cartão em outro aparelho
    const c2 = await nova(null, 360); await c2.pg.goto(PUB); await c2.pg.waitForSelector("#f"); await c2.pg.fill("#n", "Ana"); await c2.pg.fill("#z", "21999990001"); await c2.pg.check("#ac"); await c2.pg.click("#ok"); ok(await espera(c2.pg, "#tela", "Você já tem um cartão") && !/149/.test(await c2.pg.textContent("#tela")), "WhatsApp já cadastrado não abre o cartão alheio");
    await c2.pg.goto(decodeURIComponent(href).match(/http\S+#\w+/)[0]); await c2.pg.reload(); ok(await espera(c2.pg, "#pts", "149"), "link enviado abre o cartão");
    await c2.pg.goto(PUB); await c2.pg.reload(); ok(await espera(c2.pg, "#pts", "149"), "ler o QR da loja de novo abre o cartão guardado");
    await c2.pg.uncheck("#nv").catch(() => {}); await c2.pg.check("#nv"); await c2.pg.waitForTimeout(400); ok((await pool.query("select novidades from fid_clientes")).rows[0].novidades, "cliente liga as novidades pelo cartão");

    // câmera de verdade (vídeo com o QR do cartão)
    const Y = Buffer.alloc(640 * 480, 255); for (let y = 0; y < 480; y++) for (let x = 0; x < 480; x++) Y[y * 640 + x + 80] = qr.cinza[y * 480 + x]; const quadro = Buffer.concat([Buffer.from("FRAME\n"), Y, Buffer.alloc(640 * 480 / 2, 128)]), y4m = path.join(SAIDA, "_cam.y4m"); fs.writeFileSync(y4m, Buffer.concat([Buffer.from("YUV4MPEG2 W640 H480 F10:1 Ip A1:1 C420\n"), quadro, quadro]));
    const b2 = await chromium.launch({ args: ["--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream", "--use-file-for-fake-video-capture=" + y4m] }), s = await nova(VEND, 390, b2); await s.pg.goto(APP); await s.pg.waitForSelector("#app:not([hidden])"); await s.pg.click("[data-scan]");
    ok(await espera(s.pg, "#fCompra", "Ana <i>Souza"), "câmera lê o QR e abre o cartão"); ok(await s.pg.isHidden("#scan"), "a câmera fecha depois de ler"); await s.pg.goto(U + "/versoes.js"); await s.pg.goto(qr.texto); ok(await espera(s.pg, "#fCompra", "Ana <i>Souza"), "câmera do próprio celular também abre o cartão"); ok(!s.erros.length, "câmera: sem erro de JavaScript " + s.erros); todos.pop(); await b2.close(); fs.unlinkSync(y4m);

    // gestora: clientes, ajuste, resumo, CSV, nível
    await aba(g.pg, "clientes"); ok(await espera(g.pg, "#lista", "1 compra, R$") && await espera(g.pg, "#lista", "aniversário 29/2"), "lista de clientes"); await g.pg.click('[data-filtro="sumidos"]'); ok(await espera(g.pg, "#lista", "0 clientes"), "filtro dos sumidos"); await g.pg.click('[data-filtro="todos"]'); await espera(g.pg, "#lista", "Ana"); await foto(g, "clientes");
    const [d2] = await Promise.all([g.pg.waitForEvent("download"), g.pg.click("[data-csv]")]); const txt = fs.readFileSync(await d2.path(), "utf8"); ok(/Ana <i>Souza;\(21\) 99999-0001;29\/2;149;1;259,9/.test(txt) && /gerado pela Nervia/.test(txt), "CSV dos clientes");
    await g.pg.click("#lista [data-cli]"); await g.pg.waitForSelector("[data-ajustar]"); await g.pg.click("[data-ajustar]"); await g.pg.fill("#jP", "351"); await g.pg.fill("#jM", "acerto fictício"); await g.pg.click("#dOk"); ok(await espera(g.pg, "#aviso", "Saldo: 500 pontos"), "gestora ajusta pontos");
    await g.pg.fill("#aVal", "200"); ok(await g.pg.$eval("[data-fx] >> nth=1", e => e.classList.contains("nao")), "compra mínima trava o desconto em R$"); await g.pg.fill("#aVal", "300"); ok(!(await g.pg.$eval("[data-fx] >> nth=1", e => e.classList.contains("nao"))), "a partir do mínimo, libera"); await foto(g, "atender-computador");
    await aba(g.pg, "resumo"); ok(await espera(g.pg, ".kpis", "259,90") && /vendedora@linum|vendedora/.test(await g.pg.textContent(".tbl")), "resumo do mês"); await foto(g, "resumo");
    await aba(g.pg, "config"); await g.pg.waitForSelector("#fConf"); await g.pg.selectOption("#cGas", "0"); g.nega = true; await aba(g.pg, "atender"); ok(/não foram salvas/.test(g.dlg) && await g.pg.$("#fConf"), "sair sem salvar pergunta antes"); g.nega = false; await g.pg.click("#fConf .btn:not(.sec)"); await espera(g.pg, "#aviso", "Configuração salva");
    await aba(g.pg, "atender"); await g.pg.waitForSelector("#recentes [data-cli]"); await g.pg.click("#recentes [data-cli]"); await g.pg.waitForSelector("#fCompra"); await g.pg.fill("#aVal", "400"); ok(/Cobrar\s*R\$\s320,00/.test(await g.pg.textContent("#conta")) && /Fica com\s*660 pontos/.test(await g.pg.textContent("#conta")), "por nível: maior desconto já marcado, sem gastar pontos");
    await g.pg.click("#bLancar"); ok(await espera(g.pg, ".feito", "660 pontos"), "por nível: lançado");
    await g.pg.setViewportSize({ width: 390, height: 800 }); for (const x of ["atender", "qr", "clientes", "resumo", "config"]) { await aba(g.pg, x); await g.pg.waitForTimeout(350); ok(await larg(g.pg), x + ": celular sem rolagem lateral"); if (x === "config") await foto(g, "config-celular"); }

    const o = await nova(OUTRA); await o.pg.goto(APP); await o.pg.waitForSelector("#app:not([hidden])"); await aba(o.pg, "clientes"); ok(await espera(o.pg, "#lista", "0 clientes"), "outra empresa não vê os clientes da Linum"); await o.pg.goto(U + "/versoes.js"); await o.pg.goto(qr.texto); ok(await espera(o.pg, "#aviso", "não é das suas empresas"), "cartão da Linum não abre em outra empresa");
    await g.pg.click('.orelhas [data-v="atender"]'); await g.pg.waitForSelector("#recentes [data-cli]"); await g.pg.click("#recentes [data-cli]"); await g.pg.click("[data-mais-op]"); await g.pg.click("[data-excluir]"); ok(await espera(g.pg, "#aviso", "Dados do cliente excluídos"), "exclui os dados da cliente");
    await c.pg.reload(); ok(await espera(c.pg, "#tela", "Este link não abre mais"), "o cartão excluído para de abrir");
    for (const h of ["cartao", "manual"]) { const r = await c.pg.goto(`${APP}ajuda/${h}.html`); await c.pg.waitForTimeout(200); ok(r.ok() && await larg(c.pg), "ajuda: " + h); }
    const er = todos.flatMap(p => p.erros); ok(!er.length, "sem erro de JavaScript " + er.join(" | "));
  } catch (e) { falhas++; console.log("FALHOU  " + e.stack); for (const [i, p] of todos.entries()) await p.pg.screenshot({ path: path.join(SAIDA, `erro-${i}.png`) }).catch(() => {}); }
  finally { await browser.close(); srv.close(); await pool.end(); }
  console.log(`${oks} ok, ${falhas} falha(s). Prints: ${SAIDA}`); process.exit(falhas ? 1 : 0);
})();
