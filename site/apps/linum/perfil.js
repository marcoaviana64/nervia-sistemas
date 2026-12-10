// Sistema Linum 3.1 — perfil da cliente na ficha (pedido do Marco em 10/12/2026): o que ela compra, tamanhos, cores,
// de quanto em quanto tempo volta, trocas, malinhas, ajustes, visitas e sugestões do estoque — para a vendedora ler
// antes de atender. Dados pela rpc lin_cliente_perfil (todas as compras da cliente, sem valores para quem não é o Dono).

const PF_DIAS = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"];

// conta e ordena: [[nome, quantidade], ...] do maior para o menor
function pfRanking(itens, campo) {
  const m = new Map();
  itens.forEach(i => { const k = (typeof campo === "function" ? campo(i) : i[campo]) || ""; if (k) m.set(k, (m.get(k) || 0) + (Number(i.quantidade) || 1)); });
  return [...m.entries()].sort((a, b) => b[1] - a[1] || String(a[0]).localeCompare(String(b[0]), "pt-BR"));
}
const pfDias = (a, b) => Math.round((new Date(b + "T12:00:00Z") - new Date(a + "T12:00:00Z")) / 86400000);

// cálculo puro (testável): d = resposta da rpc, hojeIso = 'AAAA-MM-DD' de Brasília, c = cadastro da cliente
function perfilCalcular(d, hojeIso, c) {
  const compras = d.compras || [], itens = compras.flatMap(v => v.itens || []);
  const pecas = itens.reduce((s, i) => s + (Number(i.quantidade) || 0), 0);
  const datas = [...new Set(compras.map(v => v.data))].sort();
  const intervalos = datas.slice(1).map((x, k) => pfDias(datas[k], x));
  const media = intervalos.length ? Math.round(intervalos.reduce((s, x) => s + x, 0) / intervalos.length) : null;
  const ult = datas[datas.length - 1] || null, pri = datas[0] || null;
  const desde = ult ? pfDias(ult, hojeIso) : null;
  const prevista = ult && media ? somaDias(ult, media) : null;
  const atraso = prevista ? pfDias(prevista, hojeIso) : null;   // > 0 = passou do tempo de costume
  const hora = v => v.em ? Number(new Date(v.em).toLocaleString("en-US", { timeZone: TZ, hour: "numeric", hour12: false })) % 24 : null;
  const dia = v => v.data ? PF_DIAS[new Date(v.data + "T12:00:00Z").getUTCDay()] : "";
  const periodo = v => { const h = hora(v); return h == null ? "" : h < 12 ? "manhã" : h < 16 ? "início da tarde" : "fim da tarde/noite"; };
  const comPromo = itens.filter(i => i.promocao).reduce((s, i) => s + (Number(i.quantidade) || 0), 0);
  const tamanhos = pfRanking(itens, "tamanho").sort((a, b) => b[1] - a[1] || ordemTam(a[0], b[0]));
  const valores = compras.map(v => v.valor).filter(v => v != null).map(Number);
  const total = valores.reduce((s, x) => s + x, 0);
  const formas = pfRanking(compras.flatMap(v => (v.formas || []).map(f => ({ f }))), "f");
  let niverDias = null;
  if (c && c.aniversario_dia && c.aniversario_mes) {
    const ano = Number(hojeIso.slice(0, 4)), md = `-${String(c.aniversario_mes).padStart(2, "0")}-${String(c.aniversario_dia).padStart(2, "0")}`;
    let prox = ano + md; if (prox < hojeIso) prox = (ano + 1) + md;
    niverDias = pfDias(hojeIso, prox);
  }
  const mal = d.malinhas || [];
  const malLev = mal.reduce((s, x) => s + Number(x.levadas || 0), 0), malComp = mal.reduce((s, x) => s + Number(x.compradas || 0), 0);
  return {
    compras: compras.length, pecas, pri, ult, desde, media, prevista, atraso, niverDias,
    porCompra: compras.length ? pecas / compras.length : 0,
    tamanhos, cores: pfRanking(itens, "cor"), tipos: pfRanking(itens, i => i.tipo || i.categoria), tecidos: pfRanking(itens, "tecido"),
    especiais: pfRanking(itens, "edicao"), lojas: pfRanking(compras, "loja"), vendedoras: pfRanking(compras, "vendedora"),
    dias: pfRanking(compras, dia), periodos: pfRanking(compras, periodo),
    promoPct: pecas ? Math.round(100 * comPromo / pecas) : 0,
    devolvidas: d.devolvidas || [], devTam: pfRanking(d.devolvidas || [], "tamanho"),
    malinhas: mal, malLev, malComp, ajustes: d.ajustes || [], servicos: pfRanking((d.ajustes || []).map(a => ({ s: (a.servico || "").split(/[,;.]/)[0].trim().toLowerCase() })), "s"),
    visitas: d.visitas || [], olhadas: pfRanking((d.visitas || []).flatMap(x => (x.pecas || []).map(p => ({ p: [p.referencia, p.descricao].filter(Boolean).join(" ") }))), "p"),
    dono: !!d.dono, total, ticket: valores.length ? total / valores.length : 0, formas,
    produtos: new Set(itens.map(i => i.produto).filter(Boolean)),
  };
}

