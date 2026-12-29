// Monitor de Links 1.5 — estado do equipamento (modelo aprovado pelo Marco em 25/12/2026): tráfego de internet,
// portas Ethernet e dispositivos conectados. Lê mon_estado_atual e a rpc mon_trafego_serie; quem manda é o script
// "nervia-estado" do roteador (rpc mon_estado). Usa as globais do index.html (sb, esc, situacao, LINKS, ADMIN…).
let ESTADOS = [], SERIE = [], SERIE_H = 1;
const ESTADO_VELHO_MIN = 5;
const estadoDe = id => ESTADOS.find(x => x.equipamento_id === id);
const estadoVelho = x => Date.now() - new Date(x.em) > ESTADO_VELHO_MIN * 6e4;

async function carregarSerie(equipId) {
  if (!estadoDe(equipId)) { SERIE = []; return; }
  SERIE = checar(await sb.rpc("mon_trafego_serie", { p_equip: equipId, p_horas: SERIE_H })) || [];
}

// bits por segundo → [número, unidade]
function vel(bps) {
  if (bps == null) return ["—", ""];
  const n = Number(bps), f = (v, c) => v.toLocaleString("pt-BR", { maximumFractionDigits: v < 10 ? c : 0 });
  return n >= 1e9 ? [f(n / 1e9, 2), "Gbps"] : n >= 1e6 ? [f(n / 1e6, 1), "Mbps"] : [f(n / 1e3, 0), "kbps"];
}
const velTxt = b => vel(b).join(" ").trim();
function totalTrafego(x) {
  const t = (x.trafego || []).filter(k => k.rx != null);
  return t.length ? { rx: t.reduce((s, k) => s + Number(k.rx), 0), tx: t.reduce((s, k) => s + Number(k.tx), 0) } : { rx: null, tx: null };
}

// linha resumida no cartão do Painel
function estadoResumo(e) {
  const x = estadoDe(e.id);
  if (!x || estadoVelho(x) || e.sem_contato_desde) return "";
  const t = totalTrafego(x), p = x.portas || [];
  return `<div class="esres">${t.rx != null ? `<span class="erx">↓ ${velTxt(t.rx)}</span><span class="etx">↑ ${velTxt(t.tx)}</span>` : ""}
    ${p.length ? `<span>${p.filter(q => q.r).length}/${p.length} portas</span>` : ""}${x.dispositivos != null ? `<span>${x.dispositivos} dispositivo${x.dispositivos === 1 ? "" : "s"}</span>` : ""}</div>`;
}

const IC = {
  globo: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3 3 3.5 6 3.5 9s-.5 6-3.5 9c-3-3-3.5-6-3.5-9s.5-6 3.5-9z"/>',
  rede: '<rect x="9" y="3" width="6" height="5" rx="1"/><rect x="3" y="16" width="6" height="5" rx="1"/><rect x="15" y="16" width="6" height="5" rx="1"/><path d="M12 8v4M6 16v-4h12v4"/>',
  aparelhos: '<rect x="2" y="4" width="13" height="10" rx="1.5"/><path d="M8.5 14v4M5 18h7"/><rect x="17" y="8" width="5" height="11" rx="1"/><path d="M19.5 16.5h.01"/>',
};
const ic = n => `<svg class="esic" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true">${IC[n]}</svg>`;
const RJ45 = '<svg viewBox="0 0 32 32" aria-hidden="true"><rect x="2" y="2" width="28" height="28" rx="4" fill="none" stroke="currentColor" stroke-width="2.5"/><path d="M7 8h18v12h-4v4H11v-4H7z" fill="currentColor"/><path d="M11 8v4M14.3 8v4M17.7 8v4M21 8v4" stroke="var(--surface)" stroke-width="1.5"/></svg>';

function cartaoPorta(p) {
  const num = /^ether(\d+)$/.exec(p.d || ""), rot = num ? num[1] : (p.d || p.n), v = (p.v || "").replace(/^(\d+(?:\.\d+)?)([GM])bps.*$/i, (_, n, u) => `${n.replace(".", ",")} ${u.toUpperCase()}b`);
  const sit = p.x ? "desligada na configuração" : p.r ? "com cabo conectado" + (v ? ", " + v + "ps" : "") : "sem cabo";
  return `<div class="porta${p.r ? " on" : ""}${p.x ? " des" : ""}" role="img" title="${esc(p.n)}: ${esc(sit)}" aria-label="Porta ${esc(rot)} (${esc(p.n)}): ${esc(sit)}">${RJ45}<b>${esc(rot)}</b>
    <small>${esc(p.n !== p.d ? p.n : "")}</small><small>${p.x ? "desligada" : p.r ? esc(v) : "sem cabo"}</small></div>`;
}

