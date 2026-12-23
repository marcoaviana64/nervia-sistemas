"use strict";
// NVKaraoke. Ver o comentário do index.html.
const $ = (id) => document.getElementById(id);
const CFG = window.NERVIA_CONFIG;
/** Aberta pelo app da TV (karaoke-tv/): controle remoto no lugar do mouse. */
const APP = new URLSearchParams(location.search).has("app");
/** Cria elemento; texto sempre por textContent (nomes e títulos vêm de fora). */
function el(tag, props = {}, ...filhos) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === "class") e.className = v; else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else if (v === true) e.setAttribute(k, ""); else if (v !== false && v != null) e.setAttribute(k, v);
  }
  e.append(...filhos.filter((f) => f != null)); return e;
}
const semAc = (t) => String(t).normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
const uid = () => Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => b.toString(16).padStart(2, "0")).join("");
const guarda = {
  ler(k, padrao) { try { return JSON.parse(localStorage.getItem("karaoke-" + k)) ?? padrao; } catch { return padrao; } },
  gravar(k, v) { try { localStorage.setItem("karaoke-" + k, JSON.stringify(v)); } catch { /* aba anônima: segue sem guardar */ } },
};
const LETRAS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const idOk = (v) => typeof v === "string" && /^[\w-]{11}$/.test(v);
const txt = (v, n) => String(v ?? "").replace(/[\u0000-\u001f]/g, " ").trim().slice(0, n);
let tAviso;
function avisar(t, ruim) {
  const a = $("nota-rapida"); a.textContent = t; a.className = ruim ? "ruim" : ""; a.hidden = false;
  clearTimeout(tAviso); tAviso = setTimeout(() => { a.hidden = true; }, ruim ? 9000 : 4500);
}
const CORES = ["--ouro", "--rosa", "--verde", "--azul"];
for (let i = 0; i < 28; i++) $("luzes").append(el("i", { style: `--c:var(${CORES[i % 4]});animation-delay:${(i % 7) * -0.4}s` }));

/* ---------- ligação entre a TV e os celulares ---------- */
let sb, canal, ligado = false;
function ligar(sala, ouvir, mudou) {
  if (!window.supabase) { mudou(false); return; }
  sb = sb || supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false, storageKey: "karaoke-anon" } });
  if (canal) sb.removeChannel(canal);
  const este = canal = sb.channel("karaoke:" + sala, { config: { broadcast: { self: false } } });
  este.on("broadcast", { event: "m" }, (m) => { if (este === canal) ouvir(m.payload || {}); });
  este.subscribe((s) => { if (este !== canal) return; ligado = s === "SUBSCRIBED"; mudou(ligado); });
}
function mandar(m) { if (canal && ligado) canal.send({ type: "broadcast", event: "m", payload: m }); }