// sugestões: peças com estoque nos tamanhos dela, dos tipos que ela compra, que ela ainda não comprou
function perfilSugestoes(P, produtos, qtd, lojas) {
  const tams = P.tamanhos.slice(0, 2).map(x => x[0]); if (!tams.length) return [];
  const tipos = new Set(P.tipos.slice(0, 3).map(x => semAc(x[0]))), cores = new Set(P.cores.slice(0, 4).map(x => semAc(x[0])));
  const r = [];
  for (const p of produtos || []) {
    if (P.produtos.has(p.id)) continue;
    const vs = (p.variantes || []).filter(v => v.ativo !== false && tams.includes(v.tamanho) && (lojas || []).some(l => (qtd.get(chave(v.id, l.id)) || 0) > 0));
    if (!vs.length) continue;
    const tipoOk = tipos.has(semAc(p.categoria || "")) || [...tipos].some(t => t && semAc(p.descricao || "").includes(t));
    const corOk = vs.some(v => cores.has(semAc(v.cor || "")));
    r.push({ p, vs, nota: (tipoOk ? 2 : 0) + (corOk ? 1 : 0) });
  }
  return r.filter(x => x.nota > 0).sort((a, b) => b.nota - a.nota || String(a.p.referencia).localeCompare(String(b.p.referencia), "pt-BR", { numeric: true })).slice(0, 8);
}

// frases curtas para ler antes de atender
function perfilResumo(P) {
  const l = [], pct = (q, t) => t ? Math.round(100 * q / t) + "%" : "";
  const top = (rk, k, total) => rk.slice(0, k).map(([x, q]) => `${x} (${q}${total ? " · " + pct(q, total) : ""})`).join(", ");
  if (!P.compras) l.push("Ainda não comprou com a gente.");
  if (P.tamanhos.length) l.push(`Veste <b>${esc(P.tamanhos[0][0])}</b>${P.tamanhos.length > 1 ? ` — tamanhos: ${esc(top(P.tamanhos, 3, P.pecas))}` : ""}.`);
  if (P.cores.length) l.push(`Cores que mais leva: <b>${esc(P.cores.slice(0, 3).map(x => x[0]).join(", "))}</b>.`);
  if (P.tipos.length) l.push(`Mais compra: <b>${esc(P.tipos.slice(0, 3).map(x => x[0]).join(", "))}</b>${P.tecidos.length ? ` · tecido: ${esc(P.tecidos.slice(0, 2).map(x => x[0]).join(", "))}` : ""}.`);
  if (P.media) l.push(`Costuma voltar a cada <b>~${n(P.media)} dias</b>${P.atraso > 0 ? ` — <b style="color:var(--crit)">passou ${n(P.atraso)} dia(s) do costume</b>, bom momento para chamar` : P.prevista ? ` (próxima compra prevista por volta de ${dataBR(P.prevista)})` : ""}.`);
  else if (P.compras === 1 && P.desde != null) l.push(`Comprou uma vez, há ${n(P.desde)} dia(s).`);
  if (P.niverDias != null && P.niverDias <= 30) l.push(`🎂 Aniversário ${P.niverDias === 0 ? "<b>hoje</b>" : `em <b>${n(P.niverDias)} dia(s)</b>`}.`);
  if (P.especiais.length) l.push(`Já levou peça especial (${esc(P.especiais.slice(0, 2).map(x => x[0]).join(", "))}).`);
  if (P.pecas >= 3 && P.promoPct >= 50) l.push(`${P.promoPct}% das peças foram com desconto ou promoção.`);
  if (P.devolvidas.length) l.push(`Trocou/devolveu ${n(P.devolvidas.reduce((s, x) => s + Number(x.quantidade || 0), 0))} peça(s)${P.devTam.length ? ` (tamanho ${esc(P.devTam.map(x => x[0]).join(", "))})` : ""}: confira o tamanho na prova.`);
  if (P.servicos.length) l.push(`Costuma pedir ajuste: ${esc(P.servicos.slice(0, 2).map(x => x[0]).join(", "))}.`);
  if (P.malinhas.length) l.push(`${n(P.malinhas.length)} malinha(s)/reserva(s): levou ${n(P.malLev)} peça(s) e comprou ${n(P.malComp)}.`);
  if (P.dias.length && P.dias[0][1] >= 2) { const dd = P.dias[0][0]; l.push(`Costuma vir ${/^(domingo|s[aá]bado)$/.test(dd) ? "no" : "na"} ${esc(dd)}${P.periodos.length && P.periodos[0][1] >= 2 ? `, ${esc(P.periodos[0][0])}` : ""}.`); }
  if (P.lojas.length > 1 && P.lojas[0][1] > P.lojas[1][1]) l.push(`Compra mais na loja ${esc(P.lojas[0][0])}.`);
  return l;
}