function graficoTrafego() {
  const passo = SERIE_H === 1 ? 6e4 : SERIE_H === 6 ? 3e5 : 9e5, fim = Date.now(), ini = fim - SERIE_H * 36e5;
  const pts = SERIE.map(s => ({ t: +new Date(s.t), rx: Number(s.rx), tx: Number(s.tx) })).filter(s => s.t >= ini - passo);
  if (pts.length < 2) return '<p class="mut">O gráfico aparece depois dos primeiros minutos de medição.</p>';
  const W = Math.max(280, Math.min(720, window.innerWidth - 66)), H = 210, L = 44, B = 24, T = 20, R = 8;
  // 4 faixas; topo "redondo" (4, 8, 12, 20, 40, 60, 100 × potência de 10), na unidade do maior valor
  const pico = Math.max(4000, ...pts.map(s => Math.max(s.rx, s.tx)));
  const un = pico >= 1e9 ? [1e9, "Gbps"] : pico >= 1e6 ? [1e6, "Mbps"] : [1e3, "kbps"], v = pico / un[0], pot = 10 ** Math.floor(Math.log10(v));
  const topo = [1, 1.2, 2, 4, 6, 8, 10].map(m => m * pot).find(m => m >= v * 1.02) || 12 * pot;
  const X = t => L + Math.max(0, (t - ini) / (fim - ini)) * (W - L - R), Y = b => T + (1 - b / un[0] / topo) * (H - T - B);
  const grupos = []; pts.forEach((s, i) => { if (!i || s.t - pts[i - 1].t > passo * 2.5) grupos.push([]); grupos.at(-1).push(s); });   // buraco = sem dados
  const linha = (g, k) => g.map((s, i) => `${i ? "L" : "M"}${X(s.t).toFixed(1)},${Y(s[k]).toFixed(1)}`).join("");
  const area = (g, k) => `${linha(g, k)}L${X(g.at(-1).t).toFixed(1)},${H - B}L${X(g[0].t).toFixed(1)},${H - B}Z`;
  const hora = t => new Date(t).toLocaleTimeString("pt-BR", { timeZone: TZ, hour: "2-digit", minute: "2-digit" });
  const nx = W < 420 ? 3 : 5;
  return `<div class="esgraf" data-ini="${ini}" data-fim="${fim}" data-l="${L / W}" data-r="${(W - R) / W}"><svg viewBox="0 0 ${W} ${H}" role="img" aria-label="Tráfego de internet: recebimento e envio">
    <defs><linearGradient id="gRx" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="var(--rx)" stop-opacity=".28"/><stop offset="1" stop-color="var(--rx)" stop-opacity=".03"/></linearGradient>
      <linearGradient id="gTx" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="var(--tx)" stop-opacity=".28"/><stop offset="1" stop-color="var(--tx)" stop-opacity=".03"/></linearGradient></defs>
    <text x="0" y="11">${un[1]}</text>
    ${[0, 1, 2, 3, 4].map(i => { const n = topo * i / 4; return `<path class="gr" d="M${L} ${Y(n * un[0]).toFixed(1)}H${W - R}"/><text x="${L - 7}" y="${(Y(n * un[0]) + 4).toFixed(1)}" text-anchor="end">${n.toLocaleString("pt-BR", { maximumFractionDigits: 2 })}</text>`; }).join("")}
    ${Array.from({ length: nx + 1 }, (_, i) => { const t = ini + (fim - ini) * i / nx; return `<text x="${X(t).toFixed(1)}" y="${H - 6}" text-anchor="${i === 0 ? "start" : i === nx ? "end" : "middle"}">${hora(t)}</text>`; }).join("")}
    ${["rx", "tx"].map(k => grupos.map(g => `<path d="${area(g, k)}" fill="url(#g${k === "rx" ? "Rx" : "Tx"})"/><path d="${linha(g, k)}" fill="none" stroke="var(--${k})" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>`).join("")).join("")}
    <path id="esCursor" class="cur" d="M0 ${T}V${H - B}" visibility="hidden"/></svg></div>
    <div class="mut" id="esPonto">Passe o mouse ou toque no gráfico para ver cada momento.</div>`;
}