/* ---------- músicas: catálogo, busca, link ---------- */
const CATALOGO = window.KARAOKE_CATALOGO.map(([grupo, titulo, canalV, id, ...alt]) => ({ grupo, titulo, canal: canalV, id, alt }));
const GRUPOS = [...new Set(CATALOGO.map((c) => c.grupo))], ORIGINAIS = new Set(window.KARAOKE_ORIGINAIS), G_ORIG = "Gravação original";
/** Gravação original com a voz reduzida: pela lista ou pelo que o canal escreve no título. */
const ehOriginal = (v) => ORIGINAIS.has(v.id) || /musica original|(playback|gravacao|versao) original|vocal reduzido|reducao de voz/.test(semAc(v.titulo));
const originaisAntes = (vs) => [...vs.filter(ehOriginal), ...vs.filter((v) => !ehOriginal(v))];
let favoritas = guarda.ler("favoritas", []);
const ehFav = (id) => favoritas.some((f) => f.id === id);
function favoritar(v) {
  favoritas = ehFav(v.id) ? favoritas.filter((f) => f.id !== v.id) : [{ id: v.id, titulo: v.titulo, canal: v.canal, alt: v.alt || [] }, ...favoritas].slice(0, 200);
  guarda.gravar("favoritas", favoritas);
}
function idDoLink(t) {
  const m = String(t).match(/(?:youtu\.be\/|[?&]v=|\/shorts\/|\/embed\/|\/live\/)([\w-]{11})(?![\w-])/);
  return m ? m[1] : null;
}
async function buscarYoutube(q) {
  let r, d;
  try {
    r = await fetch(CFG.SUPABASE_URL + "/functions/v1/karaoke-busca", { method: "POST", headers: { "Content-Type": "application/json", apikey: CFG.SUPABASE_ANON_KEY }, body: JSON.stringify({ q }) });
    d = await r.json();
  } catch { return { ok: false, mensagem: "Sem conexão com a busca. Confira a internet." }; }
  return d.ok ? d : { ok: false, mensagem: d.mensagem || "A busca não funcionou agora." };
}
/** Painel de escolha de músicas (o mesmo no celular e na TV). pedir(musica) coloca na fila. */
function painelMusicas(pedir) {
  const st = { q: "", grupo: G_ORIG, achados: null, erro: "", buscando: false };
  const campo = el("input", { type: "search", enterkeyhint: "search", "aria-label": "Música ou cantor", placeholder: "Música ou cantor" });
  const form = el("form", { class: "busca", onsubmit: (e) => { e.preventDefault(); campo.blur(); buscar(); if (APP) (saida.querySelector("li .forte") || form.querySelector(".forte")).focus(); } }, campo);
  const Fala = window.SpeechRecognition || window.webkitSpeechRecognition;
  if (Fala && !APP) form.append(el("button", { type: "button", "aria-label": "Falar o nome da música", onclick: () => {
    const f = new Fala(); f.lang = "pt-BR"; f.maxAlternatives = 1; campo.placeholder = "Pode falar…";
    f.onresult = (e) => { campo.value = e.results[0][0].transcript; buscar(); };
    f.onerror = () => avisar("Não ouvi. Tente de novo ou digite.", true);
    f.onend = () => { campo.placeholder = "Música ou cantor"; };
    try { f.start(); } catch { /* já ouvindo */ }
  } }, "Falar"));
  form.append(el("button", { class: "forte" }, "Buscar"));
  const saida = el("div"), raiz = el("div", {}, form, saida);
  let vez = 0;
  async function buscar() {
    st.q = campo.value.trim(); st.achados = null; st.erro = "";
    const id = idDoLink(st.q);
    if (id) { st.link = id; return desenhar(); }
    st.link = null;
    if (st.q.length < 2) return desenhar();
    const minha = ++vez; st.buscando = true; desenhar();
    const r = await buscarYoutube(st.q);
    if (minha !== vez) return;
    st.buscando = false; if (r.ok) st.achados = originaisAntes(r.videos); else st.erro = r.mensagem;
    desenhar();
  }
  campo.addEventListener("input", () => { if (!campo.value) { vez++; st.q = ""; st.achados = null; st.erro = ""; st.link = null; st.buscando = false; desenhar(); } });
  const lista = (vs) => el("ul", {}, ...vs.map((v, i) => el("li", {},
    el("div", { class: "t" }, el("b", {}, v.titulo), el("span", { class: "fraco pq" }, v.canal || "", ehOriginal(v) ? el("span", { class: "orig" }, " · gravação original") : null)),
    el("button", { "aria-label": (ehFav(v.id) ? "Tirar das favoritas: " : "Guardar nas favoritas: ") + v.titulo, "aria-pressed": String(ehFav(v.id)), onclick: () => { favoritar(v); desenhar(); } }, ehFav(v.id) ? "♥" : "♡"),
    // as outras versões da mesma busca ficam de reserva, para o caso de esta não tocar fora do YouTube
    el("button", { class: "forte", onclick: () => pedir({ ...v, alt: v.alt || vs.slice(i + 1, i + 4).map((x) => x.id) }) }, "Cantar"))));
  function desenhar() {
    saida.replaceChildren();
    if (st.link) {
      const nome = el("input", { "aria-label": "Nome da música", placeholder: "Nome da música", maxlength: "100" });
      saida.append(el("form", { class: "msg", onsubmit: (e) => { e.preventDefault(); pedir({ id: st.link, titulo: nome.value.trim() || "Música do YouTube", canal: "Link do YouTube", alt: [] }); campo.value = ""; st.link = null; st.q = ""; desenhar(); } },
        el("b", {}, "Link do YouTube reconhecido"), nome, el("button", { class: "forte" }, "Cantar")));
      return;
    }
    if (st.q) {
      const ps = semAc(st.q).split(/\s+/).filter((p) => p.length > 1);
      const daqui = CATALOGO.filter((c) => { const t = semAc(c.titulo + " " + c.canal); return ps.every((p) => t.includes(p)); });
      if (daqui.length) saida.append(el("h3", {}, "Prontas para cantar"), lista(daqui));
      if (st.buscando) saida.append(el("div", { class: "vazio" }, "Procurando no YouTube…"));
      if (st.erro) saida.append(el("div", { class: "msg" }, el("b", {}, st.erro), APP ? null : el("span", {}, "Também dá para abrir no YouTube, copiar o link do vídeo e colar aqui na busca."),
        APP ? null : el("a", { target: "_blank", rel: "noopener", href: "https://www.youtube.com/results?search_query=" + encodeURIComponent(st.q + " karaokê") }, "Procurar no YouTube")));
      if (st.achados) saida.append(...(st.achados.length ? [el("h3", {}, "No YouTube"), lista(st.achados)] : [el("div", { class: "vazio" }, "Nenhum karaokê com esse nome. Tente só a música ou só o cantor.")]));
      return;
    }
    const gs = ["Favoritas", G_ORIG, ...GRUPOS];
    saida.append(el("div", { class: "grupos" }, ...gs.map((g) => el("button", { "aria-pressed": String(g === st.grupo), onclick: () => { st.grupo = g; desenhar(); } }, g))));
    const vs = st.grupo === "Favoritas" ? favoritas : st.grupo === G_ORIG ? CATALOGO.filter(ehOriginal) : CATALOGO.filter((c) => c.grupo === st.grupo);
    saida.append(vs.length ? lista(originaisAntes(vs)) : el("div", { class: "vazio" }, "Toque no ♡ de uma música para guardar aqui."));
  }
  desenhar();
  return raiz;
}
function abas(caixa, nomes, atual, trocar) {
  caixa.replaceChildren(...nomes.map((n) => el("button", { role: "tab", "aria-selected": String(n === atual), onclick: () => trocar(n) }, n)));
}
function listaCantadas(hist) {
  if (!hist.length) return el("div", { class: "vazio" }, "Ninguém cantou ainda. A maior nota da festa aparece aqui.");
  return el("ul", {}, ...[...hist].sort((a, b) => b.nota - a.nota).map((h, i) => el("li", {}, el("span", { class: "n" }, String(i + 1)),
    el("div", { class: "t" }, el("b", {}, h.nome), el("span", { class: "fraco pq" }, h.titulo)), el("b", { style: "font-size:22px;color:var(--ouro)" }, String(h.nota)))));
}