async function perfilCliente(id, c, el) {
  if (!el) return;
  let d;
  try { d = checar(await sb.rpc("lin_cliente_perfil", { p_cliente: id })); }
  catch (e) { el.innerHTML = `<div class="mut">Perfil indisponível: ${esc(e.message)}</div>`; return; }
  if (!d) { el.innerHTML = ""; return; }   // sem a migração: o quadro só não aparece
  const P = perfilCalcular(d, hoje(), c), sug = perfilSugestoes(P, PRODUTOS, QTD, LOJAS);
  const res = perfilResumo(P);
  const lista = (rk, tot) => rk.length ? rk.slice(0, 6).map(([x, q]) => `<span class="tag" style="margin:0 4px 4px 0">${esc(x)} · ${n(q)}${tot ? ` (${Math.round(100 * q / tot)}%)` : ""}</span>`).join("") : '<span class="mut">—</span>';
  const kpi = (t, v, s) => `<div class="kpi"><small>${t}</small><b>${v}</b>${s ? `<span>${s}</span>` : ""}</div>`;
  const estoqueTxt = v => LOJAS.map(l => (QTD.get(chave(v.id, l.id)) || 0) > 0 ? l.nome : "").filter(Boolean).join(", ");
  el.innerHTML = `<div class="card" style="margin-top:12px">
      <h2>Perfil da cliente</h2>
      ${res.length ? `<ul class="pfres" style="margin:4px 0 10px;padding-left:18px;line-height:1.55">${res.map(x => `<li>${x}</li>`).join("")}</ul>` : ""}
      ${P.compras ? `<div class="kpis">
        ${kpi("Compras", n(P.compras), P.pri ? `desde ${dataBR(P.pri)}` : "")}
        ${kpi("Peças", n(P.pecas), `${P.porCompra.toLocaleString("pt-BR", { maximumFractionDigits: 1 })} por compra`)}
        ${kpi("Última compra", P.desde == null ? "—" : P.desde === 0 ? "hoje" : `há ${n(P.desde)} dia(s)`, dataBR(P.ult))}
        ${kpi("Volta a cada", P.media ? `~${n(P.media)} dias` : "—", P.media ? (P.atraso > 0 ? `${n(P.atraso)} dia(s) além do costume` : `prevista ${dataBR(P.prevista)}`) : "precisa de 2 compras")}
        ${P.dono ? kpi("Total comprado", brl(P.total), `ticket médio ${brl(P.ticket)}`) : ""}</div>
      <div class="grade2">
        <div><b>Tamanhos</b><div>${lista(P.tamanhos, P.pecas)}</div></div>
        <div><b>Cores</b><div>${lista(P.cores, P.pecas)}</div></div>
        <div><b>Tipos de peça</b><div>${lista(P.tipos, P.pecas)}</div></div>
        <div><b>Tecidos</b><div>${lista(P.tecidos, P.pecas)}</div></div>
        <div><b>Loja e quem atendeu</b><div>${lista(P.lojas)}${lista(P.vendedoras)}</div></div>
        <div><b>Quando costuma vir</b><div>${lista(P.dias)}${lista(P.periodos)}</div></div>
        ${P.dono && P.formas.length ? `<div><b>Como paga</b> <span class="mut">(só a Dona vê)</span><div>${lista(P.formas.map(([f, q]) => [FORMAS[f] || f, q]))}</div></div>` : ""}
      </div>` : ""}
      ${sug.length ? `<h2 style="font-size:15px;margin:12px 0 4px">Pode gostar <span class="mut">· em estoque nos tamanhos dela, ainda não comprou</span></h2>
        ${sug.map(({ p, vs }) => `<div class="vlin"><span><b>${esc(p.referencia)}</b> ${esc(p.descricao)}<br><span class="mut">${vs.map(v => `${esc(v.cor)} ${esc(v.tamanho)}${v.edicao ? " ★" : ""} (${esc(estoqueTxt(v))})`).join(" · ")}</span></span>${typeof mostrarCliente === "function" && typeof VIDEOS !== "undefined" && VIDEOS && VIDEOS[p.id] ? `<button type="button" class="lnk" data-pfvid="${p.id}">▶ Mostrar</button>` : ""}</div>`).join("")}` : ""}
      ${P.compras ? `<h2 style="font-size:15px;margin:12px 0 4px">O que já comprou <span class="mut">· ${n(P.pecas)} peça(s)</span></h2>
        <div class="tw"><table><thead><tr><th>Data</th><th>Peças</th><th>Loja</th><th>Atendeu</th>${P.dono ? '<th class="num">Valor</th>' : ""}</tr></thead><tbody>
        ${d.compras.map(v => `<tr><td style="white-space:nowrap">${dataBR(v.data)}<br><span class="mut">nº ${v.id}</span></td>
          <td>${(v.itens || []).map(i => `${esc(i.referencia || "")} ${esc(i.descricao || "")} · <b>${esc(i.cor || "")} ${esc(i.tamanho || "")}</b>${i.edicao ? ` ★ ${esc(i.edicao)}` : ""}${Number(i.quantidade) > 1 ? ` · ${n(i.quantidade)} un.` : ""}`).join("<br>")}</td>
          <td>${esc(v.loja || "—")}</td><td>${esc(v.vendedora || "—")}</td>${P.dono ? `<td class="num">${brl(v.valor)}</td>` : ""}</tr>`).join("")}</tbody></table></div>` : ""}
      ${P.devolvidas.length ? `<h2 style="font-size:15px;margin:12px 0 4px">Peças trocadas ou devolvidas</h2>${P.devolvidas.map(x => `<div class="vlin"><span>${dataBR(x.data)} · ${esc(x.referencia || "")} ${esc(x.descricao || "")} · ${esc(x.cor || "")} ${esc(x.tamanho || "")}${Number(x.quantidade) > 1 ? ` · ${n(x.quantidade)} un.` : ""}</span></div>`).join("")}` : ""}
      ${P.ajustes.length ? `<h2 style="font-size:15px;margin:12px 0 4px">Ajustes</h2>${P.ajustes.map(a => `<div class="vlin"><span>${a.em ? dataBR(String(a.em).slice(0, 10)) : "—"} · ${esc(a.peca || "")} · ${esc(a.servico || "")}</span></div>`).join("")}` : ""}
      ${P.visitas.length ? `<h2 style="font-size:15px;margin:12px 0 4px">Visitas sem compra</h2>${P.visitas.map(x => `<div class="vlin" style="display:block"><span>${dataBR(x.data)} · ${esc(x.loja || "")}${(x.pecas || []).length ? ` · olhou ${esc(x.pecas.map(p => [p.referencia, p.descricao, p.cor, p.tamanho].filter(Boolean).join(" ")).join("; "))}` : ""}${x.observacao ? `<br><span class="mut">${esc(x.observacao)}</span>` : ""}</span></div>`).join("")}` : ""}
    </div>`;
  el.querySelectorAll("[data-pfvid]").forEach(b => b.onclick = () => mostrarCliente(b.dataset.pfvid));
}
