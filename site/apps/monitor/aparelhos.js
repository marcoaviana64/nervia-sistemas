// Monitor de Links 1.6 — aparelhos monitorados pelo IP (câmera, gravador, access point…). O roteador faz ping em cada
// um pelo script "nervia-estado" e manda pela rpc mon_ping. Lê mon_aparelhos e mon_aparelho_quedas; só a equipe Nervia
// cadastra. Usa as globais do index.html (sb, esc, tag, EQUIPS, ADMIN, abrir, gravar…).
let APARELHOS = [], AP_QUEDAS = [];
const AP_TIPOS = { camera: "Câmera", gravador: "Gravador (DVR/NVR)", access_point: "Access point", switch: "Switch", impressora: "Impressora",
  servidor: "Servidor", relogio: "Relógio de ponto", telefone: "Telefone", outro: "Outro" };
const AP_VELHO_MIN = 5;
const aparelhosDe = eid => APARELHOS.filter(a => a.equipamento_id === eid);

async function carregarAparelhos(desde30) {
  const [a, q] = await Promise.all([
    sb.from("mon_aparelhos").select("*").order("nome"),
    sb.from("mon_aparelho_quedas").select("id, aparelho_id, inicio, fim").or(`fim.is.null,fim.gte.${desde30}`).order("inicio", { ascending: false }).limit(500),
  ]);
  APARELHOS = a.error ? [] : a.data || []; AP_QUEDAS = q.error ? [] : q.data || [];   // complementar, como o estado
}

// situação: [texto, classe da etiqueta, detalhe]; sem medição recente nunca é "fora do ar"
function apSituacao(a) {
  const e = EQUIPS.find(x => x.id === a.equipamento_id) || {};
  if (!a.ativo) return ["Não monitorado", "t-mut", ""];
  if (!a.ultimo_em) return ["Aguardando o 1º teste", "t-mut", ""];
  if (e.sem_contato_desde || Date.now() - new Date(a.ultimo_em) > AP_VELHO_MIN * 6e4) return ["Sem informação", "t-mut", "último teste " + dataHora(a.ultimo_em)];
  if (a.status === "fora") return ["Fora do ar", "t-crit", "há " + desde(a.status_desde)];
  if (a.status === "ok") return ["No ar", "t-ok", "desde " + dataHora(a.status_desde)];
  return ["Testando", "t-mut", ""];
}
const apFora = as => as.filter(a => apSituacao(a)[0] === "Fora do ar");
const AP_ORDEM = { "Fora do ar": 0, "Sem informação": 1, "Aguardando o 1º teste": 2, "Testando": 2, "No ar": 3, "Não monitorado": 4 };

// no cartão do Painel: quantos no ar e quem está fora
function apResumo(e) {
  const as = aparelhosDe(e.id).filter(a => a.ativo && ["No ar", "Fora do ar"].includes(apSituacao(a)[0]));
  if (!as.length) return "";
  const f = apFora(as);
  return `<div class="esres"><span>${as.length - f.length}/${as.length} aparelhos no ar</span></div>${f.length ? `<div class="alerta crit">${f.length > 2 ? `${f.length} aparelhos fora do ar` : f.map(a => `${esc(a.nome)} fora do ar <span class="mut">· há ${desde(a.status_desde)}</span>`).join("<br>")}</div>` : ""}`;
}

function linhaAparelho(a) {
  const s = apSituacao(a), cls = { "t-crit": "crit", "t-ok": "ok" }[s[1]] || "";
  return `<div class="ap ${cls}"><i aria-hidden="true"></i><div class="apn"><b>${esc(a.nome)}</b><span class="mut">${esc(AP_TIPOS[a.tipo] || a.tipo)} · <span class="apip">${esc(a.ip)}</span>${ADMIN && !a.avisar ? " · sem e-mail" : ""}</span></div>
    <div class="aps">${tag(s[0], s[1])}<span class="mut">${esc(s[2])}</span></div>${ADMIN ? `<button class="lnk noprint" data-acao="editAparelho" data-id="${a.id}" aria-label="Editar ${esc(a.nome)}">editar</button>` : ""}</div>`;
}