/* ---------- chave de liberação: a tela da TV só abre no aparelho liberado (uma chave = um aparelho) ---------- */
async function chamar(fn, corpo) {
  const r = await fetch(`${CFG.SUPABASE_URL}/rest/v1/rpc/${fn}`, { method: "POST", headers: { "Content-Type": "application/json", apikey: CFG.SUPABASE_ANON_KEY }, body: JSON.stringify(corpo) });
  if (!r.ok) throw new Error("HTTP " + r.status);
  return r.json();
}
function aparelho() {
  let t = guarda.ler("aparelho", null);
  if (!t) { t = uid() + uid() + uid() + uid(); guarda.gravar("aparelho", t); }
  return t;
}
/** Chave certa = resposta do servidor. Sem resposta, vale a última conferência por 3 dias (internet falhando no meio da festa). */
async function conferirChave() {
  try { const r = await chamar("kar_conferir", { p_token: aparelho() }); guarda.gravar("liberado", r.ok ? Date.now() : 0); return r; }
  catch { return guarda.ler("liberado", 0) > Date.now() - 3 * 864e5 ? { ok: true } : { ok: false, rede: true, mensagem: "Não consegui conferir a liberação. Veja a internet deste aparelho." }; }
}
async function comChave(abrir) {
  $("entrada").hidden = true; $("trava").hidden = false; $("fChave").hidden = true; $("tMsg").textContent = "Conferindo a liberação deste aparelho…";
  const entrar = () => { $("trava").hidden = true; abrir(); setInterval(async () => { const r = await conferirChave(); if (!r.ok && !r.rede && T?.fase !== "cantando") location.reload(); }, 36e5); };
  const c = await conferirChave();
  if (c.ok) return entrar();
  $("tMsg").textContent = c.mensagem || "Este aparelho ainda não está liberado."; $("fChave").hidden = false;
  if (c.rede) { $("bChave").textContent = "Tentar de novo"; $("chave").hidden = true; } else { $("bChave").textContent = "Liberar este aparelho"; $("chave").hidden = false; $("chave").focus(); }
  $("fChave").onsubmit = async (e) => {
    e.preventDefault(); if (c.rede) return comChave(abrir);
    $("bChave").disabled = true; let r;
    try { r = await chamar("kar_ativar", { p_codigo: $("chave").value, p_token: aparelho() }); } catch { r = { mensagem: "Sem conexão. Confira a internet e tente de novo." }; }
    $("bChave").disabled = false;
    if (!r.ok) { $("tMsg").textContent = r.mensagem; return; }
    guarda.gravar("liberado", Date.now()); avisar("Aparelho liberado. Boa festa!"); entrar();
  };
}

