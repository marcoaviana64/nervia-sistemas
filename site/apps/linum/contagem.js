// Sistema Linum 3.10 — Contagem de estoque (Dona e Estoque; pedido do Marco em 15/12/2026).
// Folha da loja para imprimir (grade cor × tamanho de cada peça, peças especiais também em grade, com o número do sistema)
// e a tela de digitação no MESMO formato. A tela só REGISTRA o que for digitado (lin_contagem_salvar), não ajusta o
// estoque; pode ser feita em etapas: digita uma parte, salva, continua outro dia na mesma contagem (uma aberta por loja).
const ctLoja = id => { const l = loja(id); return l && typeof l === "object" ? l.nome || "" : String(l || ""); };
const ctDia = x => new Date(x).toLocaleDateString("en-CA", { timeZone: TZ });
const ctHora = x => new Date(x).toLocaleTimeString("pt-BR", { timeZone: TZ, hour: "2-digit", minute: "2-digit" });
const CT = { id: null, c: null, itens: new Map(), sujo: new Map(), hora: new Map(), depois: [], dia: "", cat: "", busca: "", falta: false, dif: false };

// peças da loja: produto ativo, cor/tamanho ativo ou com peça na loja; linhas = cor (+ ★ edição), colunas = tamanhos
function ctMontar(loja) {
  const grupos = new Map();
  const prods = PRODS.filter(p => p.ativo !== false)
    .sort((a, b) => (a.referencia || "").localeCompare(b.referencia || "", "pt-BR", { numeric: true }) || (a.descricao || "").localeCompare(b.descricao || "", "pt-BR"));
  for (const p of prods) {
    const vs = VARS.filter(v => v.produto_id === p.id && (v.ativo !== false || qtd(v.id, loja) > 0 || CT.itens.has(v.id)));
    if (!vs.length) continue;
    const tams = [...new Set(vs.map(v => v.tamanho || "—"))].sort(ordemTam);
    const linhas = new Map();
    for (const v of vs) {
      const k = (v.edicao ? "★" + v.edicao.trim() + "|" : "|") + (v.cor || "—");
      if (!linhas.has(k)) linhas.set(k, { cor: v.cor || "—", ed: (v.edicao || "").trim(), cel: {} });
      linhas.get(k).cel[v.tamanho || "—"] = v;
    }
    const ls = [...linhas.values()].sort((a, b) => (a.ed ? 1 : 0) - (b.ed ? 1 : 0) || a.ed.localeCompare(b.ed, "pt-BR") || a.cor.localeCompare(b.cor, "pt-BR"));
    const g = (p.categoria || "").trim() || "Sem categoria";
    if (!grupos.has(g)) grupos.set(g, []);
    grupos.get(g).push({ p, tams, linhas: ls, vs });
  }
  return [...grupos.keys()].sort((a, b) => (a === "Sem categoria") - (b === "Sem categoria") || a.localeCompare(b, "pt-BR")).map(g => ({ g, itens: grupos.get(g) }));
}
const ctValor = vid => CT.sujo.has(vid) ? CT.sujo.get(vid) : CT.itens.has(vid) ? String(CT.itens.get(vid).contado) : "";
function ctFiltrar(cats) {
  const t = semAc(CT.busca.trim());
  return cats.filter(c => !CT.cat || c.g === CT.cat).map(c => ({ g: c.g, itens: c.itens.filter(x => {
    if (t && !semAc(`${x.p.referencia} ${x.p.descricao}`).includes(t)) return false;
    if (CT.falta && x.vs.every(v => ctValor(v.id) !== "")) return false;
    if (CT.dif && !x.vs.some(v => { const s = CT.itens.get(v.id); return s && s.contado !== s.sistema; })) return false;
    return true;
  }) })).filter(c => c.itens.length);
}

