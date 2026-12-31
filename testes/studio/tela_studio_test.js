// Teste de ponta a ponta do Nervia Studio (site/apps/studio/ e site/agendar/) com as TELAS reais e o BANCO real: Postgres
// com todas as migrações e uma ponte mínima no lugar do PostgREST (RLS, grants e funções std_* valem). Dados FICTÍCIOS.
// Uso: PGHOST=127.0.0.1 PGUSER=postgres PGPASSWORD=… SUPABASE_JS=<supabase.js umd> NODE_PATH=<pg> node testes/studio/tela_studio_test.js [pasta_prints]
const path = require("path"), fs = require("fs"), http = require("http"), os = require("os"), { execFileSync } = require("child_process");
const { chromium } = require("playwright");
const { Pool } = require("pg");
const RAIZ = path.resolve(__dirname, "..", ".."), SITE = path.join(RAIZ, "site");
const SAIDA = process.argv[2] || fs.mkdtempSync(path.join(os.tmpdir(), "studio-"));
const PORTA = 8867, DB = "teste_studio";
const ADMIN = "00000000-0000-0000-0000-0000000000a1", DONA = "00000000-0000-0000-0000-0000000000c1", OUTRA = "00000000-0000-0000-0000-0000000000c2";
const PGC = { host: process.env.PGHOST || "127.0.0.1", port: +(process.env.PGPORT || 5432), user: process.env.PGUSER || "postgres", password: process.env.PGPASSWORD };
const HOJE = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo" }).format(new Date());
const dias = (n, b = HOJE) => { const d = new Date(b + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
const SEG = dias(8 - (new Date(HOJE + "T12:00:00Z").getUTCDay() || 7));   // próxima segunda
const DIA = dias(1, SEG);                                                // terça da semana que vem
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
  await pool.query(`insert into auth.users (id, email) values ($1, 'marco@nervia.com.br'), ($2, 'dona@harmonia.com'), ($3, 'dona@outro.com')`, [ADMIN, DONA, OUTRA]);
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
  return { pg, erros, ctx };
}
const espera = (pg, s, t) => pg.waitForFunction(([s, t]) => (document.querySelector(s) || {}).textContent?.includes(t), [s, t], { timeout: 8000 }).then(() => true, () => false);
const aba = (pg, v) => pg.click(`.orelhas .aba[data-v="${v}"]`);

(async () => {
  const pool = await prepararBanco(), srv = servidor(pool); await new Promise(r => srv.listen(PORTA, "127.0.0.1", r));
  const browser = await chromium.launch(), U = `http://127.0.0.1:${PORTA}`, APP = U + "/apps/studio/", PUB = U + "/agendar/?s=harmonia-do-corpo";
  const todos = []; const nova = async (u, l) => { const p = await pagina(browser, u, l); p.pg.on("dialog", d => { p.dlg = d.message(); d.accept(); }); todos.push(p); return p; };
  try {
    const x = await nova(null, 390); await x.pg.goto(APP);
    ok(await espera(x.pg, "#entrar:not([hidden])", "Esqueci minha senha"), "sem sessão: tela de entrar");
    const sem = await nova(DONA); await sem.pg.goto(APP);
    ok(await espera(sem.pg, "#semAcesso:not([hidden])", "Nenhum studio liberado"), "login sem studio não vê nada");

    const a = await nova(ADMIN); await a.pg.goto(APP); await a.pg.waitForSelector("#app:not([hidden])");
    await aba(a.pg, "studios"); await a.pg.fill("#mEmail", "dona@harmonia.com"); await a.pg.click("#fMem button");
    ok(await espera(a.pg, "#membros", "dona@harmonia.com"), "equipe Nervia dá acesso à Harmonia");
    await a.pg.fill("#nNome", "Outro Studio"); await a.pg.fill("#nSlug", "outro-studio"); await a.pg.click("#fStu button");
    ok(await espera(a.pg, "#tela", "Quem usa: Outro Studio"), "cria outro studio");
    await a.pg.fill("#mEmail", "dona@outro.com"); await a.pg.click("#fMem button"); await espera(a.pg, "#membros", "dona@outro.com");
    ok(await a.pg.$eval("#selStudio", e => e.options.length) === 2, "a equipe Nervia escolhe entre os studios");

    await x.pg.goto(PUB); ok(await espera(x.pg, "#cx", "fechado no momento"), "link começa fechado");
    const d = await nova(DONA); await d.pg.goto(APP); await d.pg.waitForSelector("#app:not([hidden])");
    ok(await d.pg.isHidden("#selStudio") && !(await d.pg.$('[data-v="studios"]')) && await d.pg.textContent("#nomeStudio") === "Harmonia do Corpo", "a dona vê só o studio dela, sem a aba Studios");
    await aba(d.pg, "config"); await d.pg.fill("#cH1", "7 às xx"); await d.pg.click("#fConf .btn:not(.sec)");
    ok(await espera(d.pg, "#aviso", "não entendi"), "horário mal escrito avisa");
    await d.pg.fill("#cH1", "07:00-12:00, 14:00-20:00"); await d.pg.fill("#cEnd", "Rua Exemplo, 100"); await d.pg.check("#cAb"); await d.pg.click("#fConf .btn:not(.sec)");
    ok(await espera(d.pg, "#aviso", "Configuração salva") && await d.pg.inputValue("#cH1") === "07:00-12:00, 14:00-20:00", "configuração salva com pausa no meio do dia");

    await aba(d.pg, "agenda"); await d.pg.click('[aria-label="Próxima semana"]'); await d.pg.click(`.dias [data-dia="${DIA}"]`); await d.pg.waitForSelector(`.dias [data-dia="${DIA}"][aria-pressed=true]`);
    const marcar = async (al, sv, h, sem) => { await d.pg.click("[data-novo]"); if (al.novo) { await d.pg.selectOption("#hAl", "novo"); await d.pg.fill("#hNome", al.novo); await d.pg.fill("#hZap", "21 99999-0001"); } else await d.pg.selectOption("#hAl", { label: al.nome });
      await d.pg.selectOption("#hSv", { label: sv + " (60 min)" }); await d.pg.fill("#hHora", h); if (sem) await d.pg.selectOption("#hSem", sem); await d.pg.click("#dOk"); };
    await marcar({ novo: "Ana Souza" }, "Fisioterapia", "09:00", "4");
    ok(await espera(d.pg, "#aviso", "Marcado em 4 semanas") && await espera(d.pg, "#tela", "Ana Souza"), "marca aluno novo por 4 semanas");
    await marcar({ novo: "Beto <b>Lima" }, "Pilates solo", "09:30");
    ok(await espera(d.pg, "#aviso", "Horário marcado") && /encaixe/.test(d.dlg) && await espera(d.pg, "#tela", "Beto <b>Lima"), "horário ocupado pergunta e marca como encaixe; nome com sinais aparece como texto");
    ok((await pool.query("select count(*)::int n from std_alunos")).rows[0].n === 2, "a segunda tentativa não duplica o aluno");

    await x.pg.goto(PUB); await x.pg.waitForSelector("#f");
    const escolher = async (sv, dd) => { await x.pg.click(`#gS button:has-text("${sv}")`); await x.pg.click(`#gD [data-d="${dd}"]`); await x.pg.waitForFunction(() => document.querySelector("#gH button") || /Sem horário/.test(document.querySelector("#gH").textContent)); return x.pg.$$eval("#gH button", l => l.map(b => b.dataset.h)); };
    const hs = await escolher("Fisioterapia", DIA);
    ok(hs.includes("08:00") && !hs.includes("09:00") && !hs.includes("10:00") && hs.includes("11:00"), "página oferece só o que está livre");
    await x.pg.click('#gH [data-h="11:00"]'); await x.pg.fill("#n", "Carla Menezes"); await x.pg.fill("#z", "(21) 98888-0001"); await x.pg.check("#ac"); await x.pg.screenshot({ path: path.join(SAIDA, "agendar.png"), fullPage: true });
    await x.pg.click("#ok"); ok(await espera(x.pg, "#cx", "Pedido enviado") && (await x.pg.getAttribute("#cx a", "href")).startsWith("https://wa.me/55"), "pedido enviado pelo celular, com aviso ao studio");
    await x.pg.click("#dn"); ok(!(await escolher("Fisioterapia", DIA)).includes("11:00"), "horário pedido sai da página");
    ok(await x.pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "agendar: celular sem rolagem lateral");

    await aba(d.pg, "pedidos"); ok(await espera(d.pg, "#tela", "Carla Menezes") && await espera(d.pg, ".orelhas .n", "1"), "pedido aparece com o número na aba");
    await d.pg.click("[data-conf]"); await d.pg.waitForSelector("#msgZap");
    ok(/Carla! Seu horário no Harmonia do Corpo está confirmado: Fisioterapia, terça.*11:00.*Rua Exemplo/.test(await d.pg.textContent("#msgZap")), "confirmar mostra a mensagem pronta");
    await d.pg.click("[data-fechar]"); await aba(d.pg, "agenda"); ok(await espera(d.pg, "#tela", "Carla Menezes") && await espera(d.pg, "#tela", "pelo site"), "confirmado entra na agenda");
    await d.pg.screenshot({ path: path.join(SAIDA, "agenda.png"), fullPage: true });
    await d.pg.click('.lin:has-text("Carla") [data-abrir]'); await d.pg.fill("#rHora", "16:00"); await d.pg.click("#dOk");
    ok(await espera(d.pg, "#aviso", "Remarcado") && /16:00/.test(await d.pg.textContent('.lin:has-text("Carla")')), "remarca");
    await d.pg.click('.lin:has-text("Ana") [data-abrir]'); await d.pg.click("#dlg button:has-text('próximos')"); ok(await espera(d.pg, "#aviso", "4 atendimentos cancelados"), "cancela a repetição inteira");
    await aba(d.pg, "alunos"); await d.pg.fill("#busca", "cárla"); ok(await d.pg.$$eval("#listaAl .lin", l => l.length) === 1, "busca sem acento");
    await d.pg.click("#listaAl [data-aluno]"); ok(await espera(d.pg, "#aHist", "16:00"), "ficha mostra os próximos horários"); await d.pg.click("[data-fechar]");
    await d.pg.setViewportSize({ width: 390, height: 800 });
    for (const v of ["agenda", "pedidos", "alunos", "config"]) { await aba(d.pg, v); await d.pg.waitForTimeout(200); ok(await d.pg.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${v}: celular sem rolagem lateral`); if (v === "agenda") await d.pg.screenshot({ path: path.join(SAIDA, "agenda-celular.png"), fullPage: true }); }

    const o = await nova(OUTRA); await o.pg.goto(APP); await o.pg.waitForSelector("#app:not([hidden])"); await aba(o.pg, "alunos");
    ok(await o.pg.textContent("#nomeStudio") === "Outro Studio" && await espera(o.pg, "#listaAl", "Nenhum aluno ainda"), "outro studio não vê os alunos da Harmonia");
    for (const h of ["cartao", "manual"]) { const r = await o.pg.goto(`${APP}ajuda/${h}.html`); ok(r.ok(), "ajuda: " + h); }
    const er = todos.flatMap(p => p.erros); ok(!er.length, "sem erro de JavaScript " + er.join(" | "));
  } catch (e) { falhas++; console.log("FALHOU  " + e.stack); for (const [i, p] of todos.entries()) await p.pg.screenshot({ path: path.join(SAIDA, `erro-${i}.png`) }).catch(() => {}); }
  finally { await browser.close(); srv.close(); await pool.end(); }
  console.log(`${oks} ok, ${falhas} falha(s). Prints: ${SAIDA}`); process.exit(falhas ? 1 : 0);
})();