/* ---------- TV ---------- */
const CHAMADA_S = 10, NOTA_S = 9;
let T, player, tentativas, relogio, abaTv = "Fila", painelTv, vigia, palmasVistas = new Set();
function abrirTv(nova) {
  const g = nova ? null : guarda.ler("tv", null);
  T = { sala: g?.sala || Array.from(crypto.getRandomValues(new Uint8Array(6)), (b) => LETRAS[b % 32]).join(""), fila: g?.fila || [], hist: g?.hist || [], atual: null, fase: "espera", pausado: false, palmas: 0, resta: 0, nota: 0 };
  if (g?.atual) T.fila.unshift(g.atual);   // a página foi recarregada no meio da música
  $("entrada").hidden = true; $("tv").hidden = false; document.title = "NVKaraoke · TV";
  const link = `${location.origin}${location.pathname}#${T.sala}`;
  document.querySelectorAll("[data-sala]").forEach((e) => { e.textContent = T.sala; });
  if (window.qrcode) document.querySelectorAll("[data-qr]").forEach((e) => { const q = qrcode(0, "M"); q.addData(link); q.make(); e.innerHTML = q.createSvgTag({ cellSize: 4, margin: 2, scalable: true }); });
  carregarYoutube();
  ligar(T.sala, ouvirTv, (ok) => { $("ligacao").textContent = ok ? "Pronto para os celulares" : "Sem ligação com os celulares, tentando…"; if (ok) publicar(); });
  setInterval(publicar, 25000);
  navigator.wakeLock?.request("screen").catch(() => {});
  document.addEventListener("visibilitychange", () => { if (!document.hidden) navigator.wakeLock?.request("screen").catch(() => {}); });
  mudou(); if (T.fila.length) proximo();
}
let apiPronta;
function carregarYoutube() {
  apiPronta = new Promise((ok, falhou) => {
    if (window.YT?.Player) return ok();
    window.onYouTubeIframeAPIReady = ok;
    const s = el("script", { src: "https://www.youtube.com/iframe_api" }); s.onerror = falhou; document.head.append(s);
  });
  apiPronta.catch(() => avisar("Não consegui abrir o YouTube nesta tela. Confira a internet e recarregue.", true));
}
const resumo = (m) => m && { k: m.k, id: m.id, titulo: m.titulo, canal: m.canal, nome: m.nome, pid: m.pid };
function publicar() {
  if (!T) return;
  mandar({ t: "estado", fila: T.fila.map(resumo), atual: resumo(T.atual), fase: T.fase, pausado: T.pausado, nota: T.nota, hist: T.hist.slice(-60).map(({ nome, titulo, nota }) => ({ nome, titulo, nota })) });
}
function mudou() {
  guarda.gravar("tv", { sala: T.sala, fila: T.fila, hist: T.hist, atual: T.atual });
  publicar(); desenharTv();
}
function ouvirTv(m) {
  if (m.t === "oi") publicar();
  else if (m.t === "pedir") entrarNaFila(m);
  else if (m.t === "tirar") { const i = T.fila.findIndex((f) => f.k === m.k && f.pid === m.pid); if (i >= 0) { T.fila.splice(i, 1); mudou(); } }
  else if (m.t === "pausa") pausar();
  else if (m.t === "pular" && T.atual?.k === m.k) pular();
  else if (m.t === "palmas" && T.fase === "cantando" && !palmasVistas.has(m.k)) { palmasVistas.add(m.k); T.palmas += Math.min(15, Math.max(0, Number(m.n) || 0)); barraTv(); }
}
function entrarNaFila(m) {
  if (!idOk(m.id) || !/^[0-9a-f]{16}$/.test(m.k || "")) return;
  if (T.fila.some((f) => f.k === m.k) || T.atual?.k === m.k || T.hist.some((h) => h.k === m.k)) return publicar();
  if (T.fila.length >= 100) return;
  T.fila.push({ k: m.k, id: m.id, titulo: txt(m.titulo, 120) || "Música", canal: txt(m.canal, 80), nome: txt(m.nome, 30) || "Convidado", pid: txt(m.pid, 32), alt: (Array.isArray(m.alt) ? m.alt : []).filter(idOk).slice(0, 4) });
  if (T.fase === "espera") proximo(); else mudou();
}
function mostrar(q) {
  for (const id of ["video", "aEspera", "aChama", "aNota"]) $(id).hidden = id !== q;
  if (q !== "video" && player?.pauseVideo) player.pauseVideo();
}
function contar(seg, passo, fim) {
  clearInterval(relogio); T.resta = seg; passo(seg);
  relogio = setInterval(() => { if (T.pausado) return; T.resta--; if (T.resta <= 0) { clearInterval(relogio); fim(); } else passo(T.resta); }, 1000);
}
function proximo() {
  clearInterval(relogio); clearTimeout(vigia);
  T.atual = T.fila.shift() || null; T.pausado = false; T.palmas = 0; palmasVistas.clear();
  if (!T.atual) { T.fase = "espera"; mostrar("aEspera"); return mudou(); }
  T.fase = "chamando"; mostrar("aChama");
  $("cNome").textContent = T.atual.nome; $("cMusica").textContent = T.atual.titulo;
  contar(CHAMADA_S, (s) => { $("cJa").textContent = `Começar agora (${s})`; }, cantar);
  mudou();
}
async function cantar() {
  if (T.fase !== "chamando") return;
  clearInterval(relogio); T.fase = "cantando"; T.pausado = false; mostrar("video");
  tentativas = [T.atual.id, ...(T.atual.alt || [])]; mudou(); tocar();
}
const MOTIVO = { 100: "foi apagado do YouTube", 101: "só toca dentro do YouTube", 150: "só toca dentro do YouTube" };
async function tocar(cod) {
  const k = T.atual?.k, id = tentativas.shift();
  if (!id) { avisar(`O vídeo de "${T.atual.titulo}" ${MOTIVO[cod] || `deu erro no YouTube (código ${cod})`}. Peça outra versão.`, true); return proximo(); }
  try { await apiPronta; } catch { return; }
  if (T.fase !== "cantando" || T.atual?.k !== k) return;
  if (player?.loadVideoById) player.loadVideoById(id);
  else player = new YT.Player("player", { width: "100%", height: "100%", videoId: id, playerVars: { autoplay: 1, playsinline: 1, rel: 0, hl: "pt", origin: location.origin, ...(APP ? { widget_referrer: "https://br.com.nervia.karaoke" } : {}) },
    events: {
      onReady: (e) => { if (T.fase === "cantando") e.target.playVideo(); },
      onError: (e) => { if (T.fase === "cantando") tocar(e.data); },
      onStateChange: (e) => {
        if (T.fase !== "cantando") return;
        if (e.data === 0) return darNota();
        if (e.data === 1) clearTimeout(vigia);
        const p = e.data === 2; if ((p || e.data === 1) && p !== T.pausado) { T.pausado = p; mudou(); }
      } } });
  clearTimeout(vigia); vigia = setTimeout(() => { if (T.fase === "cantando") avisar(APP ? "Se o vídeo não começou, abra o Ponteiro e clique no play dele." : "Se o vídeo não começou, clique no play dele.", true); }, 12000);
}
function pausar() {
  if (T.fase !== "cantando" || !player?.getPlayerState) return;
  if (player.getPlayerState() === 2) player.playVideo(); else player.pauseVideo();
}
function pular() {
  if (T.fase === "cantando" && player?.getDuration) { const d = player.getDuration(); if (d && player.getCurrentTime() / d > 0.6) return darNota(); }
  proximo();
}
/** Nota de brincadeira: sorteio de 72 a 90 e até 10 pontos das palmas dos celulares. Não mede afinação. */
function darNota() {
  clearTimeout(vigia);
  const s = crypto.getRandomValues(new Uint8Array(1))[0] % 19;
  T.nota = 72 + s + Math.min(10, Math.floor(T.palmas / 4)); T.fase = "nota"; mostrar("aNota");
  T.hist.push({ k: T.atual.k, nome: T.atual.nome, titulo: T.atual.titulo, nota: T.nota }); T.hist = T.hist.slice(-200);
  $("nQuem").textContent = `${T.atual.nome} · ${T.atual.titulo}`;
  $("nFrase").textContent = T.nota >= 95 ? "Já pode gravar o disco de Natal!" : T.nota >= 88 ? "O vizinho pediu bis!" : T.nota >= 80 ? "Mandou bem demais!" : "Valeu a coragem! A próxima é sua.";
  const alvo = T.nota; let n = 0; const sobe = setInterval(() => { n = Math.min(alvo, n + 3); $("nNum").textContent = n; if (n >= alvo) clearInterval(sobe); }, 45);
  T.pausado = false; mudou(); contar(NOTA_S, () => {}, proximo);
}
function barraTv() {
  $("tv").classList.toggle("cantando", T.fase === "cantando");   // letra maior enquanto canta
  const a = T.atual;
  $("bNome").textContent = a ? a.nome : "NVKaraoke";
  $("bMusica").textContent = a ? a.titulo + (T.palmas ? ` · ${T.palmas} palmas` : "") : "Escolha uma música para começar";
  $("bPausa").hidden = T.fase !== "cantando"; $("bPausa").textContent = T.pausado ? "Continuar" : "Pausar"; $("bPula").hidden = !a;
  $("bPonteiro").hidden = $("bPainel").hidden = !APP || T.fase !== "cantando";
}
function desenharTv() {
  barraTv();
  abas($("abasTv"), ["Fila", "Escolher", "Notas"], abaTv, (n) => { abaTv = n; desenharTv(); });
  $("tv").classList.toggle("escolhendo", abaTv === "Escolher");
  const c = $("corpoTv");
  if (abaTv === "Escolher") {
    if (!painelTv) {
      const nome = el("input", { "aria-label": "Quem vai cantar", placeholder: "Quem vai cantar?", maxlength: "30", enterkeyhint: "done" });
      let espera = null;   // música escolhida antes do nome: entra na fila assim que o nome for confirmado
      const pedir = (v) => {
        if (!nome.value.trim()) { espera = v; avisar(`Escreva quem vai cantar ${v.titulo}.`); return nome.focus(); }
        espera = null; abaTv = "Fila"; avisar(`${nome.value.trim()} entrou na fila.`);
        entrarNaFila({ ...v, k: uid(), nome: nome.value, pid: "tv" });
      };
      const lista = painelMusicas(pedir);
      const pronto = (e) => {
        e.preventDefault();
        if (!nome.value.trim()) { avisar("Escreva quem vai cantar.", true); return nome.focus(); }
        if (espera) return pedir(espera);
        avisar("Agora escolha a música."); (lista.querySelector("li .forte") || lista.querySelector("input")).focus();
      };
      painelTv = el("div", { style: "padding-top:12px" }, el("form", { class: "busca", onsubmit: pronto }, nome, el("button", {}, "Pronto")), lista);
    }
    if (c.firstChild !== painelTv) c.replaceChildren(painelTv);
  } else if (abaTv === "Notas") c.replaceChildren(listaCantadas(T.hist), ...(APP ? [el("button", { onclick: festaNova }, "Começar festa nova")] : []));
  else c.replaceChildren(T.fila.length ? el("ul", {}, ...T.fila.map((f, i) => el("li", {}, el("span", { class: "n" }, String(i + 1)),
    el("div", { class: "t" }, el("b", {}, f.nome), el("span", { class: "fraco pq" }, f.titulo)),
    i ? el("button", { "aria-label": `Subir ${f.nome}`, onclick: () => { T.fila.splice(i - 1, 0, T.fila.splice(i, 1)[0]); mudou(); } }, "↑") : null,
    el("button", { "aria-label": `Tirar ${f.nome} da fila`, onclick: () => { T.fila.splice(i, 1); mudou(); } }, "✕")))) : el("div", { class: "vazio" }, "A fila está vazia. Peça pelo celular ou em Escolher."));
}
$("cJa").onclick = cantar; $("bPausa").onclick = pausar; $("bPula").onclick = pular;
$("bCheia").onclick = () => { const d = document, r = d.documentElement; if (d.fullscreenElement) d.exitFullscreen(); else (r.requestFullscreen || r.webkitRequestFullscreen)?.call(r); };