// no detalhe do roteador
function vAparelhos(e) {
  const as = aparelhosDe(e.id).filter(a => a.ativo || ADMIN).sort((a, b) => AP_ORDEM[apSituacao(a)[0]] - AP_ORDEM[apSituacao(b)[0]] || a.nome.localeCompare(b.nome, "pt-BR"));
  if (!as.length && !ADMIN) return "";
  const at = as.filter(a => a.ativo), semTeste = at.length && at.every(a => !a.ultimo_em), noAr = at.filter(a => apSituacao(a)[0] === "No ar").length;
  const qs = AP_QUEDAS.filter(q => as.some(a => a.id === q.aparelho_id));
  return `<section class="card" id="apCard"><h2>Aparelhos monitorados${at.length ? ` <span class="mut">${noAr} de ${at.length} no ar</span>` : ""}${ADMIN ? `<span class="dir noprint"><button class="bt" data-acao="novoAparelho" data-id="${e.id}">+ Aparelho</button></span>` : ""}</h2>
    ${as.length ? `<div class="aplista">${as.map(linhaAparelho).join("")}</div>` : '<p class="mut">Acompanhe câmeras, gravadores, access points e outros aparelhos pelo IP reservado deles. O roteador testa cada um a cada minuto.</p>'}
    ${ADMIN && semTeste ? `<div class="aviso info noprint">Se em 2 minutos os aparelhos continuarem aguardando, este roteador ainda usa o script do estado antigo: <button class="lnk" data-acao="scriptEstado" data-id="${e.id}">gere o script do estado</button> e cole uma vez no Terminal. Depois disso, aparelho novo entra sozinho.</div>` : ""}
    ${as.length ? `<h3 class="aph">Quedas dos aparelhos (30 dias)</h3>${tabApQuedas(qs, false)}` : ""}</section>`;
}
function tabApQuedas(qs, comLocal) {
  if (!qs.length) return '<p class="mut">Nenhuma queda.</p>';
  return `<div class="tw"><table><tr>${comLocal ? "<th>Local · equipamento</th>" : ""}<th>Início</th><th>Aparelho</th><th>Duração</th></tr>${qs.map(q => {
    const a = APARELHOS.find(x => x.id === q.aparelho_id) || {}, e = EQUIPS.find(x => x.id === a.equipamento_id) || {};
    const dur = minTxt(((q.fim ? new Date(q.fim) : Date.now()) - new Date(q.inicio)) / 6e4), semInfo = !q.fim && apSituacao(a)[0] !== "Fora do ar";
    return `<tr>${comLocal ? `<td><b>${esc(local(e.local_id).nome)}</b><div class="mut">${esc(e.nome)}</div></td>` : ""}<td>${dataHora(q.inicio)}</td>
      <td>${esc(a.nome)}<div class="mut">${esc(a.ip)}</div></td><td>${q.fim ? dur : semInfo ? tag("sem informação agora", "t-mut") : tag("em aberto · " + dur, "t-crit")}</td></tr>`;
  }).join("")}</table></div>`;
}

// na aba Equipamentos
function vAparelhosAdmin() {
  const as = APARELHOS.slice().sort((a, b) => { const n = x => { const e = EQUIPS.find(q => q.id === x.equipamento_id) || {}; return local(e.local_id).nome + e.nome + x.nome; }; return n(a).localeCompare(n(b), "pt-BR"); });
  return `<div class="card"><h2>Aparelhos monitorados<span class="dir"><button class="bt pri" data-acao="novoAparelho" ${EQUIPS.length ? "" : "disabled"}>+ Novo aparelho</button></span></h2>
    <div class="tw"><table><tr><th>Aparelho</th><th>IP</th><th>Roteador</th><th>Situação</th><th>E-mail</th><th></th></tr>${as.map(a => { const e = EQUIPS.find(x => x.id === a.equipamento_id) || {}, s = apSituacao(a);
      return `<tr><td><b>${esc(a.nome)}</b><div class="mut">${esc(AP_TIPOS[a.tipo] || a.tipo)}</div></td><td><code>${esc(a.ip)}</code></td><td>${esc(e.nome)}<div class="mut">${esc(local(e.local_id).nome)}</div></td>
        <td>${tag(s[0], s[1])}<div class="mut">${esc(s[2])}</div></td><td>${a.avisar ? "avisa" : '<span class="mut">não avisa</span>'}</td>
        <td><button class="lnk" data-acao="editAparelho" data-id="${a.id}">editar</button><br><button class="lnk" data-acao="tiraAparelho" data-id="${a.id}">excluir</button></td></tr>`; }).join("") || '<tr><td colspan="6" class="mut">Nenhum aparelho.</td></tr>'}</table></div>
    <p class="mut">Só aparelhos com IP reservado (ou fixo) e que respondem a ping. Até 20 por roteador. O roteador precisa do script do estado gerado a partir da versão 1.6; depois disso, aparelho novo entra sozinho.</p></div>`;
}

