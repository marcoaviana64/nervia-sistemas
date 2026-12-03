// Teste de ponta a ponta da TurboLiga (site/corrida/) com a TELA real e o BANCO real: Postgres com a migração cor_ e uma
// ponte mínima no lugar do PostgREST (este arquivo), que roda cada /rest/v1/rpc/<função> como o papel "anon", com o IP
// em request.headers — as regras (grants, limites, conferência do trajeto) valem de verdade.
// O carro anda sozinho pelo piloto automático da própria página (?auto=<habilidade>), em tempo real (~2 min por corrida).
//
// Precisa de: Postgres por TCP (PGHOST/PGPORT/PGUSER/PGPASSWORD), o pacote "pg" (NODE_PATH) e o three.min.js r128 local
// quando o cdnjs não responde (THREEJS=caminho). Chromium com WebGL por software (swiftshader).
// Uso: PGHOST=127.0.0.1 PGUSER=postgres PGPASSWORD=… NODE_PATH=… THREEJS=… node testes/corrida/tela_corrida_test.js [pasta_prints]
const path = require("path"), fs = require("fs"), http = require("http"), os = require("os"), { execFileSync } = require("child_process");
const { chromium, devices } = require("playwright");
const { Pool } = require("pg");
const RAIZ = path.resolve(__dirname, "..", ".."), SITE = path.join(RAIZ, "site");
const SAIDA = process.argv[2] || fs.mkdtempSync(path.join(os.tmpdir(), "corrida-"));
const PORTA = 8851, DB = "teste_corrida", ORIGEM = `http://127.0.0.1:${PORTA}`;
const PGC = { host: process.env.PGHOST || "127.0.0.1", port: +(process.env.PGPORT || 5432), user: process.env.PGUSER || "postgres", password: process.env.PGPASSWORD };

let falhas = 0, oks = 0;
const ok = (c, nome) => { if (c) { oks++; console.log("ok  " + nome); } else { falhas++; console.log("FALHOU  " + nome); } };

async function prepararBanco() {
  const adm = new Pool({ ...PGC, database: "postgres" });
  await adm.query(`drop database if exists ${DB}`); await adm.query(`create database ${DB}`); await adm.end();
  const migs = fs.readdirSync(path.join(RAIZ, "supabase", "migrations")).filter(f => /_corrida(_\w+)?\.sql$/.test(f)).sort();
  const sql = fs.readFileSync(path.join(RAIZ, "testes", "stubs_supabase.sql"), "utf8")
    + "\ncreate table public.auditoria (id bigint generated always as identity, user_id uuid, email text, nome text, papel text, acao text, cnpj text, detalhes jsonb, ip text, navegador text, criado_em timestamptz default now());\n" + migs.map(m => fs.readFileSync(path.join(RAIZ, "supabase", "migrations", m), "utf8")).join("\n");
  const tmp = path.join(SAIDA, "_mig.sql"); fs.writeFileSync(tmp, sql);
  execFileSync("psql", ["-h", PGC.host, "-p", String(PGC.port), "-U", PGC.user, "-d", DB, "-v", "ON_ERROR_STOP=1", "-q", "-f", tmp],
    { env: { ...process.env, PGPASSWORD: PGC.password }, stdio: ["ignore", "ignore", "pipe"] });
  fs.unlinkSync(tmp);
  return new Pool({ ...PGC, database: DB });
}