/* ---------- celular ---------- */
let sala, E = null, abaCel = "Músicas", painelCel, semTv, esperando = new Map(), palmas = 0, mandaPalmas, ultimoEstado = 0;
const pid = guarda.ler("pid", null) || (() => { const p = uid(); guarda.gravar("pid", p); return p; })();
let nome = guarda.ler("nome", "");
function abrirCelular(cod) {
  sala = cod; $("entrada").hidden = true; $("cel").hidden = false; pedirNome(!nome);
  const conectar = () => ligar(sala, ouvirCel, (ok) => { situacao(ok ? "Procurando a TV…" : "Sem ligação, tentando de novo…"); if (ok) mandar({ t: "oi" }); });
  conectar();
  // celular que apagou a tela perde a ligação: ao voltar, chama a TV e, sem resposta, liga de novo
  document.addEventListener("visibilitychange", () => { if (document.hidden) return; const antes = ultimoEstado; mandar({ t: "oi" }); setTimeout(() => { if (ultimoEstado === antes) conectar(); }, 3000); });
}
function pedirNome(sim) { $("fNome").style.display = sim ? "grid" : "none"; $("fNome").hidden = !sim; $("celApp").hidden = sim; if (sim) { $("nome").value = nome; $("nome").focus(); } else { $("meuNome").textContent = nome; desenharCel(); } }
$("fNome").onsubmit = (e) => { e.preventDefault(); const n = txt($("nome").value, 30); if (!n) return avisar("Escreva o seu nome.", true); nome = n; guarda.gravar("nome", n); pedirNome(false); };
$("trocaNome").onclick = () => pedirNome(true);
function situacao(t) { $("celLig").textContent = t; }
function ouvirCel(m) {
  if (m.t !== "estado") return;
  E = m; ultimoEstado = Date.now(); situacao("Ligado na TV"); clearTimeout(semTv); semTv = setTimeout(() => situacao("A TV não está respondendo"), 60000);
  for (const [k, p] of esperando) if (E.atual?.k === k || E.fila.some((f) => f.k === k)) { clearTimeout(p); esperando.delete(k); const i = E.fila.findIndex((f) => f.k === k); avisar(i < 0 ? "É a sua vez, corre para a TV!" : `Na fila! Você é o ${i + 1}º.`); }
  if (!$("celApp").hidden) desenharCel();
}
function pedirCel(v) {
  const k = uid(), m = { t: "pedir", k, pid, nome, id: v.id, titulo: v.titulo, canal: v.canal, alt: v.alt || [] };
  mandar(m); avisar("Enviando para a TV…");
  // repete uma vez (a TV ignora repetido pelo k) e depois avisa
  esperando.set(k, setTimeout(() => { mandar(m); esperando.set(k, setTimeout(() => { esperando.delete(k); avisar("A TV não respondeu. Veja se a tela do karaokê está aberta.", true); }, 4000)); }, 3000));
}
function baterPalma() {
  palmas++; if (mandaPalmas) return;
  mandaPalmas = setTimeout(() => { mandar({ t: "palmas", k: uid(), n: palmas }); palmas = 0; mandaPalmas = null; }, 1000);
}
let telaAgora = "";
function desenharCel() {
  const a = E?.atual, c = $("agora"), chave = JSON.stringify([a?.k, E?.fase, E?.pausado, E?.nota]);
  if (chave !== telaAgora) {
    telaAgora = chave;
    if (!a) c.replaceChildren(el("b", {}, "O palco está livre"), el("span", {}, "Escolha uma música e cante agora."));
    else {
      const meu = a.pid === pid;
      c.replaceChildren(el("div", {}, el("span", { class: "fraco pq" }, E.fase === "nota" ? "Terminou de cantar" : E.fase === "chamando" ? "Subindo ao palco" : "Cantando agora"), el("br"), el("b", {}, a.nome), el("br"), a.titulo));
      if (E.fase === "nota") c.append(el("b", {}, `Nota ${E.nota}`));
      if (E.fase === "cantando") c.append(meu ? el("span", {}, "É você! Olhe para a TV e solte a voz.") : el("button", { id: "palma", onclick: baterPalma }, "👏 Bater palmas"),
        el("div", { class: "linha" }, el("button", { onclick: () => mandar({ t: "pausa" }) }, E.pausado ? "Continuar" : "Pausar"), el("button", { onclick: () => { if (confirm(`Pular a música de ${a.nome}?`)) mandar({ t: "pular", k: a.k }); } }, "Pular")));
    }
  }
  const nFila = E?.fila.length || 0;
  abas($("abasCel"), ["Músicas", "Fila", "Notas"], abaCel, (n) => { abaCel = n; desenharCel(); });
  if (nFila) $("abasCel").children[1].textContent = `Fila (${nFila})`;
  const corpo = $("corpoCel");
  if (abaCel === "Músicas") { painelCel = painelCel || painelMusicas(pedirCel); if (corpo.firstChild !== painelCel) corpo.replaceChildren(painelCel); }
  else if (abaCel === "Notas") corpo.replaceChildren(listaCantadas(E?.hist || []));
  else corpo.replaceChildren(nFila ? el("ul", {}, ...E.fila.map((f, i) => el("li", {}, el("span", { class: "n" }, String(i + 1)), el("div", { class: "t" }, el("b", {}, f.nome), el("span", { class: "fraco pq" }, f.titulo)),
    f.pid === pid ? el("button", { onclick: () => mandar({ t: "tirar", k: f.k, pid }) }, "Tirar") : null))) : el("div", { class: "vazio" }, "A fila está vazia. A próxima música pode ser a sua."));
}