async function abrirContagem() {
  const f = $("dlgf"); $("dlg").classList.add("largo"); $("dlg").style.maxWidth = "";
  f.innerHTML = '<h3>Contagem de estoque</h3><div class="mut">Carregando…</div>';
  if (!$("dlg").open) $("dlg").showModal();
  let cs;
  try {
    cs = checar(await sb.from("lin_contagens").select("*").order("criado_em", { ascending: false }).limit(30)) || [];
    const ids = cs.map(c => c.id);
    const its = ids.length ? checar(await sb.from("lin_contagem_itens").select("contagem_id,contado,sistema").in("contagem_id", ids)) || [] : [];
    cs.forEach(c => { const l = its.filter(i => i.contagem_id === c.id); c.n = l.length; c.ndif = l.filter(i => i.contado !== i.sistema).length; });
  } catch (e) { f.innerHTML = `<h3>Contagem de estoque</h3><div class="msg err">${esc(e.message)}</div><div class="acoes"><button type="button" class="bt" id="ctx">Fechar</button></div>`; $("ctx").onclick = () => $("dlg").close(); return; }
  const abertas = new Set(cs.filter(c => c.situacao === "aberta").map(c => c.loja_id));
  const livres = LOJAS.filter(l => !abertas.has(l.id));
  f.innerHTML = `<h3>Contagem de estoque</h3>
    <div class="msg info">Imprima a folha da loja, conte as peças e digite a contagem na tela, no mesmo formato da folha. A tela só <b>registra</b> o que foi digitado (o estoque não muda) e pode ser feita aos poucos: digite uma parte, salve e continue outro dia na mesma contagem. Cada cor/tamanho guarda o número do sistema na hora da digitação, para comparar.</div>
    <div class="tw"><table><thead><tr><th>Nº</th><th>Loja</th><th>Aberta em</th><th>Situação</th><th class="num">Digitados</th><th class="num">Com diferença</th><th></th></tr></thead><tbody>
    ${cs.length ? cs.map(c => `<tr><td>${c.id}</td><td>${esc(ctLoja(c.loja_id))}</td><td>${dataBR(c.criado_em)}${c.criado_nome ? " · " + esc(c.criado_nome) : ""}</td>
      <td>${c.situacao === "aberta" ? '<span class="tag ok">aberta</span>' : c.situacao === "concluida" ? "concluída em " + dataBR(c.encerrado_em) : "cancelada"}</td>
      <td class="num">${n(c.n)}</td><td class="num">${n(c.ndif)}</td>
      <td><button type="button" class="bt ${c.situacao === "aberta" ? "pri" : ""}" data-ctab="${c.id}">${c.situacao === "aberta" ? "Continuar" : "Ver"}</button></td></tr>`).join("")
      : '<tr><td colspan="7" class="mut">Nenhuma contagem ainda.</td></tr>'}</tbody></table></div>
    ${livres.length ? `<div class="duas" style="margin-top:10px;align-items:end"><label>Nova contagem na loja <select id="ctloja">${livres.map(l => `<option value="${l.id}">${esc(l.nome)}</option>`).join("")}</select></label>
      <label>Observação (opcional) <input id="ctobs" maxlength="300" placeholder="ex.: contagem de fim de ano"></label></div>` : '<p class="mut">Todas as lojas já têm uma contagem aberta: continue nela.</p>'}
    <div class="card" style="margin-top:12px"><b>Só imprimir a folha</b> <span class="mut">(sem abrir contagem: nada fica registrado)</span>
      <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:end;margin-top:6px">
        <label>Loja <select id="ctiloja">${LOJAS.map(l => `<option value="${l.id}">${esc(l.nome)}</option>`).join("")}</select></label>
        <label>Categoria <select id="cticat"><option value="">Todas as categorias</option></select></label>
        <button type="button" class="bt" id="ctiimp">Imprimir folha</button></div></div>
    <div id="cterr"></div>
    <div class="acoes"><button type="button" class="bt" id="ctx">Fechar</button>${livres.length ? '<button type="button" class="bt pri" id="ctnova">Abrir contagem</button>' : ""}</div>`;
  $("ctx").onclick = () => $("dlg").close();
  f.querySelectorAll("[data-ctab]").forEach(b => b.onclick = () => telaContagem(Number(b.dataset.ctab)));
  // 3.13: folha avulsa, sem contagem aberta
  const catsDe = lj => { CT.itens = new Map(); return ctMontar(lj); };   // a tela da contagem relê os itens ao abrir
  const encheCats = () => { const sel = $("cticat"), at = sel.value;
    sel.innerHTML = '<option value="">Todas as categorias</option>' + catsDe($("ctiloja").value).map(x => `<option ${x.g === at ? "selected" : ""}>${esc(x.g)}</option>`).join(""); };
  (async () => { try { await carregar(); await carregarProdutos(); if ($("cticat")) encheCats(); } catch (e) {} })();
  $("ctiloja").onchange = encheCats;
  $("ctiimp").onclick = () => {
    const lj = $("ctiloja").value, cat = $("cticat").value;
    const cats = catsDe(lj).filter(x => !cat || x.g === cat);
    if (!cats.length) { $("cterr").innerHTML = '<div class="msg err">Nenhuma peça para imprimir nessa loja/categoria.</div>'; return; }
    ctImprimir(cats, { id: null, loja_id: lj, observacao: "", cat });
  };
  if ($("ctnova")) $("ctnova").onclick = async () => {
    $("ctnova").disabled = true;
    try { const id = checar(await sb.rpc("lin_contagem_abrir", { p_loja: $("ctloja").value, p_obs: $("ctobs").value })); await telaContagem(id); }
    catch (e) { $("cterr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; $("ctnova").disabled = false; }
  };
}

async function telaContagem(id) {
  const f = $("dlgf");
  f.innerHTML = '<h3>Contagem de estoque</h3><div class="mut">Carregando…</div>';
  try {
    await carregar(); await carregarProdutos();   // número do sistema atualizado
    CT.c = (checar(await sb.from("lin_contagens").select("*").eq("id", id)) || [])[0];
    if (!CT.c) throw new Error("Contagem não encontrada.");
    const its = await todas(() => sb.from("lin_contagem_itens").select("*").eq("contagem_id", id));
    CT.id = id; CT.itens = new Map(its.map(i => [i.variante_id, i])); CT.sujo = new Map(); CT.dia = hoje();
    ctHorasSalvas(); await ctCarregarDepois();
  } catch (e) { f.innerHTML = `<h3>Contagem de estoque</h3><div class="msg err">${esc(e.message)}</div><div class="acoes"><button type="button" class="bt" id="ctx">Voltar</button></div>`; $("ctx").onclick = () => abrirContagem(); return; }
  $("dlg").style.maxWidth = "min(1180px, 96vw)";
  ctDesenhar();
}

// hora de cada peça = a da última cor/tamanho salvo dela (dia e hora de Brasília)
function ctHorasSalvas() {
  CT.hora = new Map();
  const pv = new Map(VARS.map(v => [v.id, v.produto_id]));
  for (const i of CT.itens.values()) {
    const pid = pv.get(i.variante_id), h = CT.hora.get(pid);
    if (pid && (!h || i.contado_em > h.em)) CT.hora.set(pid, { dia: ctDia(i.contado_em), hora: ctHora(i.contado_em), em: i.contado_em });
  }
}
async function ctCarregarDepois() {
  try { CT.depois = checar(await sb.rpc("lin_contagem_depois", { p_id: CT.id })) || []; } catch (e) { CT.depois = []; }
}
const CT_TIPO = { venda: "venda", saida: "saída", entrada: "entrada", ajuste: "ajuste", devolucao: "devolução", producao: "produção", transferencia: "transferência",
  transf_envio: "transferência enviada", transf_recebida: "transferência recebida", transf_retorno: "transferência cancelada", benef_envio: "beneficiamento",
  benef_retorno: "volta do beneficiamento", brinde: "brinde", brinde_cancelado: "brinde cancelado", cond_saida: "malinha/reserva", cond_volta: "volta da malinha/reserva" };
function ctResumo(cats) {
  let total = 0, feitos = 0, ndif = 0, mais = 0, menos = 0;
  cats.forEach(c => c.itens.forEach(x => x.vs.forEach(v => {
    total++; const s = CT.itens.get(v.id);
    if (ctValor(v.id) !== "") feitos++;
    if (s && s.contado !== s.sistema) { ndif++; if (s.contado > s.sistema) mais += s.contado - s.sistema; else menos += s.sistema - s.contado; }
  })));
  return { total, feitos, ndif, mais, menos };
}

// uma peça: cabeçalho e grade; editavel = inputs (tela), senão quadrados para escrever (folha)
function ctPecaHtml(x, lj, editavel) {
  const p = x.p, sis = x.vs.reduce((s, v) => s + qtd(v.id, lj), 0);
  const cont = x.vs.reduce((s, v) => s + (Number(ctValor(v.id)) || 0), 0), algum = editavel && x.vs.some(v => ctValor(v.id) !== "");
  const cel = v => {
    if (!v) return '<td class="ctnao" title="Não existe esta cor/tamanho"></td>';
    const q = qtd(v.id, lj), s = CT.itens.get(v.id), val = editavel ? ctValor(v.id) : "", sist = editavel && s && !CT.sujo.has(v.id) ? s.sistema : q;
    const cls = val === "" ? "" : Number(val) === sist ? " ctok" : " ctdif";
    const agora = editavel && s && !CT.sujo.has(v.id) && q !== s.sistema ? `<small class="ctagora">agora ${n(q)}</small>` : "";
    return `<td class="ctcel${cls}${v.ativo === false ? " ctdes" : ""}" title="${esc(v.cor)} · ${esc(v.tamanho)}${v.edicao ? " ★ " + esc(v.edicao) : ""}${v.ativo === false ? " (desativada)" : ""}${s && editavel ? " · contado em " + esc(dataBR(ctDia(s.contado_em))) + " " + esc(ctHora(s.contado_em)) : ""}"><small>sist. ${n(sist)}</small>${agora}`
      + (editavel ? `<input data-ctv="${v.id}" inputmode="numeric" maxlength="6" value="${esc(val)}" ${CT.c.situacao !== "aberta" ? "disabled" : ""} aria-label="${esc(p.referencia)} ${esc(v.cor)} ${esc(v.tamanho)}">` : `<span class="ctbox"></span>`) + "</td>";
  };
  return `<div class="ctpeca"><div class="cthead"><b>${esc(p.referencia)}</b> ${esc(p.descricao)}${p.tecido ? ` <span class="mut">· ${esc(p.tecido)}</span>` : ""}
      ${editavel ? (() => { const h = CT.hora.get(p.id); return `<label class="cthora">hora da contagem <input type="time" data-cth="${p.id}" value="${h ? esc(h.hora) : ""}" ${CT.c.situacao !== "aberta" ? "disabled" : ""}>${h && h.dia !== CT.dia ? ` <span class="mut">em ${dataBR(h.dia)}</span>` : ""}</label>`; })()
        : '<span class="cthora">hora: ____:____</span>'}
      <span class="ctsoma">sistema: ${n(sis)}${algum ? ` · contado: ${n(cont)}` : editavel ? "" : " · contado: ▢"}</span>
      ${editavel ? (() => { const aj = x.vs.map(v => CT.itens.get(v.id)).filter(s => s && s.ajustado_em).map(s => s.ajustado_em).sort().pop();
        return (aj ? `<span class="tag ctajok" title="O estoque desta peça foi atualizado pela contagem">estoque atualizado em ${dataBR(ctDia(aj))} às ${ctHora(aj)}</span>` : "")
          + (CT.c.situacao === "aberta" && algum ? `<button type="button" class="bt ctajbt" data-ctaj="${p.id}">Salvar e atualizar o estoque desta peça</button>` : ""); })() : ""}</div>
    <table class="ctgrade"><thead><tr><th></th>${x.tams.map(t => `<th>${esc(t)}</th>`).join("")}</tr></thead><tbody>
    ${x.linhas.map(l => `<tr><th class="ctcor">${l.ed ? `<span class="ctesp">★ ${esc(l.ed)}</span> ` : ""}${esc(l.cor)}</th>${x.tams.map(t => cel(l.cel[t])).join("")}</tr>`).join("")}
    </tbody></table>${editavel ? ctDepoisHtml(x) : ""}</div>`;
}
function ctDepoisHtml(x) {
  const vs = new Map(x.vs.map(v => [v.id, v])), l = CT.depois.filter(m => vs.has(m.variante_id));
  if (!l.length) return "";
  return `<div class="ctdepois">Depois da contagem: ${l.map(m => { const v = vs.get(m.variante_id);
    return `${esc(v.cor)} · ${esc(v.tamanho)}${v.edicao ? " ★" : ""}: ${CT_TIPO[m.tipo] || esc(m.tipo)} ${m.efeito > 0 ? "+" : "−"}${n(Math.abs(m.efeito))} em ${dataBR(ctDia(m.criado_em))} às ${ctHora(m.criado_em)}${m.observacao ? ` (${esc(m.observacao.slice(0, 60))})` : ""}`; }).join("; ")}</div>`;
}
const CT_CSS = `.ctpeca{border:1px solid var(--border,#ccc);border-radius:10px;padding:8px 10px;margin:8px 0;break-inside:avoid}
  .cthead{display:flex;gap:6px;flex-wrap:wrap;align-items:baseline;margin-bottom:4px}.ctsoma{margin-left:auto;font-size:12px;opacity:.8}
  .ctgrade{border-collapse:collapse;width:auto}.ctgrade th,.ctgrade td{border:1px solid var(--border,#bbb);padding:2px 4px;text-align:center;font-size:12px}
  .ctgrade th.ctcor{text-align:left;font-weight:600;white-space:nowrap;padding-right:8px}.ctesp{color:#9a7b12}
  .ctcel{min-width:62px}.ctcel small{display:block;font-size:10px;opacity:.75}
  .ctcel input{width:52px;text-align:center;padding:3px;font-size:14px}
  .ctcel.ctok{background:var(--ok-bg,#e6f4ec)}.ctcel.ctdif{background:#fdf1d8}.ctcel.ctdes small::after{content:" · desat."}
  .ctnao{background:repeating-linear-gradient(45deg,transparent 0 5px,rgba(127,127,127,.18) 5px 7px)}
  .ctbox{display:block;width:44px;height:20px;margin:2px auto 0;border:1px solid #555;border-radius:3px;font-weight:700}
  .ctcat{margin:14px 0 2px;font-size:15px}
  .cthora{display:inline-flex;gap:4px;align-items:center;font-size:12px;text-transform:none;letter-spacing:0;font-weight:400;margin-left:8px}
  .cthora input{width:auto;padding:2px 4px;font-size:13px}.ctagora{color:#8a5a00;font-weight:600}
  .ctdepois{font-size:12px;color:#8a5a00;margin-top:4px}
  .ctajbt{font-size:12px;padding:3px 8px}.ctajok{background:#e6f4ec;color:#1d6b3a;font-size:11px}
  .ctajt{border-collapse:collapse;width:100%;margin:8px 0}.ctajt th,.ctajt td{border:1px solid var(--border,#bbb);padding:4px 6px;font-size:13px;text-align:left;vertical-align:top}
  .ctajt td.num{text-align:center}.ctajt tr.ctmuda td{background:#fdf1d8}`;

function ctDesenhar() {
  const f = $("dlgf"), c = CT.c, lj = c.loja_id, aberta = c.situacao === "aberta";
  const todasCats = ctMontar(lj), cats = ctFiltrar(todasCats), r = ctResumo(todasCats);
  const nomesCat = todasCats.map(x => x.g);
  f.innerHTML = `<style>${CT_CSS}</style>
    <h3>Contagem nº ${c.id} — ${esc(ctLoja(lj))}</h3>
    <div class="mut">aberta em ${dataBR(c.criado_em)}${c.criado_nome ? " por " + esc(c.criado_nome) : ""}${c.observacao ? " · " + esc(c.observacao) : ""}${aberta ? "" : ` · <b>${c.situacao === "concluida" ? "concluída" : "cancelada"}</b> em ${dataBR(c.encerrado_em)}${c.motivo ? " (" + esc(c.motivo) + ")" : ""}`}</div>
    <div class="kpis" style="margin-top:10px">
      <div class="card"><small class="mut">Digitados</small><div><b id="ctfeitos">${n(r.feitos)}</b> de ${n(r.total)} cores/tamanhos</div></div>
      <div class="card"><small class="mut">Com diferença (salvos)</small><div><b>${n(r.ndif)}</b></div></div>
      <div class="card"><small class="mut">Peças a mais / a menos</small><div><b>+${n(r.mais)} / −${n(r.menos)}</b></div></div></div>
    <div style="display:flex;gap:8px;flex-wrap:wrap;align-items:center">
      <select id="ctcat" style="width:auto"><option value="">Todas as categorias</option>${nomesCat.map(g => `<option ${g === CT.cat ? "selected" : ""}>${esc(g)}</option>`).join("")}</select>
      <input id="ctbusca" value="${esc(CT.busca)}" placeholder="Buscar referência ou nome" style="flex:1;min-width:160px">
      <label class="chk" style="text-transform:none;letter-spacing:0;font-size:13px;font-weight:400"><input type="checkbox" id="ctfalta" ${CT.falta ? "checked" : ""}> Só o que falta contar</label>
      <label class="chk" style="text-transform:none;letter-spacing:0;font-size:13px;font-weight:400"><input type="checkbox" id="ctdif" ${CT.dif ? "checked" : ""}> Só com diferença</label>
      ${aberta ? `<label class="cthora" style="margin-left:0">dia da folha <input type="date" id="ctdia" value="${esc(CT.dia)}" max="${esc(hoje())}"></label>` : ""}
      <button type="button" class="bt" id="ctimp">Imprimir folha</button></div>
    <p class="mut" style="margin:6px 0 0">Em cada peça, copie a <b>hora da contagem</b> anotada na folha (com o <b>dia da folha</b> no alto): o sistema compara com o estoque daquela hora, sem contar o que a loja vendeu ou recebeu depois. Sem hora = agora. Em cada quadrado digite quantas peças contou (0 se não achou nenhuma); deixe em branco o que ainda não contou. Verde = igual ao sistema na hora da contagem; amarelo = diferente; "agora N" = o estoque mudou depois da contagem.</p>
    <div id="ctlista">${cats.length ? cats.map(cg => `<h4 class="ctcat">${esc(cg.g)}</h4>${cg.itens.map(x => ctPecaHtml(x, lj, true)).join("")}`).join("") : '<p class="mut">Nenhuma peça com esse filtro.</p>'}</div>
    <div id="cterr"></div>
    <div class="acoes" style="position:sticky;bottom:-18px;background:var(--surface);padding:10px 0;margin-bottom:-18px;border-top:1px solid var(--border)">
      <span class="mut" id="ctsujo" style="margin-right:auto"></span>
      <button type="button" class="bt" id="ctvolta">Voltar</button>
      ${aberta ? '<button type="button" class="bt" id="ctcanc">Cancelar contagem</button><button type="button" class="bt" id="ctconc">Concluir contagem</button><button type="button" class="bt pri" id="ctsalva">Salvar</button>' : ""}</div>`;
  const marcarSujo = () => { $("ctsujo").textContent = CT.sujo.size ? `${n(CT.sujo.size)} digitado(s) ainda não salvo(s)` : ""; };
  marcarSujo();
  const refiltra = () => { const pos = $("dlg").scrollTop; ctDesenhar(); $("dlg").scrollTop = pos; };
  $("ctcat").onchange = e => { CT.cat = e.target.value; refiltra(); };
  $("ctbusca").oninput = e => { CT.busca = e.target.value; clearTimeout(CT.tb); CT.tb = setTimeout(() => { ctDesenhar(); const b = $("ctbusca"); b.focus(); b.setSelectionRange(b.value.length, b.value.length); }, 250); };
  $("ctfalta").onchange = e => { CT.falta = e.target.checked; refiltra(); };
  $("ctdif").onchange = e => { CT.dif = e.target.checked; refiltra(); };
  $("ctimp").onclick = () => ctImprimir(cats);
  if ($("ctdia")) $("ctdia").onchange = e => { CT.dia = e.target.value || hoje(); };
  f.querySelectorAll("[data-cth]").forEach(el => el.addEventListener("change", () => {
    const pid = el.dataset.cth;
    if (el.value) CT.hora.set(pid, { dia: CT.dia, hora: el.value, em: "" }); else CT.hora.delete(pid);
    VARS.filter(v => v.produto_id === pid).forEach(v => { const val = ctValor(v.id); if (val !== "") CT.sujo.set(v.id, val); });   // regrava com a hora nova
    marcarSujo();
  }));
  f.querySelectorAll("[data-ctaj]").forEach(b => b.onclick = () => ctAjustarPeca(b.dataset.ctaj));
  const ins = [...f.querySelectorAll("[data-ctv]")];
  ins.forEach((el, i) => {
    el.addEventListener("input", () => {
      el.value = el.value.replace(/\D/g, "").slice(0, 6);
      const vid = el.dataset.ctv, salvo = CT.itens.has(vid) ? String(CT.itens.get(vid).contado) : "";
      if (el.value === salvo) CT.sujo.delete(vid); else CT.sujo.set(vid, el.value);
      const td = el.closest("td"), sist = Number((td.querySelector("small").textContent.match(/\d+/) || [0])[0]);
      td.classList.toggle("ctok", el.value !== "" && Number(el.value) === sist); td.classList.toggle("ctdif", el.value !== "" && Number(el.value) !== sist);
      marcarSujo();
    });
    el.addEventListener("keydown", e => { if (e.key === "Enter") { e.preventDefault(); const p = ins[i + (e.shiftKey ? -1 : 1)]; if (p) { p.focus(); p.select(); } } });
    el.addEventListener("focus", () => el.select());
  });
  const sair = () => { if (CT.sujo.size && !confirm(`Há ${CT.sujo.size} digitado(s) não salvo(s). Sair sem salvar?`)) return false; CT.sujo = new Map(); $("dlg").style.maxWidth = ""; return true; };
  $("ctvolta").onclick = () => { if (sair()) abrirContagem(); };
  $("dlg").oncancel = e => { if (CT.sujo.size && !sair()) e.preventDefault(); };
  if (!aberta) return;
  $("ctsalva").onclick = () => ctSalvar();
  $("ctconc").onclick = async () => {
    if (CT.sujo.size && !(await ctSalvar(true))) return;
    const rr = ctResumo(ctMontar(lj));
    if (!confirm(`Concluir a contagem nº ${c.id}? ${n(rr.feitos)} de ${n(rr.total)} cores/tamanhos digitados, ${n(rr.ndif)} com diferença. Depois de concluída não dá mais para digitar.`)) return;
    try { checar(await sb.rpc("lin_contagem_encerrar", { p_id: c.id, p_acao: "concluir", p_motivo: "" })); await telaContagem(c.id); }
    catch (e) { $("cterr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; }
  };
  $("ctcanc").onclick = () => {
    $("cterr").innerHTML = `<div class="card" style="margin-top:8px"><label>Motivo do cancelamento <input id="ctmot" maxlength="300"></label>
      <div class="acoes"><button type="button" class="bt" id="ctmotx">Desistir</button><button type="button" class="bt pri" id="ctmotok">Cancelar a contagem</button></div></div>`;
    $("ctmot").focus(); $("ctmotx").onclick = () => $("cterr").innerHTML = "";
    $("ctmotok").onclick = async () => {
      try { checar(await sb.rpc("lin_contagem_encerrar", { p_id: c.id, p_acao: "cancelar", p_motivo: $("ctmot").value })); CT.sujo = new Map(); await telaContagem(c.id); }
      catch (e) { $("cterr").insertAdjacentHTML("beforeend", `<div class="msg err">${esc(e.message)}</div>`); }
    };
  };
}

async function ctSalvar(calado, soPeca) {
  const pv = new Map(VARS.map(v => [v.id, v.produto_id]));
  const sujos = [...CT.sujo].filter(([vid]) => !soPeca || pv.get(vid) === soPeca);
  if (!sujos.length) { if (!calado) $("cterr").innerHTML = '<div class="msg info">Nada novo para salvar.</div>'; return true; }
  const itens = sujos.map(([variante_id, contado]) => { const h = CT.hora.get(pv.get(variante_id));
    return { variante_id, contado, contado_em: h && h.hora ? `${h.dia}T${h.hora}:00-03:00` : "" }; });
  $("ctsalva").disabled = true;
  try {
    const r = checar(await sb.rpc("lin_contagem_salvar", { p_id: CT.id, p_itens: itens }));
    const its = await todas(() => sb.from("lin_contagem_itens").select("*").eq("contagem_id", CT.id));
    CT.itens = new Map(its.map(i => [i.variante_id, i])); sujos.forEach(([vid]) => CT.sujo.delete(vid)); ctHorasSalvas(); await ctCarregarDepois();
    const pos = $("dlg").scrollTop; ctDesenhar(); $("dlg").scrollTop = pos;
    $("cterr").innerHTML = `<div class="msg ok">Salvo: ${n(r.gravados)} gravado(s)${r.retirados ? `, ${n(r.retirados)} apagado(s)` : ""}. Ao todo ${n(r.total)} cores/tamanhos digitados nesta contagem.</div>`;
    return true;
  } catch (e) { $("cterr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; $("ctsalva").disabled = false; return false; }
}

// 3.12: salva a peça, confere o que mudou depois da contagem e, com a confirmação, atualiza o estoque só desta peça
async function ctAjustarPeca(pid) {
  const p = PRODS.find(x => x.id === pid) || { referencia: "", descricao: "" };
  if (!(await ctSalvar(true, pid))) return;
  const f = $("dlg2f"), d = $("dlg2");
  f.innerHTML = '<h3>Atualizar o estoque</h3><div class="mut">Conferindo…</div>';
  if (!d.open) { d.style.maxWidth = "min(900px, 96vw)"; d.addEventListener("close", () => { d.style.maxWidth = ""; }, { once: true }); d.showModal(); }
  let r;
  try { r = checar(await sb.rpc("lin_contagem_ajuste_previa", { p_id: CT.id, p_produto: pid })); }
  catch (e) { f.innerHTML = `<h3>Atualizar o estoque</h3><div class="msg err">${esc(e.message)}</div><div class="acoes"><button type="button" class="bt" id="ctajx">Fechar</button></div>`; $("ctajx").onclick = () => d.close(); return; }
  const its = r.itens || [], lj = CT.c.loja_id;
  const faltam = VARS.filter(v => v.produto_id === pid && (v.ativo !== false || qtd(v.id, lj) > 0) && !its.some(i => i.variante_id === v.id));
  const muda = its.filter(i => i.alvo !== i.atual), comMov = its.filter(i => i.depois !== 0);
  const movTxt = i => (i.movs || []).map(m => `${CT_TIPO[m.tipo] || esc(m.tipo)} ${m.efeito > 0 ? "+" : "−"}${n(Math.abs(m.efeito))} às ${ctHora(m.criado_em)}${ctDia(m.criado_em) !== ctDia(i.contado_em) ? " de " + dataBR(ctDia(m.criado_em)) : ""}`).join("<br>") || '<span class="mut">nada</span>';
  f.innerHTML = `<style>${CT_CSS}</style><h3>Atualizar o estoque — ${esc(p.referencia)} ${esc(p.descricao)}</h3>
    <div class="mut">Contagem nº ${CT.id} · ${esc(ctLoja(lj))}. O estoque certo agora = o que foi contado + o que entrou ou saiu <b>depois da hora da contagem</b>.</div>
    ${comMov.length ? `<div class="msg info" style="margin-top:8px">Houve movimentação depois da contagem em ${n(comMov.length)} cor(es)/tamanho(s): o sistema já considerou no "Fica".</div>` : `<div class="msg ok" style="margin-top:8px">Nenhuma movimentação desta peça depois da contagem.</div>`}
    <div style="overflow-x:auto"><table class="ctajt"><thead><tr><th>Cor · tamanho</th><th>Contado</th><th>Sistema na hora</th><th>Depois da contagem</th><th>Estoque agora</th><th>Fica</th></tr></thead><tbody>
    ${its.map(i => `<tr class="${i.alvo !== i.atual ? "ctmuda" : ""}"><td>${i.edicao ? `<span class="ctesp">★ ${esc(i.edicao)}</span> ` : ""}${esc(i.cor)} · ${esc(i.tamanho)}</td>
      <td class="num"><b>${n(i.contado)}</b><br><small class="mut">${dataBR(ctDia(i.contado_em))} ${ctHora(i.contado_em)}</small></td><td class="num">${n(i.sistema)}</td><td>${movTxt(i)}</td>
      <td class="num">${n(i.atual)}</td><td class="num"><b>${n(i.alvo)}</b>${i.alvo !== i.atual ? `<br><small>${i.alvo > i.atual ? "+" : "−"}${n(Math.abs(i.alvo - i.atual))}</small>` : ""}${i.negativo ? '<br><small class="ctagora">a conta daria negativo: fica 0</small>' : ""}</td></tr>`).join("")}</tbody></table></div>
    ${faltam.length ? `<div class="msg info">Não contadas (o estoque delas não muda): ${faltam.map(v => `${esc(v.cor)} · ${esc(v.tamanho)}${v.edicao ? " ★" : ""}`).join(", ")}.</div>` : ""}
    <div class="mut">${muda.length ? `Vai ajustar ${n(muda.length)} cor(es)/tamanho(s). Cada ajuste fica nas Movimentações com o número da contagem.` : "O estoque já está igual ao contado: nada a ajustar (a peça fica marcada como conferida)."}</div>
    <div id="ctajerr"></div>
    <div class="acoes"><button type="button" class="bt" id="ctajx">Voltar sem atualizar</button><button type="button" class="bt pri" id="ctajok">${muda.length ? "Atualizar o estoque" : "Marcar como conferida"}</button></div>`;
  $("ctajx").onclick = () => d.close();
  $("ctajok").onclick = async () => {
    $("ctajok").disabled = true;
    const conf = Object.fromEntries(its.map(i => [i.variante_id, i.atual]));
    try {
      const rr = checar(await sb.rpc("lin_contagem_ajustar", { p_id: CT.id, p_produto: pid, p_conferido: conf }));
      d.close(); await carregar();
      const ii = await todas(() => sb.from("lin_contagem_itens").select("*").eq("contagem_id", CT.id));
      CT.itens = new Map(ii.map(i => [i.variante_id, i])); await ctCarregarDepois();
      const pos = $("dlg").scrollTop; ctDesenhar(); $("dlg").scrollTop = pos;
      $("cterr").innerHTML = `<div class="msg ok">${esc(p.referencia)}: ${rr.ajustes ? `estoque atualizado (${n(rr.ajustes)} ajuste(s))` : "conferida, o estoque já estava certo"}.</div>`;
    } catch (e) {
      $("ctajerr").innerHTML = `<div class="msg err">${esc(e.message)}</div><div class="acoes"><button type="button" class="bt" id="ctajde">Conferir de novo</button></div>`;
      $("ctajde").onclick = () => ctAjustarPeca(pid);
    }
  };
}

function ctImprimir(cats, avulsa) {
  const c = avulsa || CT.c, lj = c.loja_id, catNome = avulsa ? avulsa.cat : CT.cat, nome = c.id ? `Contagem nº ${c.id}` : "Folha avulsa (sem contagem aberta)", quando = new Date().toLocaleString("pt-BR", { timeZone: TZ });
  const html = `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Contagem de estoque${c.id ? " nº " + c.id : ""} — ${esc(ctLoja(lj))}</title>
    <style>@page{size:A4;margin:10mm 10mm 13mm;@bottom-right{content:"Página " counter(page) " de " counter(pages);font:10px system-ui,sans-serif;color:#333}@bottom-left{content:"${nome} · ${esc(ctLoja(lj)).replace(/"/g, "")}";font:10px system-ui,sans-serif;color:#555}}*{box-sizing:border-box}body{font:12px system-ui,sans-serif;color:#111;margin:0}
    :root{--border:#999;--ok-bg:#fff}${CT_CSS}.ctpeca{border-radius:4px;padding:5px 7px;margin:5px 0}.ctcel{min-width:54px}
    h1{font-size:17px;margin:0}.top{display:flex;justify-content:space-between;gap:10px;border-bottom:2px solid #111;padding-bottom:6px;margin-bottom:6px}
    .campos{display:flex;gap:18px;margin:6px 0 4px}.campos div{flex:1;border-bottom:1px solid #555;padding-top:14px;font-size:11px}
    .cols{column-count:2;column-gap:10px}.ctcat{column-span:all;font-size:13px;margin:8px 0 0;border-bottom:1px solid #999}
    .extra{width:100%;border-collapse:collapse;margin-top:10px}.extra td,.extra th{border:1px solid #777;height:22px;padding:2px 4px;font-size:11px;text-align:left}
    .mut{color:#555}.porque{break-inside:avoid;border:1px solid #777;border-radius:4px;padding:6px 10px;margin-top:12px;font-size:11px}.porque h4{margin:0 0 4px;font-size:13px}.porque p{margin:0 0 4px}.porque ul{margin:0;padding-left:18px}.porque li{margin:2px 0}</style></head><body>
    <div class="top"><div><h1>Contagem de estoque — ${esc(ctLoja(lj))}</h1><div class="mut">${nome}${c.observacao ? " · " + esc(c.observacao) : ""} · folha impressa em ${esc(quando)}${catNome ? " · " + esc(catNome) : ""}</div></div><div style="text-align:right;font-weight:800;font-size:18px">LINUM</div></div>
    <div class="campos"><div>Contado por</div><div>Data e hora</div></div>
    <div class="mut">Conte cada peça de uma vez e anote a <b>hora</b> ao lado do nome (o sistema compara com o estoque daquela hora, mesmo com a loja vendendo). Em cada quadrado: "sist." = peças no sistema quando a folha foi impressa; escreva quantas contou (0 se não achou). Quadrado riscado = esta cor/tamanho não existe. Depois digite em Produtos → Contagem de estoque.</div>
    <div class="cols">${cats.map(cg => `<h4 class="ctcat">${esc(cg.g)}</h4>${cg.itens.map(x => ctPecaHtml(x, lj, false)).join("")}`).join("")}</div>
    <table class="extra"><thead><tr><th colspan="4">Peças encontradas que não estão na folha</th></tr><tr><th>Referência</th><th>Nome</th><th>Cor / tamanho</th><th>Quantidade</th></tr></thead>
    <tbody>${"<tr><td></td><td></td><td></td><td></td></tr>".repeat(6)}</tbody></table>
    <div class="porque"><h4>Por que anotar o dia e a hora de cada peça</h4>
      <p>A contagem é feita com a loja aberta: enquanto você conta, as lojas continuam vendendo, trocando, mandando malinhas e recebendo transferências. Um número no papel só vale junto com o momento em que foi contado.</p>
      <ul><li>Com a <b>hora</b> anotada, o sistema compara o que você contou com o estoque <b>daquela hora</b> e soma sozinho o que entrou ou saiu depois. Uma venda feita 10 minutos depois da contagem não vira diferença.</li>
      <li>Sem a hora, o sistema usa a hora da digitação: tudo o que foi vendido entre a contagem e a digitação aparece como <b>falta</b>, e o que chegou aparece como <b>sobra</b> — diferenças que não existem.</li>
      <li>Conte <b>cada peça inteira de uma vez</b> (todas as cores e tamanhos) e anote a hora logo ao terminar. Se parar no meio, anote a hora em cada parte.</li>
      <li>Escreva o <b>dia</b> no alto da folha; se a contagem passar para outro dia, anote o dia ao lado da hora.</li>
      <li>Peça a quem vende para <b>registrar a venda na hora</b>: venda lançada depois parece que saiu depois da contagem.</li>
      <li>Ao digitar, use "Salvar e atualizar o estoque desta peça" só depois de conferir: o sistema mostra antes o que mudou depois da contagem e quanto vai ficar.</li></ul></div>
    <div class="campos" style="margin-top:16px"><div>Assinatura de quem contou</div><div>Conferido por</div></div></body></html>`;
  const w = window.open("", "_blank");
  if (!w) { $("cterr").innerHTML = '<div class="msg err">O navegador bloqueou a janela da folha. Libere as janelas deste site e tente de novo.</div>'; return; }
  w.document.write(html); w.document.close(); w.focus(); setTimeout(() => w.print(), 300);
}