function dAparelho(a, equipId) {
  const eid = a ? a.equipamento_id : equipId || "", sel = (v, atual) => v === atual ? "selected" : "";
  abrir(`<h3>${a ? "Editar aparelho" : "Novo aparelho"}</h3><div class="grade"><div><label>Nome</label><input name="nome" required maxlength="60" value="${a ? esc(a.nome) : ""}" placeholder="ex.: Câmera da entrada"></div>
    <div><label>IP reservado</label><input name="ip" required inputmode="decimal" autocomplete="off" value="${a ? esc(a.ip) : ""}" placeholder="ex.: 192.168.10.50"></div>
    <div><label>Tipo</label><select name="tipo">${Object.entries(AP_TIPOS).map(([v, t]) => `<option value="${v}" ${sel(v, a ? a.tipo : "camera")}>${t}</option>`).join("")}</select></div>
    <div><label>Roteador</label>${a ? `<input value="${esc((EQUIPS.find(e => e.id === eid) || {}).nome)}" disabled>` : `<select name="equip">${EQUIPS.filter(e => e.ativo).map(e => `<option value="${e.id}" ${sel(e.id, eid)}>${esc(e.nome)} — ${esc(local(e.local_id).nome)}</option>`).join("")}</select>`}</div>
    <div><label>Avisar por e-mail</label><select name="avisar"><option value="1">Sim, com 5 min fora do ar</option><option value="0" ${a && !a.avisar ? "selected" : ""}>Não</option></select></div>
    ${a ? `<div><label>Monitorar</label><select name="ativo"><option value="1">Sim</option><option value="0" ${a.ativo ? "" : "selected"}>Não</option></select></div>` : ""}</div>
    <p class="mut">Use o IP reservado no DHCP do roteador (ou fixo no aparelho): se o IP mudar, o monitor passa a olhar outro aparelho. Ele precisa responder a ping; teste antes em Tools → Ping no roteador.</p>`,
  async f => {
    const ip = f.get("ip").trim(), n = ip.split(".").map(Number), nome = f.get("nome").trim();
    if (!nome) return msg("err", "Informe o nome do aparelho.");
    if (!/^\d{1,3}(\.\d{1,3}){3}$/.test(ip) || n.some(x => x > 255)) return msg("err", "IP inválido: " + ip);
    if (!(n[0] === 10 || (n[0] === 172 && n[1] >= 16 && n[1] <= 31) || (n[0] === 192 && n[1] === 168))) return msg("err", "Use o IP interno do aparelho (10.…, 172.16 a 172.31 ou 192.168.…).");
    const d = { nome, ip: n.join("."), tipo: f.get("tipo"), avisar: f.get("avisar") === "1" };
    if (a) d.ativo = f.get("ativo") === "1"; else d.equipamento_id = f.get("equip");
    const outro = APARELHOS.find(x => x.equipamento_id === (a ? eid : d.equipamento_id) && x.ip === d.ip && (!a || x.id !== a.id));
    if (outro) return msg("err", `Esse IP já é o de "${outro.nome}" neste roteador.`);
    return gravar(a ? sb.from("mon_aparelhos").update(d).eq("id", a.id) : sb.from("mon_aparelhos").insert(d), a ? "Aparelho salvo." : "Aparelho incluído. O primeiro teste chega em até 2 minutos.");
  });
}