// ponte: /rest/v1/rpc/<fn> → select public.fn(arg => $n::tipo) como anon; o resto = arquivos de site/
function servidor(pool) {
  const assin = {};
  const args = async fn => {
    if (!assin[fn]) {
      const r = await pool.query(`select p.proargnames n, array(select format_type(t, null) from unnest(p.proargtypes) t) t
                                    from pg_proc p where p.proname = $1 and p.pronamespace = 'public'::regnamespace`, [fn]);
      if (!r.rows.length || !/^cor_/.test(fn)) return null;
      assin[fn] = r.rows[0];
    }
    return assin[fn];
  };
  const tipos = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css", ".png": "image/png", ".svg": "image/svg+xml" };
  return http.createServer(async (req, res) => {
    const u = new URL(req.url, ORIGEM);
    const m = u.pathname.match(/^\/rest\/v1\/rpc\/(\w+)$/);
    if (m && req.method === "POST") {
      let corpo = ""; for await (const c of req) corpo += c;
      const a = await args(m[1]);
      if (!a) { res.writeHead(404, { "content-type": "application/json" }); return res.end(JSON.stringify({ message: "função não existe" })); }
      if (req.headers.apikey !== "chave-teste") { res.writeHead(401); return res.end(); }
      const dado = corpo ? JSON.parse(corpo) : {}, vals = [], partes = [];
      (a.n || []).forEach((nome, i) => { if (!(nome in dado)) return; const v = dado[nome];
        vals.push(v === null ? null : typeof v === "object" ? JSON.stringify(v) : String(v)); partes.push(`${nome} => $${vals.length}::${a.t[i]}`); });
      const cli = await pool.connect();
      try {
        await cli.query("begin");
        await cli.query("select set_config('request.headers', $1, true)", [JSON.stringify({ "cf-connecting-ip": req.headers["x-teste-ip"] || "10.0.0.1" })]);
        await cli.query("set local role anon");
        const r = await cli.query(`select to_jsonb(public.${m[1]}(${partes.join(", ")})) r`, vals);
        await cli.query("commit");
        res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify(r.rows[0].r));
      } catch (e) {
        await cli.query("rollback").catch(() => {});
        res.writeHead(400, { "content-type": "application/json" }); res.end(JSON.stringify({ message: e.message }));
      } finally { cli.release(); }
      return;
    }
    if (u.pathname === "/config.js") { res.writeHead(200, { "content-type": "text/javascript" });
      return res.end(`window.NERVIA_CONFIG={SUPABASE_URL:${JSON.stringify(ORIGEM)},SUPABASE_ANON_KEY:"chave-teste"};`); }
    let f = path.join(SITE, decodeURIComponent(u.pathname)); if (f.endsWith("/")) f += "index.html";
    if (!f.startsWith(SITE) || !fs.existsSync(f) || u.pathname === "/acesso.js") { res.writeHead(404); return res.end(); }
    res.writeHead(200, { "content-type": tipos[path.extname(f)] || "application/octet-stream" }); fs.createReadStream(f).pipe(res);
  });
}

async function pagina(nav, opcoes, ip) {
  const ctx = await nav.newContext(opcoes);
  if (ip) await ctx.setExtraHTTPHeaders({ "x-teste-ip": ip });
  if (process.env.THREEJS) await ctx.route(/three\.min\.js/, r => r.fulfill({ path: process.env.THREEJS, contentType: "text/javascript" }));
  const pg = await ctx.newPage(); const erros = [];
  pg.on("pageerror", e => erros.push(String(e))); pg.on("dialog", d => { const t = pg._resposta; pg._resposta = undefined; t === false ? d.dismiss() : d.accept(t); });
  pg._erros = erros; return pg;
}
const texto = (pg, sel) => pg.locator(sel).innerText().catch(() => "");
async function correr(pg, nome) {
  try { await pg.waitForFunction(() => { const t = document.getElementById("fT"); return t && !/Enviando/.test(t.textContent); }, null, { timeout: 600000 }); }
  catch (e) { await pg.screenshot({ path: path.join(SAIDA, nome + "-erro.png") });
    console.log("estado:", await pg.evaluate(() => JSON.stringify({ ov: document.getElementById("ovp").innerText.slice(0, 300), oculto: document.getElementById("ov").hidden,
      now: document.getElementById("hNow").textContent, lap: document.getElementById("hLap").textContent, spd: document.getElementById("hSpd").textContent })), pg._erros);
    throw e; }
  await pg.screenshot({ path: path.join(SAIDA, nome + ".png") });
  return { titulo: await texto(pg, "#fT"), info: await texto(pg, "#fP") };
}