/* ---------- controle remoto (app da TV) ---------- */
/** O app chama karaokeTecla(nome). Volta "campo" (abrir o teclado) ou "ponteiro" (clicar dentro do vídeo). */
function controleRemoto() {
  let aberto = null, enviado = -1e4;   // campo com o teclado aberto; hora da última confirmação
  document.addEventListener("submit", () => { aberto = null; enviado = performance.now(); }, true);
  document.addEventListener("focusin", (e) => { if (e.target !== aberto) aberto = null; if (e.target.matches("button,input")) ultimo = { r: e.target.getBoundingClientRect(), c: chave(e.target) }; });
  let ultimo = null;   // onde estava o foco: a tela é redesenhada a cada pedido dos celulares
  const alvos = () => [...document.querySelectorAll("#tv button, #tv input, #trava button, #trava input")].filter((e) => !e.disabled && e.getClientRects().length);
  const chave = (e) => e.id || e.getAttribute("aria-label") || e.textContent;
  const focar = (e) => { if (!e) return; e.focus({ preventScroll: true }); e.scrollIntoView({ block: "nearest", inline: "nearest" }); ultimo = { r: e.getBoundingClientRect(), c: chave(e) }; };
  const vao = (a1, a2, b1, b2) => Math.max(0, b1 - a2, a1 - b2);
  function repor() {
    const a = document.activeElement;
    if (a && a.closest("#tv,#trava") && a.matches("button,input") && a.getClientRects().length) return;
    const vs = alvos(), r = ultimo?.r, ja = vs.find((e) => e.id === "cJa");
    if (ja) return focar(ja);   // é a vez de alguém: OK começa a música
    const dist = (e) => { const q = e.getBoundingClientRect(); return r ? vao(r.left, r.right, q.left, q.right) + vao(r.top, r.bottom, q.top, q.bottom) + Math.abs(q.left - r.left) / 10 + Math.abs(q.top - r.top) / 10 + (chave(e) === ultimo.c ? 0 : 600) : 0; };
    if (vs.length) focar(r ? vs.sort((x, y) => dist(x) - dist(y))[0] : vs[0]);
  }
  function andar(d) {
    if (!document.activeElement.matches("button,input")) return;
    const r = document.activeElement.getBoundingClientRect(), v = d === "cima" || d === "baixo";
    let melhor = null, menor = Infinity;
    for (const e of alvos()) {
      if (e === document.activeElement) continue;
      const q = e.getBoundingClientRect();
      const longe = d === "cima" ? r.top - q.bottom : d === "baixo" ? q.top - r.bottom : d === "esquerda" ? r.left - q.right : q.left - r.right;
      if (longe < -4) continue;
      const lado = v ? vao(r.left, r.right, q.left, q.right) : vao(r.top, r.bottom, q.top, q.bottom);
      const p = longe + lado * 3 + (v ? Math.abs(q.left - r.left) : Math.abs(q.top - r.top)) / 20;
      if (p < menor) { menor = p; melhor = e; }
    }
    const li = melhor?.closest("li");   // entrando na lista: vai direto no Cantar, não no coração
    if (li && !document.activeElement.closest("li")) melhor = li.querySelector(".forte") || melhor;
    focar(melhor);
  }
  window.karaokeTecla = (t) => {
    if (t === "fundo") { if (T?.fase === "cantando") player?.pauseVideo?.(); return ""; }
    if (t === "pausa") { if (T) pausar(); return ""; }
    if (t === "pular") { if (T?.atual) pular(); return ""; }
    repor();
    const a = document.activeElement;
    if (t !== "ok") { andar(t); return ""; }
    if (a.id === "bPonteiro") return "ponteiro";
    if (performance.now() - enviado < 500) return "";   // o mesmo toque do teclado não pode valer duas vezes
    if (a.matches("input")) {
      // o "Pronto" do teclado da TV chega aqui como OK: com o campo preenchido, confirma em vez de abrir o teclado de novo
      if (aberto === a && a.value.trim() && a.form) { a.form.querySelector("button:not([type=button])").click(); repor(); return ""; }
      aberto = a; return "campo";
    }
    a.click(); repor();
    const d = document.activeElement;   // escolheu a música sem dizer quem canta: já abre o teclado no nome
    if (d !== a && d.matches("input")) { aberto = d; return "campo"; }
    return "";
  };
  new MutationObserver(repor).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["hidden", "class"] });
  repor();
}