// a tela do modelo: no celular, um cartão embaixo do outro; no computador, o tráfego ao lado de portas e dispositivos
function vEstado(e) {
  const s = situacao(e), x = estadoDe(e.id), ok = s[0] === "Normal";
  const cab = `<div class="escab"><div><h2>${esc(e.nome)}</h2><div class="mut">${[e.modelo ? "MikroTik " + esc(e.modelo) : "", esc(local(e.local_id).nome)].filter(Boolean).join(" • ")}</div></div>
    <span class="espil ${s[2]}"><i></i>${ok ? "Rede ativa" : esc(s[0])}</span></div>`;
  if (!x) return cab + (ADMIN ? `<div class="card esvazio noprint"><b>Tráfego, portas e dispositivos</b><p class="mut">Este roteador ainda não manda esses dados. Instale o script complementar: ele não muda o <code>nervia-monitor</code> nem troca o token.</p>
    <button class="bt pri" data-acao="scriptEstado" data-id="${e.id}">Gerar script do estado</button></div>` : "");
  const t = totalTrafego(x), velho = estadoVelho(x) || !!e.sem_contato_desde, ps = x.portas || [], ativas = ps.filter(p => p.r).length;
  const num = (cls, seta, rot, b) => { const [n, u] = velho ? ["—", ""] : vel(b); return `<div class="${cls}"><span><b aria-hidden="true">${seta}</b> ${rot}</span><strong>${n} <small>${u}</small></strong></div>`; };
  const wans = (x.trafego || []).map(k => ({ ...k, l: LINKS.find(l => l.equipamento_id === e.id && l.chave === k.k) }));
  return cab + (velho ? `<div class="aviso warn">Sem dados novos do equipamento desde ${dataHora(x.em)}. Portas e dispositivos abaixo são os do último envio.</div>` : "") + `<div class="estado${velho ? " velho" : ""}">
    <section class="card estraf"><h2>${ic("globo")}Tráfego de internet<span class="dir noprint">${[[1, "1 h"], [6, "6 h"], [24, "24 h"]].map(([h, r]) => `<button class="esper${SERIE_H === h ? " on" : ""}" data-acao="serie" data-id="${h}" aria-pressed="${SERIE_H === h}">${r}</button>`).join("")}</span></h2>
      <div class="esnum">${num("erx", "↓", "Recebimento", t.rx)}${num("etx", "↑", "Envio", t.tx)}</div>
      ${wans.length ? graficoTrafego() : '<p class="mut">O roteador não mandou a interface de nenhum link. Gere o script do estado de novo e confira o nome da interface.</p>'}
      ${wans.length > 1 && !velho ? `<div class="eswan">${wans.map(k => `<div class="lk"><span>${esc(k.l ? k.l.nome || k.k : k.k)} <span class="mut">${esc(k.i)}</span></span><span><span class="erx">↓ ${velTxt(k.rx)}</span> <span class="etx">↑ ${velTxt(k.tx)}</span></span></div>`).join("")}</div>` : ""}</section>
    <div><section class="card"><h2>${ic("rede")}Portas Ethernet<span class="dir mut">${ativas} porta${ativas === 1 ? "" : "s"} ativa${ativas === 1 ? "" : "s"}</span></h2>
      <div class="portas">${ps.map(cartaoPorta).join("") || '<span class="mut">Nenhuma porta informada.</span>'}</div></section>
    <section class="card esdisp"><span class="esap">${ic("aparelhos")}</span><div><b>Dispositivos conectados</b>${x.dispositivos != null ? `<strong>${x.dispositivos}</strong><div class="mut">com endereço entregue por este roteador</div>` : '<div class="mut">Este roteador não entrega os endereços da rede (DHCP em outro equipamento), então não dá para contar.</div>'}</div></section></div></div>`;
}

// valores do ponto mais perto do dedo/mouse
document.addEventListener("pointermove", mostrarPonto);
document.addEventListener("pointerdown", mostrarPonto);
function mostrarPonto(ev) {
  const g = ev.target.closest && ev.target.closest(".esgraf"); if (!g || !SERIE.length) return;
  const d = g.dataset, r = g.getBoundingClientRect(), fx = ((ev.clientX - r.left) / r.width - d.l) / (d.r - d.l), t = Number(d.ini) + fx * (d.fim - d.ini);
  const p = SERIE.reduce((a, b) => Math.abs(new Date(b.t) - t) < Math.abs(new Date(a.t) - t) ? b : a);
  const vb = g.querySelector("svg").viewBox.baseVal, x = vb.width * (Number(d.l) + Math.max(0, (new Date(p.t) - d.ini) / (d.fim - d.ini)) * (d.r - d.l));
  const c = $("esCursor"); c.setAttribute("transform", `translate(${x.toFixed(1)} 0)`); c.setAttribute("visibility", "visible");
  $("esPonto").innerHTML = `${dataHora(p.t)} · <span class="erx">↓ ${velTxt(p.rx)}</span> · <span class="etx">↑ ${velTxt(p.tx)}</span>`;
}

