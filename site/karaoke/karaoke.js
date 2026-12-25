"use strict";
// NVKaraoke. Ver o comentário do index.html.
const $ = (id) => document.getElementById(id);
const CFG = window.NERVIA_CONFIG;
/** Aberta pelo app da TV (karaoke-tv/): controle remoto no lugar do mouse. */
const APP = new URLSearchParams(location.search).has("app");
/** Versão do app instalado; a 1.0 não informava a sua. */
const VERSAO_APP = APP ? new URLSearchParams(location.search).get("v") || "1.0" : null;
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
const GRUPOS = [...new Set(CATALOGO.map((c) => c.grupo))], ORIGINAIS = new Set(window.KARAOKE_ORIGINAIS), G_ORIG = "Gravação original", G_LISTAS = "Listas do YouTube";
/** Gravação original com a voz reduzida: pela lista ou pelo que o canal escreve no título. */
const ehOriginal = (v) => ORIGINAIS.has(v.id) || /musica original|(playback|gravacao|versao) original|vocal reduzido|reducao de voz/.test(semAc(v.titulo));
const originaisAntes = (vs) => [...vs.filter(ehOriginal), ...vs.filter((v) => !ehOriginal(v))];
/* Vídeo que alguém marcou como "Sem letra" some das listas; a lista fica na TV e vai aos celulares no estado. */
const semLetraIds = () => T ? T.semLetra : E?.semLetra || [];
/** A música com a primeira versão que não foi marcada; null = todas foram. */
function comLetra(v) {
  const fora = semLetraIds(), ids = [v.id, ...(v.alt || [])].filter((id) => !fora.includes(id));
  return ids[0] === v.id ? v : ids.length ? { ...v, id: ids[0], alt: ids.slice(1) } : null;
}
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
/** Link de lista ou canal (a função karaoke-busca confere e lê). */
const ehLista = (t) => /[?&]list=(?:PL|UU|OL|FL)|youtube\.com\/(?:@|c\/|channel\/|user\/)/.test(t);
async function buscarYoutube(q) { return pedirYoutube({ q }); }
async function pedirYoutube(corpo) {
  let r, d;
  try {
    r = await fetch(CFG.SUPABASE_URL + "/functions/v1/karaoke-busca", { method: "POST", headers: { "Content-Type": "application/json", apikey: CFG.SUPABASE_ANON_KEY }, body: JSON.stringify(corpo) });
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
    st.q = campo.value.trim(); st.achados = st.nasListas = null; st.erro = ""; st.noYt = false;
    const id = idDoLink(st.q); st.linkLista = ehLista(st.q) ? st.q : null;
    if (!id && st.linkLista) { campo.value = ""; return abrirLista({ ref: st.linkLista, nome: "Lista do YouTube" }); }
    if (id) { st.link = id; return desenhar(); }
    st.link = null;
    if (st.q.length < 2) return desenhar();
    const minha = ++vez; st.buscando = true; desenhar();
    // primeiro as listas guardadas (kar_videos), que não gastam as 100 buscas por dia do YouTube
    let vs = null; try { vs = await chamar("kar_buscar", { p_q: st.q }); } catch { /* segue: dá para procurar no YouTube */ }
    if (minha !== vez) return;
    st.buscando = false; st.nasListas = vs && originaisAntes(vs); desenhar();
    if (APP && document.activeElement === document.body) (saida.querySelector("li .forte") || saida.querySelector("button")).focus();   // controle remoto: a lista foi redesenhada
  }
  /** Só quando a pessoa pede: cada busca nova gasta 1 das 100 do dia. */
  async function noYoutube() {
    const minha = ++vez; st.erro = ""; st.noYt = true; desenhar();
    const r = await buscarYoutube(st.q);
    if (minha !== vez) return;
    st.noYt = false;
    if (r.ok) { const ja = new Set([...(st.nasListas || []), ...prontas()].map((v) => v.id)); st.achados = originaisAntes(r.videos.filter((v) => !ja.has(v.id))); } else st.erro = r.mensagem;
    desenhar(); if (APP) (saida.querySelector(".doYoutube li .forte") || form.querySelector(".forte")).focus();
  }
  function prontas() {
    const ps = semAc(st.q).split(/\s+/).filter((p) => p.length > 1);
    return CATALOGO.filter((c) => { const t = semAc(c.titulo + " " + c.canal); return ps.every((p) => t.includes(p)); });
  }
  campo.addEventListener("input", () => { if (!campo.value) { vez++; st.q = ""; st.achados = null; st.erro = ""; st.link = null; st.buscando = false; desenhar(); } });
  /* listas e canais do YouTube: os guardados pela equipe Nervia (kar_listas) ou um link colado na busca */
  async function verListas() {
    if (st.listas) return;
    try { st.listas = await chamar("kar_listas_ler", {}); } catch { st.erroListas = "Não consegui abrir as listas. Confira a internet."; }
    if (st.grupo === G_LISTAS && !st.q && !st.aberta) desenhar();
  }
  async function abrirLista(l) {
    const a = st.aberta = { ...l, videos: [], proxima: null, mostra: 40, filtro: "", lendo: true, erro: "" };
    st.q = ""; st.link = null; st.grupo = G_LISTAS; desenhar(); await lerMais(a); if (APP) saida.querySelector("li .forte")?.focus();
  }
  async function lerMais(a) {
    a.lendo = true; const r = await pedirYoutube({ lista: a.ref, pagina: a.proxima || "" }); a.lendo = false;
    if (r.ok) { a.videos.push(...r.videos); a.proxima = r.proxima; if (r.nome) a.nome = r.nome; a.erro = ""; } else a.erro = r.mensagem;
    if (st.aberta === a) desenhar(); return r.ok;
  }
  function telaLista(a) {
    const ps = semAc(a.filtro).split(/\s+/).filter(Boolean), vs = a.videos.filter((v) => { const t = semAc(v.titulo); return ps.every((p) => t.includes(p)); });
    const f = el("input", { type: "search", "aria-label": "Procurar nesta lista", placeholder: "Procurar nesta lista", value: a.filtro });
    const procurar = async (e) => { e.preventDefault(); a.filtro = f.value.trim(); a.mostra = 40; desenhar();
      while (a.filtro && a.proxima && !a.lendo && a.videos.length < 2000 && st.aberta === a) if (!await lerMais(a)) break;   // procura na lista inteira
      if (APP && st.aberta === a) (saida.querySelector("li .forte") || saida.querySelector("button")).focus(); };
    const mais = async () => { a.mostra += 40; if (a.mostra > vs.length && a.proxima && !a.lendo) await lerMais(a); else desenhar(); };
    saida.append(el("h3", {}, a.nome), el("form", { class: "busca", onsubmit: procurar, style: "margin-top:6px;padding-top:4px" },
      el("button", { type: "button", "aria-label": "Voltar às listas", onclick: () => { st.aberta = null; desenhar(); } }, "Voltar"), f, el("button", {}, "Procurar")));
    if (vs.length) saida.append(lista(vs.slice(0, a.mostra)));
    if (a.lendo) saida.append(el("div", { class: "vazio" }, "Lendo a lista no YouTube…"));
    else if (a.erro) saida.append(el("div", { class: "msg" }, el("b", {}, a.erro)));
    else if (!vs.length) saida.append(el("div", { class: "vazio" }, a.filtro ? "Nada com esse nome nesta lista." : "Esta lista não tem vídeos que toquem fora do YouTube."));
    if (!a.lendo && (vs.length > a.mostra || a.proxima)) saida.append(el("button", { onclick: mais }, "Mostrar mais"));
  }
  const lista = (todas) => { const vs = todas.map(comLetra).filter(Boolean); return el("ul", {}, ...vs.map((v, i) => el("li", {},
    // quadro do meio do vídeo: mostra, antes de escolher, se a letra aparece
    el("img", { class: "quadro", loading: "lazy", alt: "", src: `https://i.ytimg.com/vi/${v.id}/mq2.jpg`, onerror: (e) => e.target.remove() }),
    el("div", { class: "t" }, el("b", {}, v.titulo), el("span", { class: "fraco pq" }, v.canal || "", ehOriginal(v) ? el("span", { class: "orig" }, " · gravação original") : null)),
    el("button", { "aria-label": (ehFav(v.id) ? "Tirar das favoritas: " : "Guardar nas favoritas: ") + v.titulo, "aria-pressed": String(ehFav(v.id)), onclick: () => { favoritar(v); desenhar(); } }, ehFav(v.id) ? "♥" : "♡"),
    // as outras versões da mesma busca ficam de reserva, para o caso de esta não tocar fora do YouTube
    el("button", { class: "forte", onclick: () => pedir({ ...v, alt: v.alt || vs.slice(i + 1, i + 4).map((x) => x.id) }) }, "Cantar")))); };
  function desenhar() {
    saida.replaceChildren();
    if (st.link) {
      const nome = el("input", { "aria-label": "Nome da música", placeholder: "Nome da música", maxlength: "100" });
      saida.append(el("form", { class: "msg", onsubmit: (e) => { e.preventDefault(); pedir({ id: st.link, titulo: nome.value.trim() || "Música do YouTube", canal: "Link do YouTube", alt: [] }); campo.value = ""; st.link = null; st.q = ""; desenhar(); } },
        el("b", {}, "Link do YouTube reconhecido"), nome, el("button", { class: "forte" }, "Cantar"), st.linkLista ? el("button", { type: "button", onclick: () => { campo.value = ""; abrirLista({ ref: st.linkLista, nome: "Lista do YouTube" }); } }, "Abrir a lista inteira") : null));
      return;
    }
    if (st.q) {
      const daqui = prontas(), ids = new Set(daqui.map((v) => v.id)), vl = (st.nasListas || []).filter((v) => !ids.has(v.id));
      if (daqui.length) saida.append(el("h3", {}, "Prontas para cantar"), lista(daqui));
      if (vl.length) saida.append(el("h3", {}, "Nas nossas listas"), lista(vl));
      if (st.buscando) saida.append(el("div", { class: "vazio" }, "Procurando nas nossas listas…"));
      else if (!daqui.length && !vl.length && !st.achados) saida.append(el("div", { class: "vazio" }, "Não achei nas nossas listas."));
      if (st.noYt) saida.append(el("div", { class: "vazio" }, "Procurando no YouTube…"));
      else if (!st.buscando && !st.achados && !st.erro) saida.append(el("button", { style: "margin-top:12px", onclick: noYoutube }, "Procurar no YouTube"));
      if (st.erro) saida.append(el("div", { class: "msg" }, el("b", {}, st.erro), APP ? null : el("span", {}, "Também dá para abrir no YouTube, copiar o link do vídeo e colar aqui na busca."),
        APP ? null : el("a", { target: "_blank", rel: "noopener", href: "https://www.youtube.com/results?search_query=" + encodeURIComponent(st.q + " karaokê") }, "Procurar no YouTube")));
      if (st.achados) saida.append(...(st.achados.length ? [el("h3", {}, "No YouTube"), el("div", { class: "doYoutube" }, lista(st.achados))] : [el("div", { class: "vazio" }, "Nada novo no YouTube com esse nome. Tente só a música ou só o cantor.")]));
      return;
    }
    if (st.aberta && st.grupo === G_LISTAS) return telaLista(st.aberta);
    const gs = ["Favoritas", G_LISTAS, G_ORIG, ...GRUPOS];
    saida.append(el("div", { class: "grupos" }, ...gs.map((g) => el("button", { "aria-pressed": String(g === st.grupo), onclick: () => { st.grupo = g; st.aberta = null; desenhar(); } }, g))));
    if (st.grupo === G_LISTAS) {
      if (!st.listas) { saida.append(el("div", { class: "vazio" }, st.erroListas || "Abrindo as listas…")); st.erroListas = ""; return void verListas(); }
      return void saida.append(el("ul", {}, ...st.listas.map((l) => el("li", {}, el("div", { class: "t" }, el("b", {}, l.nome)), el("button", { class: "forte", "aria-label": "Abrir a lista " + l.nome, onclick: () => abrirLista(l) }, "Abrir")))),
        APP ? null : el("p", { class: "fraco pq" }, "Para abrir outra, cole na busca o link de uma lista ou de um canal do YouTube."));
    }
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
  return el("ul", {}, ...[...hist].sort((a, b) => b.nota - a.nota || (b.plateia?.m || 0) - (a.plateia?.m || 0)).map((h, i) => el("li", {}, el("span", { class: "n" }, String(i + 1)),
    el("div", { class: "t" }, el("b", {}, h.nome), el("span", { class: "fraco pq" }, h.titulo)), h.plateia ? el("span", { class: "est", title: "Nota da plateia" }, estrelas(h.plateia)) : null, el("b", { title: "Nota da voz", style: "font-size:22px;color:var(--ouro)" }, String(h.nota)))));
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
/** Política de privacidade aceita antes do uso, na TV e no celular (regra III.A do YouTube). Mudou a política: mude a data aqui e nela. */
const ACEITE = "2026-12-23", PRIVACIDADE = "https://nervia.com.br/karaoke/privacidade";
function comAceite(seguir) {
  if (guarda.ler("aceite", "") === ACEITE) return seguir();
  $("entrada").hidden = true; $("aceite").hidden = false;
  if (APP) { $("lerPriv").hidden = false; if (window.qrcode) { const q = qrcode(0, "M"); q.addData(PRIVACIDADE); q.make(); $("qrPriv").innerHTML = q.createSvgTag({ cellSize: 4, margin: 2, scalable: true }); } }
  $("bAceito").onclick = () => { guarda.gravar("aceite", ACEITE); $("aceite").hidden = true; seguir(); };
  $("bAceito").focus();
}
/** Quem chega sem chave fala com a Nervia (pedido do Marco, 23/12/2026): link no navegador, QR code na TV. */
const ZAP = CFG.CONTATO?.whatsapp || "5521966869374";
const linkZap = (motivo) => `https://wa.me/${ZAP}?text=` + encodeURIComponent(`Olá! Quero usar o NVKaraoke e preciso de uma chave de liberação.${motivo ? `\nNa tela apareceu: ${motivo}` : ""}\nAparelho: ${APP ? "app na TV" : "navegador"}\nMeu nome: `);
function pedirChave(motivo) {
  const link = linkZap(motivo); document.querySelectorAll("[data-zap]").forEach((a) => { a.href = link; });
  $("numZap").textContent = ZAP.replace(/^55(\d\d)(\d{5})(\d{4})$/, "($1) $2-$3");
  $("txtQr").hidden = !window.qrcode;
  if (window.qrcode) { const q = qrcode(0, "L"); q.addData(`https://wa.me/${ZAP}?text=` + encodeURIComponent(`Olá! Quero uma chave do NVKaraoke${APP ? " para a TV" : ""}.`)); q.make(); $("qrZap").innerHTML = q.createSvgTag({ cellSize: 4, margin: 2, scalable: true }); }
}
async function comChave(abrir) {
  $("pedir").hidden = true;
  $("entrada").hidden = true; $("trava").hidden = false; $("fChave").hidden = true; $("tMsg").textContent = "Conferindo a liberação deste aparelho…";
  const entrar = () => { $("trava").hidden = true; abrir(); setInterval(async () => { const r = await conferirChave(); if (!r.ok && !r.rede && T?.fase !== "cantando") location.reload(); }, 36e5); };
  const c = await conferirChave();
  if (c.ok) return entrar();
  $("tMsg").textContent = c.mensagem || "Este aparelho ainda não está liberado."; $("fChave").hidden = false;
  if (c.rede) { $("bChave").textContent = "Tentar de novo"; $("chave").hidden = true; } else { $("bChave").textContent = "Liberar este aparelho"; $("chave").hidden = false; $("chave").focus(); pedirChave(c.mensagem); $("pedir").hidden = false; }
  $("fChave").onsubmit = async (e) => {
    e.preventDefault(); if (c.rede) return comChave(abrir);
    $("bChave").disabled = true; let r;
    try { r = await chamar("kar_ativar", { p_codigo: $("chave").value, p_token: aparelho() }); } catch { r = { mensagem: "Sem conexão. Confira a internet e tente de novo." }; }
    $("bChave").disabled = false;
    if (!r.ok) { $("tMsg").textContent = r.mensagem; if ("ok" in r) pedirChave(r.mensagem); return; }
    guarda.gravar("liberado", Date.now()); avisar("Aparelho liberado. Boa festa!"); entrar();
  };
}

/* ---------- TV ---------- */
const CHAMADA_S = 25, NOTA_S = 18;   // tempo de ouvir o começo da música, ligar o microfone e de a plateia dar as estrelas
let T, player, tentativas, tocando = null, relogio, abaTv = "Fila", painelTv, vigia, palmasVistas = new Set();
function abrirTv(nova) {
  const g = nova ? null : guarda.ler("tv", null);
  T = { sala: g?.sala || Array.from(crypto.getRandomValues(new Uint8Array(6)), (b) => LETRAS[b % 32]).join(""), fila: g?.fila || [], hist: g?.hist || [], atual: null, fase: "espera", pausado: false, palmas: 0, resta: 0, nota: 0, voz: null, votos: new Map(), semLetra: guarda.ler("semletra", []) };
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
  if (APP) { $("versaoApp").textContent = `Versão ${VERSAO_APP} · `; avisarApp10(); renovarSozinha(); }
}
/** O botão Início da TV só esconde o app: a página de antes de uma correção continuava aberta (23/12/2026). Ao voltar, e de
 *  meia em meia hora, compara os arquivos do site e recarrega se mudou, nunca no meio de uma música ou digitação. */
async function renovarSozinha() {
  const marca = async () => { try { const e = await Promise.all(["/karaoke/", "/karaoke/karaoke.js"].map(async (u) => (await fetch(u, { method: "HEAD", cache: "no-store" })).headers.get("etag"))); return e.every(Boolean) ? e.join() : null; } catch { return null; } };
  const minha = await marca(); if (!minha) return;
  const conferir = async (voltou) => {
    if (document.hidden) return;
    const agora = await marca();
    if (agora && agora !== minha && T.fase === "espera" && !teclas && (voltou || abaTv === "Fila")) location.reload();
  };
  document.addEventListener("visibilitychange", () => conferir(true)); setInterval(conferir, 30 * 60000);
}
/** O app 1.0 não sabe se atualizar: a página avisa, uma vez por dia. Da 1.1 em diante quem pergunta é o app. */
async function avisarApp10() {
  if (VERSAO_APP !== "1.0" || guarda.ler("avisoapp", 0) > Date.now() - 864e5) return;
  try { const v = await (await fetch("/nvkaraoke.json", { cache: "no-cache" })).json(); if (!(v.codigo > 1)) return;
    guarda.gravar("avisoapp", Date.now());
    alert(`Existe uma versão nova do NVKaraoke: ${v.nome}.\n\nPara instalar, abra o Downloader e digite nervia.com.br/nvkaraoke.apk. A chave continua valendo.\n\nDa próxima vez o próprio app atualiza.`);
  } catch { /* sem rede: avisa outro dia */ }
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
/** Plateia: um voto de 1 a 5 estrelas por celular. */
const plateia = () => { const v = [...T.votos.values()]; return v.length ? { m: Math.round(v.reduce((a, b) => a + b, 0) / v.length * 10) / 10, n: v.length } : null; };
const estrelas = (p) => "★ " + p.m.toFixed(1).replace(".", ",").replace(",0", "");
/** Quem canta: o celular que pediu ou, na música pedida pela TV, o que ligou o microfone. */
const cantor = () => T.voz?.pid || T.atual?.pid;
function publicar() {
  if (!T) return;
  mandar({ t: "estado", fila: T.fila.map(resumo), atual: T.atual && { ...resumo(T.atual), video: tocando }, semLetra: T.semLetra, fase: T.fase, pausado: T.pausado, nota: T.nota, sorte: T.sorte, vozPid: T.voz?.pid || null, plateia: T.fase === "nota" ? plateia() : null, hist: T.hist.slice(-60).map(({ nome, titulo, nota, plateia }) => ({ nome, titulo, nota, plateia })) });
}
function mudou() {
  guarda.gravar("tv", { sala: T.sala, fila: T.fila, hist: T.hist, atual: T.atual });
  publicar(); desenharTv();
}
const doDono = (m) => !!T.atual && T.atual.k === m.k && !!m.pid && m.pid === cantor();
/** Palmas na faixa colada embaixo do vídeo por 5 s: o YouTube não deixa pôr nada por cima do player. */
let somePalmas; const aplaudindo = new Set();
function fimPalmas() { clearTimeout(somePalmas); aplaudindo.clear(); $("bPalmas").hidden = true; }
function mostrarPalmas(nome) {
  if (nome) aplaudindo.add(nome);
  const ns = [...aplaudindo], q = ns.length > 3 ? `${ns.slice(0, 2).join(", ")} e mais ${ns.length - 2}` : ns.join(", ").replace(/, ([^,]*)$/, " e $1");
  $("pQuem").textContent = `Palmas para ${T.atual.nome}!`; $("pDe").textContent = (q ? `De ${q} · ` : "") + (T.palmas === 1 ? "1 palma" : T.palmas + " palmas");
  $("bPalmas").hidden = false; clearTimeout(somePalmas); somePalmas = setTimeout(fimPalmas, 5000);
}
function ouvirTv(m) {
  if (m.t === "oi") publicar();
  else if (m.t === "pedir") entrarNaFila(m);
  else if (m.t === "tirar") { const i = T.fila.findIndex((f) => f.k === m.k && f.pid === m.pid); if (i >= 0) { T.fila.splice(i, 1); mudou(); } }
  // só a TV e o dono da música (quem pediu, ou quem ligou o microfone numa pedida pela TV) mexem no que está tocando
  else if (m.t === "pausa") { if (doDono(m)) pausar(); }
  else if (m.t === "pular") { if (doDono(m)) pular(); }
  else if (m.t === "semletra") { if (doDono(m) && tocando === m.id) semLetra(); }
  else if (m.t === "voz" && T.atual?.k === m.k && (T.fase === "chamando" || T.fase === "cantando")) {
    const pid = txt(m.pid, 32); if (!pid || (T.atual.pid !== "tv" && T.atual.pid !== pid) || (T.voz && T.voz.pid !== pid)) return;
    const novo = !T.voz; T.voz = { pid, nota: Math.max(60, Math.min(100, Math.round(Number(m.nota)) || 60)), seg: Math.max(0, Number(m.seg) || 0) };
    if (novo) { T.votos.delete(pid); publicar(); barraTv(); }
  }
  else if (m.t === "estrelas" && T.atual?.k === m.k && (T.fase === "cantando" || T.fase === "nota")) {
    const pid = txt(m.pid, 32), n = Number(m.n); if (!pid || pid === cantor() || ![1, 2, 3, 4, 5].includes(n) || T.votos.get(pid) === n || (T.votos.size >= 200 && !T.votos.has(pid))) return;
    T.votos.set(pid, n); if (T.fase === "nota") { T.hist.at(-1).plateia = plateia(); mostrarPlateia(); mudou(); }
  }
  else if (m.t === "palmas" && T.fase === "cantando" && (!m.musica || m.musica === T.atual.k) && !palmasVistas.has(m.k)) { palmasVistas.add(m.k); const n = Math.min(15, Math.max(0, Math.round(Number(m.n)) || 0)); if (n) { T.palmas += n; barraTv(); mostrarPalmas(txt(m.nome, 30)); } }
}
function entrarNaFila(m) {
  if (!idOk(m.id) || !/^[0-9a-f]{16}$/.test(m.k || "")) return;
  if (T.fila.some((f) => f.k === m.k) || T.atual?.k === m.k || T.hist.some((h) => h.k === m.k)) return publicar();
  if (T.fila.length >= 100) return;
  T.fila.push({ k: m.k, id: m.id, titulo: txt(m.titulo, 120) || "Música", canal: txt(m.canal, 80), nome: txt(m.nome, 30) || "Convidado", pid: txt(m.pid, 32), alt: (Array.isArray(m.alt) ? m.alt : []).filter(idOk).slice(0, 4) });
  if (T.fase === "espera") proximo(); else mudou();
}
function mostrar(q) {
  // na chamada o vídeo já toca, em tamanho menor, para o cantor ouvir o começo (pedido do Marco, 23/12/2026); nada fica por cima dele
  const previa = q === "aChama";
  for (const id of ["video", "aEspera", "aChama", "aNota"]) $(id).hidden = id !== q && !(previa && id === "video");
  $("video").parentElement.classList.toggle("previa", previa);
  if (q !== "video" && !previa && player?.pauseVideo) player.pauseVideo();
}
function contar(seg, passo, fim) {
  clearInterval(relogio); T.resta = seg; passo(seg);
  relogio = setInterval(() => { if (T.pausado) return; T.resta--; if (T.resta <= 0) { clearInterval(relogio); fim(); } else passo(T.resta); }, 1000);
}
function proximo() {
  clearInterval(relogio); clearTimeout(vigia);
  tocando = null; T.atual = T.fila.shift() || null; T.pausado = false; T.palmas = 0; T.voz = null; T.votos.clear(); palmasVistas.clear(); fimPalmas();
  if (!T.atual) { T.fase = "espera"; mostrar("aEspera"); return mudou(); }
  T.fase = "chamando"; mostrar("aChama");
  $("cNome").textContent = T.atual.nome; $("cMusica").textContent = T.atual.titulo;
  $("cMic").textContent = T.atual.pid === "tv" ? "Quer nota para a voz? Ligue o microfone no seu celular." : "Ligue o microfone no seu celular e segure perto da boca.";
  contar(CHAMADA_S, (s) => { $("cJa").textContent = `Cantar agora (${s})`; }, cantar);
  const v = comLetra(T.atual) || T.atual;   // todas marcadas e pediram assim mesmo: toca
  tentativas = [v.id, ...(v.alt || [])]; mudou(); tocar();
}
const noVideo = () => T.fase === "chamando" || T.fase === "cantando";
function cantar() {
  if (T.fase !== "chamando") return;
  clearInterval(relogio); T.fase = "cantando"; T.pausado = false; mostrar("video"); mudou();
  if (player?.seekTo) { player.seekTo(0, true); player.playVideo(); }   // do começo, agora valendo
}
const MOTIVO = { 100: "foi apagado do YouTube", 101: "só toca dentro do YouTube", 150: "só toca dentro do YouTube" };
async function tocar(cod) {
  const k = T.atual?.k, id = tentativas.shift();
  if (!id) { avisar(`O vídeo de "${T.atual.titulo}" ${MOTIVO[cod] || `deu erro no YouTube (código ${cod})`}. Peça outra versão.`, true); return proximo(); }
  tocando = id; publicar();
  try { await apiPronta; } catch { return; }
  if (!noVideo() || T.atual?.k !== k) return;
  if (player?.loadVideoById) player.loadVideoById(id);
  else player = new YT.Player("player", { width: "100%", height: "100%", videoId: id, playerVars: { autoplay: 1, playsinline: 1, rel: 0, hl: "pt", origin: location.origin, ...(APP ? { widget_referrer: "https://br.com.nervia.karaoke" } : {}) },
    events: {
      onReady: (e) => { if (noVideo()) e.target.playVideo(); },
      onError: (e) => { if (noVideo()) tocar(e.data); },
      onStateChange: (e) => {
        if (e.data === 1) clearTimeout(vigia);
        if (T.fase !== "cantando") return;
        if (e.data === 0) return darNota();
        const p = e.data === 2; if ((p || e.data === 1) && p !== T.pausado) { T.pausado = p; mudou(); }
      } } });
  clearTimeout(vigia); vigia = setTimeout(() => { if (noVideo()) avisar(APP ? "Se o vídeo não começou, abra o Ponteiro e clique no play dele." : "Se o vídeo não começou, clique no play dele.", true); }, 12000);
}
/** O vídeo não mostra a letra: guarda para não oferecer de novo e troca pela próxima versão. */
function semLetra() {
  if (!noVideo() || !tocando) return;
  if (!T.semLetra.includes(tocando)) { T.semLetra = [...T.semLetra, tocando].slice(-100); guarda.gravar("semletra", T.semLetra); }
  tentativas = tentativas.filter((id) => !T.semLetra.includes(id)); painelTv = null;
  if (tentativas.length) { avisar("Trocando por outra versão."); T.pausado = false; mudou(); return tocar(); }
  avisar(`Não tenho outra versão de "${T.atual.titulo}" com letra. Peça outra música.`, true); proximo();
}
function pausar() {
  if (T.fase !== "cantando" || !player?.getPlayerState) return;
  if (player.getPlayerState() === 2) player.playVideo(); else player.pauseVideo();
}
function pular() {
  if (T.fase === "cantando" && player?.getDuration) { const d = player.getDuration(); if (d && player.getCurrentTime() / d > 0.6) return darNota(); }
  proximo();
}
/** Nota da voz: vem do microfone do celular de quem canta. Sem microfone (ou se ele não ouviu 5 s de voz), é a nota da sorte: 72 a 95. */
function darNota() {
  clearTimeout(vigia);
  T.sorte = !(T.voz?.seg >= 5);
  T.nota = T.sorte ? 72 + crypto.getRandomValues(new Uint8Array(1))[0] % 24 : T.voz.nota; T.fase = "nota"; mostrar("aNota");
  T.hist.push({ k: T.atual.k, nome: T.atual.nome, titulo: T.atual.titulo, nota: T.nota, plateia: plateia() }); T.hist = T.hist.slice(-200);
  $("nTipo").textContent = T.sorte ? "Nota da sorte (sem microfone)" : "Nota da voz"; mostrarPlateia();
  $("nQuem").textContent = `${T.atual.nome} · ${T.atual.titulo}`;
  $("nFrase").textContent = T.nota >= 95 ? "Já pode gravar o disco de Natal!" : T.nota >= 88 ? "O vizinho pediu bis!" : T.nota >= 80 ? "Mandou bem demais!" : "Valeu a coragem! A próxima é sua.";
  const alvo = T.nota; let n = 0; const sobe = setInterval(() => { n = Math.min(alvo, n + 3); $("nNum").textContent = n; if (n >= alvo) clearInterval(sobe); }, 45);
  T.pausado = false; mudou(); contar(NOTA_S, () => {}, proximo);
}
function mostrarPlateia() {
  const p = plateia(), cheias = p ? Math.round(p.m) : 0;
  $("nMedia").textContent = p ? p.m.toFixed(1).replace(".", ",") : "–";
  $("nEstrelas").textContent = "★".repeat(cheias) + "☆".repeat(5 - cheias);
  $("nVotos").textContent = (p ? (p.n === 1 ? "1 voto" : p.n + " votos") : "Dê as suas estrelas pelo celular") + (T.palmas ? ` · ${T.palmas} palmas` : "");
}
function barraTv() {
  $("tv").classList.toggle("cantando", T.fase === "cantando");   // letra maior enquanto canta
  const a = T.atual;
  $("bNome").textContent = a ? a.nome : "NVKaraoke";
  $("bMusica").textContent = a ? a.titulo + (T.voz && T.fase !== "nota" ? " · microfone ligado" : "") + (T.palmas ? ` · ${T.palmas} palmas` : "") : "Escolha uma música para começar";
  $("bPausa").hidden = T.fase !== "cantando"; $("bPausa").textContent = T.pausado ? "Continuar" : "Pausar"; $("bPula").hidden = !a; $("bLetra").hidden = !noVideo();
  $("bPonteiro").hidden = $("bPainel").hidden = !APP || T.fase !== "cantando";
}
function desenharTv() {
  barraTv();
  abas($("abasTv"), ["Fila", "Escolher", "Notas"], abaTv, (n) => { abaTv = n; desenharTv(); if (!APP && n === "Escolher" && innerHeight < document.documentElement.scrollHeight) $("abasTv").scrollIntoView(); });
  $("tv").classList.toggle("escolhendo", abaTv === "Escolher");
  const c = $("corpoTv");
  if (abaTv === "Escolher") {
    if (!painelTv) {
      const nome = el("input", { "aria-label": "Quem vai cantar", placeholder: "Quem vai cantar?", maxlength: "30", autocapitalize: "words" });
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
  } else if (abaTv === "Notas") c.replaceChildren(listaCantadas(T.hist), ...(T.semLetra.length ? [el("button", { onclick: () => { T.semLetra = []; guarda.gravar("semletra", []); painelTv = null; mudou(); avisar("Os vídeos marcados voltaram para as listas."); } }, `Mostrar de novo os vídeos marcados sem letra (${T.semLetra.length})`)] : []), ...(APP ? [el("button", { onclick: festaNova }, "Começar festa nova"), VERSAO_APP !== "1.0" ? el("button", { id: "bAtualizar" }, "Procurar atualização") : null].filter(Boolean) : []));
  else c.replaceChildren(T.fila.length ? el("ul", {}, ...T.fila.map((f, i) => el("li", {}, el("span", { class: "n" }, String(i + 1)),
    el("div", { class: "t" }, el("b", {}, f.nome), el("span", { class: "fraco pq" }, f.titulo)),
    i ? el("button", { "aria-label": `Subir ${f.nome}`, onclick: () => { T.fila.splice(i - 1, 0, T.fila.splice(i, 1)[0]); mudou(); } }, "↑") : null,
    el("button", { "aria-label": `Tirar ${f.nome} da fila`, onclick: () => { T.fila.splice(i, 1); mudou(); } }, "✕")))) : el("div", { class: "vazio" }, "A fila está vazia. Peça pelo celular ou em Escolher."));
}
$("cJa").onclick = cantar; $("bPausa").onclick = pausar; $("bPula").onclick = pular; $("bLetra").onclick = semLetra;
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
  if (m.atual?.k !== E?.atual?.k || m.fase !== "cantando") soltarPalmas();
  E = m; ultimoEstado = Date.now(); situacao("Ligado na TV"); clearTimeout(semTv); semTv = setTimeout(() => { situacao("A TV não está respondendo"); desligarMic(); }, 60000);
  if (mic && !(m.atual?.k === mic.k && (m.fase === "chamando" || m.fase === "cantando") && (!m.vozPid || m.vozPid === pid))) desligarMic();
  if (m.fase === "nota" && voto?.k === m.atual?.k && !voto.de) { voto.de = true; mandar({ t: "estrelas", k: voto.k, pid, n: voto.n }); }   // reforço: o voto dado durante a música pode ter se perdido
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
  const b = $("palma"), musica = E.atual.k;
  palmas++; b.classList.add("on"); b.textContent = palmas === 1 ? "👏 1 palma" : `👏 ${palmas} palmas`;
  if (mandaPalmas) return;
  mandaPalmas = setTimeout(() => { mandar({ t: "palmas", k: uid(), musica, n: palmas, nome }); soltarPalmas(); }, 1000);
}
/** O botão volta ao normal depois de enviar e quando a música muda (palma não enviada não passa para a próxima). */
function soltarPalmas() {
  clearTimeout(mandaPalmas); mandaPalmas = null; palmas = 0;
  const b = $("palma"); if (b) { b.classList.remove("on"); b.textContent = "👏 Bater palmas"; }
}
/* microfone de quem canta: a voz é medida aqui no celular (voz.js) e só os pontos vão para a TV */
let mic = null, ligandoMic = false, voto = null, telaPresa;
const PASSO = 0.1;
async function ligarMic() {
  const k = E?.atual?.k; if (!k || mic || ligandoMic) return;
  if (!navigator.mediaDevices?.getUserMedia) return avisar("Este navegador não usa o microfone. Abra pelo Chrome ou pelo Safari.", true);
  ligandoMic = true;
  const Ctx = window.AudioContext || window.webkitAudioContext, ctx = new Ctx(); ctx.resume?.();   // dentro do toque: o iPhone exige
  let som;
  try { som = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false } }); }
  catch (e) { ligandoMic = false; ctx.close(); return avisar(e.name === "NotAllowedError" ? "O microfone não foi liberado neste celular. Libere nas permissões do navegador ou cante valendo a nota da sorte." : "Não consegui abrir o microfone. Feche outros apps que usam o microfone e tente de novo.", true); }
  ligandoMic = false;
  if (E?.atual?.k !== k || !["chamando", "cantando"].includes(E.fase)) { som.getTracks().forEach((x) => x.stop()); ctx.close(); return; }
  const an = ctx.createAnalyser(); an.fftSize = 2048; ctx.createMediaStreamSource(som).connect(an);
  const x = new Float32Array(an.fftSize), j = KARAOKE_VOZ.juiz(PASSO); let n = 0;
  const enviar = () => mandar({ t: "voz", k, pid, nota: j.nota(), seg: Math.round(j.segundos()) });
  mic = { k, som, ctx, enviar, tempo: setInterval(() => {
    if (ctx.state !== "running") { ctx.resume?.(); return; }
    an.getFloatTimeDomainData(x);
    const conta = E?.fase === "cantando" && !E.pausado, r = conta ? j.ouvir(x, ctx.sampleRate) : { db: KARAOKE_VOZ.volume(x), cantou: false };
    const m = $("medidor"); if (m) { m.value = Math.max(0, Math.min(100, (r.db + 60) * 1.8)); $("ouvindo").textContent = !conta ? "Microfone ligado. Espere a música." : r.cantou ? "Ouvindo a sua voz!" : "Cante perto do celular."; }
    if (++n % 30 === 0) enviar();
  }, PASSO * 1000) };
  som.getTracks()[0].onended = () => { desligarMic(); avisar("O microfone parou. Ligue de novo.", true); };
  navigator.wakeLock?.request("screen").then((w) => { if (mic) telaPresa = w; else w.release(); }).catch(() => {});
  enviar(); desenharCel();
}
function desligarMic() {
  if (!mic) return; clearInterval(mic.tempo); mic.som.getTracks().forEach((x) => { x.onended = null; x.stop(); }); mic.ctx.close(); mic = null;
  telaPresa?.release(); telaPresa = null; telaAgora = "";
}
function darEstrelas(n) { voto = { k: E.atual.k, n, de: E.fase === "nota" }; mandar({ t: "estrelas", k: voto.k, pid, n }); avisar(n === 1 ? "1 estrela enviada." : n + " estrelas enviadas."); desenharCel(); }
let telaAgora = "";
function desenharCel() {
  const a = E?.atual, c = $("agora"), chave = JSON.stringify([a?.k, a?.video, E?.fase, E?.pausado, E?.nota, E?.vozPid, E?.plateia, !!mic, voto]);
  if (chave !== telaAgora) {
    telaAgora = chave;
    if (!a) c.replaceChildren(el("b", {}, "O palco está livre"), el("span", {}, "Escolha uma música e cante agora."));
    else {
      const meu = E.vozPid ? E.vozPid === pid : a.pid === pid;
      c.replaceChildren(el("div", {}, el("span", { class: "fraco pq" }, E.fase === "nota" ? "Terminou de cantar" : E.fase === "chamando" ? "Subindo ao palco" : "Cantando agora"), el("br"), el("b", {}, a.nome), el("br"), a.titulo));
      if (E.fase === "nota") c.append(el("b", {}, `${E.sorte ? "Nota da sorte" : "Nota da voz"}: ${E.nota}`), el("span", {}, E.plateia ? `Plateia: ${estrelas(E.plateia)} (${E.plateia.n === 1 ? "1 voto" : E.plateia.n + " votos"})` : "A plateia ainda não votou."));
      if (E.fase !== "nota" && mic) c.append(el("div", { class: "mic" }, el("b", { id: "ouvindo", role: "status" }, "Microfone ligado."), el("meter", { id: "medidor", min: "0", max: "100", value: "0", "aria-label": "Volume da voz" }), el("span", { class: "fraco pq" }, "Segure perto da boca e deixe esta tela aberta.")));
      else if (E.fase !== "nota" && (meu || (a.pid === "tv" && !E.vozPid))) c.append(el("div", { class: "mic" }, el("button", { id: "bMic", class: "forte", onclick: ligarMic }, meu ? "Ligar o microfone" : "Sou eu que vou cantar: ligar o microfone"), el("span", { class: "fraco pq" }, "Dá a nota da sua voz. O som não é gravado nem sai do celular.")));
      if (E.fase !== "chamando" && !meu) c.append(el("div", {}, el("span", { class: "fraco pq" }, "Quantas estrelas vale o cantor?"), el("div", { class: "estrelas" }, ...[1, 2, 3, 4, 5].map((n) => el("button", { "aria-label": n === 1 ? "1 estrela" : n + " estrelas", "aria-pressed": String(voto?.k === a.k && voto.n === n), class: voto?.k === a.k && n <= voto.n ? "on" : "", onclick: () => darEstrelas(n) }, "★")))));
      if (E.fase === "cantando") c.append(meu ? el("span", {}, "É você! Olhe para a TV e solte a voz.") : el("button", { id: "palma", onclick: baterPalma }, "👏 Bater palmas"),
        ...(meu ? [el("div", { class: "linha" }, el("button", { onclick: () => mandar({ t: "pausa", k: a.k, pid }) }, E.pausado ? "Continuar" : "Pausar"), el("button", { onclick: () => { if (confirm("Pular a sua música?")) mandar({ t: "pular", k: a.k, pid }); } }, "Pular"), el("button", { onclick: () => { if (confirm("O vídeo não mostra a letra? A TV troca por outra versão.")) mandar({ t: "semletra", k: a.k, pid, id: a.video }); } }, "Sem letra"))] : []));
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
/** Teclado da própria página. O do Fire TV confirmava com "Avançar" e reabria vazio, sem saída (23/12/2026, na TV do Marco).
 *  Fica na coluna ao lado: nada pode cobrir o player do YouTube. */
let teclas = null;
function abrirTeclado(campo) {
  if (teclas) return;
  const nomes = campo.autocapitalize === "words", ehChave = campo.id === "chave", max = campo.maxLength > 0 ? campo.maxLength : 100;
  let v = nomes ? "" : campo.value;   // nome começa vazio: quase sempre é outra pessoa (os já usados viram botões)
  const visor = el("div", { class: "tcv", role: "status" });
  const mostrarV = () => { visor.textContent = (ehChave ? v.toUpperCase() : v) + "▏"; };
  const por = (l) => { if (v.length < max) v += nomes && /(^|\s)$/.test(v) ? l.toUpperCase() : l; mostrarV(); };
  const apagar = () => { v = v.slice(0, -1); mostrarV(); };
  const fechar = () => {
    teclas.remove(); teclas = null; $("tv").classList.remove("digitando");
    if (T?.fase === "cantando") $("tv").classList.add("painel");   // a música começou enquanto digitava: a coluna continua aberta
    campo.focus();
  };
  const pronto = () => { fechar(); campo.value = v.trim(); campo.dispatchEvent(new Event("input")); campo.form.querySelector("button:not([type=button])").click(); };
  const linhas = ["1234567890", "qwertyuiop", "asdfghjklç", "zxcvbnm-&'", ...(ehChave ? [] : ["áãâéêíóõôú"])];
  const jaCantaram = nomes ? [...new Set([T.atual, ...T.fila, ...T.hist].filter(Boolean).map((f) => f.nome))].slice(0, 4) : [];
  teclas = el("div", { class: "tc", role: "dialog", "aria-label": "Teclado" }, el("b", {}, campo.getAttribute("aria-label")), visor,
    jaCantaram.length ? el("div", { class: "tcn" }, ...jaCantaram.map((n) => el("button", { class: "corta", onclick: () => { v = n; pronto(); } }, n))) : null,
    el("div", { class: "tcl" }, ...linhas.flatMap((l) => [...l]).map((l) => el("button", { "aria-label": "Letra " + l, onclick: () => por(l) }, l.toUpperCase()))),
    el("div", { class: "tcf" }, el("button", { onclick: () => por(" ") }, "Espaço"), el("button", { onclick: apagar }, "Apagar"), el("button", { onclick: () => { v = ""; mostrarV(); } }, "Limpar")),
    el("div", { class: "tcf" }, el("button", { onclick: fechar }, "Cancelar"), el("button", { class: "forte", onclick: pronto }, "Pronto")));
  teclas.addEventListener("keydown", (e) => {   // teclado de verdade ligado na TV
    if (e.ctrlKey || e.altKey || e.metaKey) return;
    if (e.key === "Backspace") apagar(); else if (e.key === "Enter") pronto(); else if (e.key === "Escape") fechar(); else if (e.key.length === 1) por(e.key); else return;
    e.preventDefault();
  });
  mostrarV(); $("tv").classList.add("digitando"); (campo.closest(".lado") || $("trava")).append(teclas);
  teclas.querySelector(".tcl button:nth-child(11)").focus();
}
/** O app chama karaokeTecla(nome). Volta "ponteiro" para clicar dentro do vídeo. */
function controleRemoto() {
  document.addEventListener("focusin", (e) => { if (e.target.matches("button,input")) ultimo = { r: e.target.getBoundingClientRect(), c: chave(e.target) }; });
  document.addEventListener("click", (e) => { if (e.target.matches("#tv input,#trava input")) abrirTeclado(e.target); });
  let ultimo = null;   // onde estava o foco: a tela é redesenhada a cada pedido dos celulares
  const alvos = () => [...document.querySelectorAll(teclas ? ".tc button" : "#tv button, #tv input, #aceite button, #trava button, #trava input")].filter((e) => !e.disabled && e.getClientRects().length);
  const chave = (e) => e.id || e.getAttribute("aria-label") || e.textContent;
  const focar = (e) => { if (!e) return; e.focus({ preventScroll: true }); e.scrollIntoView({ block: "nearest", inline: "nearest" }); ultimo = { r: e.getBoundingClientRect(), c: chave(e) }; };
  const vao = (a1, a2, b1, b2) => Math.max(0, b1 - a2, a1 - b2);
  function repor() {
    // só leitura: o teclado do sistema da TV não pode abrir (ver abrirTeclado)
    for (const c of document.querySelectorAll("#tv input:not([readonly]), #trava input:not([readonly])")) c.readOnly = true;
    const vs = alvos(); if (vs.includes(document.activeElement)) return;
    const r = ultimo?.r, ja = vs.find((e) => e.id === "cJa");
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
    if (a.id === "bAtualizar") return "atualizar";   // o app confere, pergunta e instala
    a.click(); repor();
    const d = document.activeElement;   // escolheu a música sem dizer quem canta: já abre o teclado no nome
    if (d !== a && d.matches("input") && !a.closest(".tc")) abrirTeclado(d);
    return "";
  };
  new MutationObserver(repor).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["hidden", "class"] });
  repor();
}

/* ---------- entrada ---------- */
const codigoOk = (c) => /^[A-HJ-NP-Z2-9]{6}$/.test(c);
pedirChave();
$("abrirTv").onclick = () => comAceite(() => comChave(() => abrirTv(false)));
function festaNova() {
  if (!confirm("Começar uma festa nova? A fila, as notas e o código atuais deixam de valer.")) return;
  if (T) { T = null; try { localStorage.removeItem("karaoke-tv"); } catch { /* sem armazenamento */ } return location.reload(); }
  comAceite(() => comChave(() => abrirTv(true)));
}
$("novaFesta").onclick = festaNova;
if (guarda.ler("tv", null)) { $("abrirTv").textContent = "Continuar a festa"; $("novaFesta").hidden = false; }
$("fEntrar").onsubmit = (e) => { e.preventDefault(); const c = $("codigo").value.trim().toUpperCase(); if (!codigoOk(c)) return avisar("O código tem 6 letras e números, como aparece na TV.", true); history.replaceState(null, "", "#" + c); comAceite(() => abrirCelular(c)); };
const doLink = location.hash.slice(1).toUpperCase();
if (APP) {
  document.body.classList.add("app"); $("bCheia").hidden = true;
  $("bPainel").onclick = () => { $("tv").classList.toggle("painel"); };
  document.querySelectorAll("[data-priv]").forEach((a) => { a.textContent = "Privacidade: nervia.com.br/karaoke/privacidade"; });
  comAceite(() => comChave(() => abrirTv(false))); controleRemoto();
} else if (codigoOk(doLink)) comAceite(() => abrirCelular(doLink));
window.addEventListener("hashchange", () => { if (codigoOk(location.hash.slice(1).toUpperCase())) location.reload(); });