(async () => {
  const pool = await prepararBanco();
  const srv = servidor(pool); await new Promise(r => srv.listen(PORTA, "127.0.0.1", r));
  const nav = await chromium.launch({ args: ["--use-gl=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"] });
  try {
    // ---------- 1. computador: ranking vazio, apelido, corrida contra o robô de treino
    const pc = await pagina(nav, { viewport: { width: 1280, height: 900 } }, "10.0.0.1");
    await pc.goto(ORIGEM + "/corrida/?auto=0.995");
    await pc.waitForSelector("#enter");
    await pc.waitForFunction(() => /Seja o primeiro/.test(document.getElementById("rkT").textContent));
    ok(true, "ranking vazio pede o primeiro tempo");
    ok(await pc.locator("#apIn").count() === 1 && await pc.locator("#apSen").count() === 1 && await pc.locator("#lbEntrar").count() === 1,
      "sem card: a entrada da pista pede apelido e senha (criar ou entrar no card)");
    await pc.waitForFunction(() => [...document.querySelectorAll("#gSel option")].some(o => o.value === "robo"));
    ok(true, "robô de treino aparece entre os fantasmas");
    await pc.fill("#apIn", "ab"); await pc.fill("#apSen", "senha1"); await pc.click("#enter");
    await pc.waitForSelector("#lbErro:not([hidden])");
    ok(/3 a 18/.test(await texto(pc, "#lbErro")), "apelido curto: o erro do servidor aparece na tela");
    await pc.fill("#apIn", "Marco Teste"); await pc.fill("#apSen", "12"); await pc.click("#enter");
    await pc.waitForFunction(() => /de 4 a 60/.test(document.getElementById("lbErro").textContent));
    ok(true, "senha curta do card recusada");
    await pc.fill("#apSen", "senha1"); await pc.selectOption("#gSel", "robo"); await pc.click("#enter");
    const r1 = await correr(pc, "1-pc-fim");
    ok(/\+100 XP/.test(await texto(pc, "#fX")) && /nível 1, 100\/300/.test(await texto(pc, "#fX")), "card: experiência calculada pelo servidor (" + await texto(pc, "#fX") + ")");
    ok(/Recorde da pista/.test(r1.titulo) && /1º no geral/.test(r1.info) && /de 1/.test(r1.info), "1ª corrida gravada: recorde da pista, 1º de 1 (" + r1.titulo + ")");
    await pc.waitForFunction(() => /Marco Teste/.test(document.getElementById("rkT").textContent));
    ok(/1º no geral/.test(await texto(pc, "#rkPos")), "posição do jogador aparece acima do ranking");
    ok(/Marco Teste/.test(await texto(pc, "#euInfo")), "apelido mostrado na página");
    const banco1 = await pool.query("select j.apelido, c.disp, c.volta, c.total, jsonb_array_length(f.pontos) n from cor_corridas c join cor_jogadores j on j.id = c.jogador_id left join cor_fantasmas f on f.jogador_id = j.id");
    ok(banco1.rows.length === 1 && banco1.rows[0].disp === "pc" && +banco1.rows[0].volta > 30 && banco1.rows[0].total && banco1.rows[0].n > 300,
      "no banco: corrida do computador com volta, total e fantasma (" + JSON.stringify(banco1.rows[0]) + ")");
    const tok = await pc.evaluate(() => JSON.parse(localStorage.getItem("turboliga-jogador")));
    ok(tok && /^[0-9a-f]{64}$/.test(tok.token) && (await pool.query("select count(*) n from cor_sessoes where token_hash = $1", [tok.token])).rows[0].n === "0",
      "token só no navegador (o banco guarda o hash)");

    // ---------- 2. grupo com senha
    await pc.click("#gCriar"); await pc.fill("#gfN", "Turma Teste"); await pc.fill("#gfS", "abcd1"); await pc.click("#gForm [type=submit]");
    await pc.waitForFunction(() => /criado/.test(document.getElementById("gForm").textContent));
    const codigo = (await texto(pc, "#gForm")).match(/TL-[A-Z2-9]{4}/)[0];
    ok(!!codigo, "grupo criado com código " + codigo);
    await pc.waitForFunction(() => /Grupo: Turma Teste/.test(document.getElementById("rkG").textContent) && /Marco Teste/.test(document.getElementById("rkT").textContent));
    ok(/1 membro/.test(await texto(pc, "#gInfo")), "ranking do grupo aberto, com 1 membro");

    // ---------- 3. celular: outro jogador, apelido repetido recusado, entra no grupo, corre
    const cel = await pagina(nav, { ...devices["Pixel 7"], deviceScaleFactor: 1 }, "10.0.0.2");
    await cel.goto(ORIGEM + "/corrida/?auto=0.99"); await cel.waitForSelector("#enter");
    ok(await cel.evaluate(() => [...document.querySelectorAll("#rkD button")].find(b => b.classList.contains("on")).dataset.d) === "cel", "celular abre o ranking do celular");
    await cel.waitForFunction(() => /Seja o primeiro/.test(document.getElementById("rkT").textContent));
    ok(true, "ranking do celular separado (vazio com o tempo do computador gravado)");
    await cel.click("#gEntrar");
    await cel.fill("#gfC", codigo.toLowerCase()); await cel.fill("#gfS", "errada"); await cel.click("#gForm [type=submit]");
    await cel.waitForFunction(() => /crie o seu card/.test(document.getElementById("gfM").textContent));
    ok(true, "grupo pede o card antes");
    await cel.fill("#rAp", "marco teste"); await cel.fill("#rSen", "abcd"); await cel.fill("#rN", "Cel Piloto"); await cel.click("#rOk");
    await cel.waitForFunction(() => /já está em uso/.test(document.getElementById("rMsg").textContent));
    ok(true, "Meu card: apelido repetido recusado");
    await cel.fill("#rAp", "Celular Teste"); await cel.click("#rOk");
    await cel.waitForFunction(() => /Card criado/.test(document.getElementById("rMsg").textContent));
    ok(/Meu card/.test(await cel.locator("#grid .card.sel").innerText()) && /Cel Piloto/.test(await cel.locator("#grid .card.sel").innerText()), "Meu card criado pelo formulário, escolhido no álbum");
    await cel.click("#gForm [type=submit]");
    await cel.waitForFunction(() => /Senha errada/.test(document.getElementById("gfM").textContent));
    ok(true, "senha errada não entra no grupo");
    await cel.fill("#gfS", "abcd1"); await cel.click("#gForm [type=submit]");
    await cel.waitForFunction(() => /Grupo: Turma Teste/.test(document.getElementById("rkG").textContent) && /2 membros/.test(document.getElementById("gInfo").textContent));
    ok(true, "entrou no grupo com a senha certa (código em minúsculas)");
    await cel.reload(); await cel.waitForSelector("#enter");
    await cel.waitForFunction(() => /seu card/.test(document.getElementById("ovp").textContent));
    ok(await cel.locator("#apIn").count() === 0 && /Celular Teste/.test(await texto(cel, "#ovp")), "depois de recarregar, continua no card (sem pedir de novo)");
    await cel.click("#enter");
    const r2 = await correr(cel, "2-cel-fim");
    ok(/Recorde da pista/.test(r2.titulo) && /1º no geral \(de 1\)/.test(r2.info) && /1º em Turma Teste \(de 1\)/.test(r2.info), "celular: 1º no geral do celular e no grupo (ranking do grupo também separado por aparelho) (" + r2.info.replace(/\n/g, " ") + ")");

    // ---------- 4. computador: 2º jogador corre contra o fantasma do recordista
    const pc2 = await pagina(nav, { viewport: { width: 1280, height: 900 } }, "10.0.0.3");
    await pc2.goto(ORIGEM + "/corrida/?auto=0.97"); await pc2.waitForSelector("#enter");
    await pc2.waitForSelector("#rkT [data-gh]");
    ok(/Marco Teste/.test(await texto(pc2, "#rkT")) && /recorde/.test(await texto(pc2, "#rkT")), "outro visitante vê o ranking geral do computador");
    await pc2.click("#rkT [data-gh]"); await pc2.waitForSelector("#enter");
    ok(/Marco Teste/.test(await pc2.locator("#gSel option:checked").innerText()), "Correr contra: fantasma do recordista escolhido");
    await pc2.fill("#apIn", "Segundo PC"); await pc2.fill("#apSen", "abcd2"); await pc2.click("#enter");
    await pc2.waitForFunction(() => /vs Marco Teste/.test(document.getElementById("hDl").textContent), null, { timeout: 60000 });
    ok(true, "fantasma do recordista baixado e na pista (placar 'vs Marco Teste')");
    const r3 = await correr(pc2, "3-pc2-fim");
    ok(/2º/.test(r3.titulo) && /de 2/.test(r3.info), "2º jogador mais lento fica em 2º de 2 (" + r3.titulo + ")");
    await pc2.waitForFunction(() => document.querySelectorAll("#rkT tr").length === 2);
    const linhas = await pc2.locator("#rkT tr").allInnerTexts();
    ok(/Marco Teste/.test(linhas[0]) && /Segundo PC/.test(linhas[1]) && /\+\d/.test(linhas[1]), "ranking em ordem, com a diferença para o recorde");
    await pc2.waitForFunction(() => /SEGUNDO PC|Segundo PC/.test(document.getElementById("hBoard").textContent) && /Marco Teste/.test(document.getElementById("hBoard").textContent), null, { timeout: 15000 });
    ok(true, "placar da pista atualizado com os dois jogadores");

    // ---------- 5. trocar o apelido; o mesmo navegador sem apelido no servidor
    pc._resposta = "Marco T."; await pc.click("#euTroca");
    await pc.waitForFunction(() => /Marco T\./.test(document.getElementById("euInfo").textContent));
    ok((await pool.query("select count(*) n from cor_jogadores where apelido = 'Marco T.'")).rows[0].n === "1", "trocar o apelido grava no servidor");

    // ---------- 6. outro aparelho: entrar no card com apelido e senha; treino; sair
    const pc3 = await pagina(nav, { viewport: { width: 1280, height: 900 } }, "10.0.0.4");
    await pc3.goto(ORIGEM + "/corrida/"); await pc3.waitForSelector("#lbEntrar");
    await pc3.fill("#apIn", "Marco T."); await pc3.fill("#apSen", "errada"); await pc3.click("#lbEntrar");
    await pc3.waitForFunction(() => /Apelido ou senha errados/.test(document.getElementById("lbErro").textContent));
    ok(true, "outro aparelho: senha errada não entra no card");
    await pc3.fill("#apSen", "senha1"); await pc3.click("#lbEntrar");
    await pc3.waitForFunction(() => /seu card/.test(document.getElementById("ovp").textContent) && /Marco T\./.test(document.getElementById("euInfo").textContent));
    const meu3 = await pc3.locator("#grid .card.sel").innerText();
    ok(/Meu card/.test(meu3) && /100\/300 XP/.test(meu3), "outro aparelho: entrou no mesmo card, com a mesma experiência (" + meu3.replace(/\n/g, " ") + ")");
    await pc3.waitForFunction(() => /1º no geral/.test(document.getElementById("rkPos").textContent) && /Turma Teste/.test(document.getElementById("rkG").textContent));
    ok(true, "outro aparelho: posição no ranking e os grupos do card");
    await pc3.click('#grid .card[data-id="b3"]');
    await pc3.waitForSelector("#lbMeu");
    ok(/Treino/.test(await texto(pc3, "#ovp")) && /não/.test(await texto(pc3, "#selTxt")), "carta do álbum = treino, avisado que não vai para o ranking");
    await pc3.click("#lbMeu"); await pc3.waitForFunction(() => /seu card/.test(document.getElementById("ovp").textContent));
    ok(true, "Correr com o meu card volta para o card registrado");
    await pc3.click("#euSair"); await pc3.waitForSelector("#lbEntrar");
    ok(await pc3.evaluate(() => localStorage.getItem("turboliga-jogador")) === null
      && (await pool.query("select count(*) n from cor_sessoes s join cor_jogadores j on j.id = s.jogador_id where j.apelido = 'Marco T.'")).rows[0].n === "1",
      "sair deste aparelho: a sessão sai do servidor; o outro aparelho continua");

    // ---------- 7. card antigo sem senha: criar a senha
    await pool.query("update cor_jogadores set senha_hash = null, senha_sal = null where apelido = 'Celular Teste'");
    await cel.reload(); await cel.waitForFunction(() => /ainda não tem senha/.test(document.getElementById("euInfo").textContent));
    cel._resposta = "nova-cel"; await cel.click("#euSenha");
    await cel.waitForFunction(() => !/ainda não tem senha/.test(document.getElementById("euInfo").textContent));
    ok((await pool.query("select senha_hash is not null s from cor_jogadores where apelido = 'Celular Teste'")).rows[0].s, "card antigo cria a senha pela página");

    // ---------- 8. ver a senha digitada; senha do grupo para quem criou; administração (card admin)
    await pc3.fill("#apSen", "visivel1");
    ok(await pc3.locator("#apSen").getAttribute("type") === "password", "campo de senha começa escondido");
    await pc3.click("#apSen ~ .olhoB");
    ok(await pc3.locator("#apSen").getAttribute("type") === "text" && await pc3.inputValue("#apSen") === "visivel1", "👁 mostra a senha digitada");
    await pc3.click("#apSen ~ .olhoB");
    ok(await pc3.locator("#apSen").getAttribute("type") === "password", "👁 de novo esconde a senha");
    await pc.reload(); await pc.waitForFunction(() => /senha abcd1/.test(document.getElementById("gInfo").textContent));
    ok(true, "quem criou o grupo vê a senha dele");
    ok(await pc.locator("#euAdm").count() === 0, "card comum não tem administração");
    await pool.query("update cor_jogadores set admin = true where apelido = 'Marco T.'");
    await pc.reload(); await pc.waitForSelector("#euAdm"); await pc.click("#euAdm");
    await pc.waitForFunction(() => /Cards \(/.test(document.getElementById("gForm").textContent));
    const adm = await texto(pc, "#gForm");
    ok(/Turma Teste/.test(adm) && /abcd1/.test(adm) && /Celular Teste/.test(adm) && !/nova-cel/.test(adm), "administração: grupos com a senha e cards sem a senha");
    await pc.click('#gForm [data-cs="Celular Teste"]'); await pc.fill("#nsS", "adm-nova1");
    await pc.click("#nsS ~ .olhoB"); ok(await pc.locator("#nsS").getAttribute("type") === "text", "👁 também na nova senha");
    await pc.click("#gForm [type=submit]"); await pc.waitForFunction(() => /definida/.test(document.getElementById("gForm").textContent));
    ok((await pool.query("select count(*) n from cor_sessoes s join cor_jogadores j on j.id = s.jogador_id where j.apelido = 'Celular Teste'")).rows[0].n === "0",
      "administração: nova senha do card tira o card dos aparelhos");
    await pc3.fill("#apIn", "Celular Teste"); await pc3.fill("#apSen", "adm-nova1"); await pc3.click("#lbEntrar");
    await pc3.waitForFunction(() => /Celular Teste/.test(document.getElementById("euInfo").textContent));
    ok(true, "dono entra com a senha definida pelo administrador");
    await pc.click("#euAdm"); await pc.waitForSelector("#gForm [data-gs]"); await pc.click("#gForm [data-gs]");
    await pc.fill("#nsS", "grupo-novo"); await pc.click("#gForm [type=submit]");
    await pc.waitForFunction(() => /grupo-novo/.test(document.getElementById("gForm").textContent));
    ok((await pool.query("select senha_texto from cor_grupos where nome = 'Turma Teste'")).rows[0].senha_texto === "grupo-novo", "administração: nova senha do grupo");

    for (const [n, p] of [["pc", pc], ["cel", cel], ["pc2", pc2], ["pc3", pc3]]) ok(!p._erros.length, "sem erros de JavaScript (" + n + ")" + (p._erros.length ? ": " + p._erros.join(" | ") : ""));
    await cel.screenshot({ path: path.join(SAIDA, "4-cel-ranking.png"), fullPage: false });
  } finally {
    await nav.close(); srv.close(); await pool.end();
  }
  console.log(`\n${oks} ok, ${falhas} falhas. Prints em ${SAIDA}`);
  process.exit(falhas ? 1 : 0);
})().catch(e => { console.error(e); process.exit(1); });