/* ---------- entrada ---------- */
const codigoOk = (c) => /^[A-HJ-NP-Z2-9]{6}$/.test(c);
$("abrirTv").onclick = () => comChave(() => abrirTv(false));
function festaNova() {
  if (!confirm("Começar uma festa nova? A fila, as notas e o código atuais deixam de valer.")) return;
  if (T) { T = null; try { localStorage.removeItem("karaoke-tv"); } catch { /* sem armazenamento */ } return location.reload(); }
  comChave(() => abrirTv(true));
}
$("novaFesta").onclick = festaNova;
if (guarda.ler("tv", null)) { $("abrirTv").textContent = "Continuar a festa"; $("novaFesta").hidden = false; }
$("fEntrar").onsubmit = (e) => { e.preventDefault(); const c = $("codigo").value.trim().toUpperCase(); if (!codigoOk(c)) return avisar("O código tem 6 letras e números, como aparece na TV.", true); history.replaceState(null, "", "#" + c); abrirCelular(c); };
const doLink = location.hash.slice(1).toUpperCase();
if (APP) {
  document.body.classList.add("app"); $("bCheia").hidden = true;
  $("bPainel").onclick = () => { $("tv").classList.toggle("painel"); };
  comChave(() => abrirTv(false)); controleRemoto();
} else if (codigoOk(doLink)) abrirCelular(doLink);
window.addEventListener("hashchange", () => { if (codigoOk(location.hash.slice(1).toUpperCase())) location.reload(); });