// ---------------------------------------------------------------- script complementar (equipe Nervia)
// Lê o token do "nervia-monitor" que já está no roteador: não gera token novo e não mexe no script atual.
function scriptEstado(e, wans) {
  return `# Nervia - Estado do equipamento (trafego, portas, dispositivos e aparelhos monitorados) - ${e.nome} (${local(e.local_id).nome})
# Complementa o nervia-monitor, que NAO muda. RouterOS 6 e 7. So leitura: nao altera nenhuma configuracao da rede.
#
# Os aparelhos cadastrados no Monitor (por IP) sao testados com ping a cada minuto; a lista vem do cadastro.
#
# PASSO 1 - confira os nomes das interfaces de internet (precisam ser iguais aos da lista "wans" abaixo):
# /interface print
#
# PASSO 2 - cole tudo daqui para baixo no Terminal:
/system script remove [find name="nervia-estado"]
/system script add name="nervia-estado" policy=read,write,test source={
:local url "${CFG.SUPABASE_URL}/rest/v1/rpc/mon_estado"
:local urlPing "${CFG.SUPABASE_URL}/rest/v1/rpc/mon_ping"
:local chave "${CFG.SUPABASE_ANON_KEY}"
:local wans {${wans.map(w => `"${w.chave}"="${w.iface}"`).join(";")}}
:local marca ":local token \\""
:local fonte [/system script get [find name="nervia-monitor"] source]
:local pos [:find $fonte $marca]
:local token ""
:if ([:typeof $pos] = "num") do={
  :local ini ($pos + [:len $marca])
  :set token [:pick $fonte $ini ($ini + 64)]
}
:local permit "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_. /"
:local portas ""
:foreach i in=[/interface ethernet find] do={
  :local n [/interface ethernet get $i name]
  :local limpo ""
  :for j from=0 to=([:len $n] - 1) do={
    :local c [:pick $n $j ($j + 1)]
    :if ([:typeof [:find $permit $c]] = "num") do={ :set limpo ($limpo . $c) } else={ :set limpo ($limpo . "_") }
  }
  :local d [/interface ethernet get $i default-name]
  :local r [/interface ethernet get $i running]
  :local x [/interface ethernet get $i disabled]
  :local v ""
  :if ($r) do={ :do { /interface ethernet monitor $i once do={ :set v $rate } } on-error={} }
  :if ([:len $portas] > 0) do={ :set portas ($portas . ",") }
  :set portas ($portas . "{\\"n\\":\\"" . $limpo . "\\",\\"d\\":\\"" . $d . "\\",\\"r\\":\\"" . $r . "\\",\\"x\\":\\"" . $x . "\\",\\"v\\":\\"" . $v . "\\"}")
}
:local wan ""
:foreach k,nome in=$wans do={
  :local w [/interface find name=$nome]
  :if ([:len $w] > 0) do={
    :local rx [/interface get $w rx-byte]
    :local tx [/interface get $w tx-byte]
    :if ([:len $wan] > 0) do={ :set wan ($wan . ",") }
    :set wan ($wan . "{\\"k\\":\\"" . $k . "\\",\\"i\\":\\"" . $nome . "\\",\\"rx\\":\\"" . $rx . "\\",\\"tx\\":\\"" . $tx . "\\"}")
  } else={ :log warning ("nervia-estado: interface nao encontrada: " . $nome) }
}
:local dhcp [:len [/ip dhcp-server find disabled=no]]
:local disp [:len [/ip dhcp-server lease find status="bound"]]
:local corpo ("{\\"p_token\\":\\"" . $token . "\\",\\"p_dados\\":{\\"portas\\":[" . $portas . "],\\"wan\\":[" . $wan . "],\\"dhcp\\":\\"" . $dhcp . "\\",\\"disp\\":\\"" . $disp . "\\"}}")
:if ([:len $token] = 64) do={
  :local cab ("apikey:" . $chave . ",Content-Type:application/json")
  :local resp ""
  :do {
    :local volta [/tool fetch url=$url http-method=post http-header-field=$cab http-data=$corpo output=user as-value]
    :set resp ($volta->"data")
  } on-error={ :log warning "nervia-estado: envio falhou" }
  :local p0 [:find $resp "aps:"]
  :if ([:typeof $p0] = "num") do={
    :local resto [:pick $resp ($p0 + 4) [:len $resp]]
    :local res ""
    :local s0 [:find $resto ";"]
    :while ([:typeof $s0] = "num") do={
      :local par [:pick $resto 0 $s0]
      :local igual [:find $par "="]
      :local num [:pick $par 0 $igual]
      :local alvo [:toip [:pick $par ($igual + 1) [:len $par]]]
      :local rec 0
      :do { :set rec [/ping $alvo count=3 interval=500ms] } on-error={ :set rec 0 }
      :if ([:len $res] > 0) do={ :set res ($res . ",") }
      :set res ($res . "{\\"id\\":\\"" . $num . "\\",\\"ok\\":\\"" . $rec . "\\"}")
      :set resto [:pick $resto ($s0 + 1) [:len $resto]]
      :set s0 [:find $resto ";"]
    }
    :set corpo ("{\\"p_token\\":\\"" . $token . "\\",\\"p_dados\\":{\\"a\\":[" . $res . "]}}")
    :do { /tool fetch url=$urlPing http-method=post http-header-field=$cab http-data=$corpo output=none } on-error={ :log warning "nervia-estado: envio dos aparelhos falhou" }
  }
} else={ :log warning "nervia-estado: token nao encontrado no script nervia-monitor" }
}
/system scheduler remove [find name="nervia-estado"]
/system scheduler add name="nervia-estado" interval=1m on-event="/system script run nervia-estado" policy=read,write,test start-time=startup
/system script run nervia-estado
#
# Para retirar: /system scheduler remove [find name="nervia-estado"]  e  /system script remove [find name="nervia-estado"]
`;
}
function dScriptEstado(e) {
  const ls = LINKS.filter(l => l.equipamento_id === e.id && l.ativo), x = estadoDe(e.id);
  if (!e.token_em || !e.ultimo_contato || !ls.length) return msg("err", "Primeiro instale o script do monitor neste roteador: o do estado usa o token dele e os links que ele manda.");
  abrir(`<h3>Script do estado — ${esc(e.nome)}</h3><p class="mut">Manda tráfego, portas Ethernet e nº de dispositivos, e testa os <b>aparelhos monitorados</b> cadastrados. Informe a <b>interface de internet</b> de cada link, igual está no roteador (Interfaces). Em link PPPoE ou VPN, use a interface dele (ex.: pppoe-out1).</p>
    <div class="grade">${ls.map(l => `<div><label>${esc(l.nome || l.chave)}</label><input name="w_${l.chave}" value="${esc(((x && x.trafego || []).find(k => k.k === l.chave) || {}).i || "")}" placeholder="ex.: ether1"></div>`).join("")}</div>
    <p class="mut">Link em branco fica sem tráfego. Dois links pela mesma interface: preencha só um.</p>`,
  f => {
    const ws = ls.map(l => ({ chave: l.chave, iface: String(f.get("w_" + l.chave) || "").trim() })).filter(w => w.iface);
    const ruim = ws.find(w => !/^[A-Za-z0-9_. \/-]{1,40}$/.test(w.iface));
    if (!ws.length) return msg("err", "Informe a interface de pelo menos um link.");
    if (ruim) return msg("err", `Nome de interface não aceito: ${ruim.iface}. Use letras sem acento, números, espaço, ponto, barra, - ou _.`);
    if (new Set(ws.map(w => w.iface.toLowerCase())).size < ws.length) return msg("err", "A mesma interface está em dois links: o tráfego contaria em dobro.");
    abrir(`<h3>Script do estado de ${esc(e.nome)}</h3><div class="aviso info">Copie e cole no Terminal do roteador (WinBox → New Terminal). Os dados aparecem em 1 minuto e o tráfego a partir do 2º envio.</div>
      <pre class="script" id="scriptTxt">${esc(scriptEstado(e, ws))}</pre><div class="acoes"><button type="button" class="bt pri" data-acao="copiar">Copiar script</button></div>`, null);
  }, "Gerar script");
}
