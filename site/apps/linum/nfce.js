// Sistema Linum 2.72 — NFC-e da venda (pedido do Marco em 01/12/2026). Só a Dona e a equipe Nervia (fase de testes).
// Na boleta da venda: emitir (com CPF opcional), imprimir o DANFE NFC-e (montado do XML autorizado, com o QR Code),
// cancelar (justificativa de 15+ caracteres) e consultar uma tentativa que ficou sem resposta. "Configurar NFC-e" = dados
// 2.73: "Observação na nota" (sai no DANFE e no XML) e "Observação interna" (só a Linum vê, editável depois); venda de
// R$ 10.000 ou mais sem CPF pede confirmação antes de enviar.
// do emitente, regras fiscais, série/números, ambiente (homologação = testes, sem valor fiscal; produção = nota de verdade).
// A emissão é feita pela função linum-nfce (assina com o A1 da Linum guardado no Buscador e envia à SEFAZ Virtual do RS,
// que autoriza a NFC-e do RJ). Usa do index: sb, $, esc, brl, dataBR, dono, msg, TZ.

// 2.80 (decisões do Marco): venda paga INTEIRA com crédito de troca/devolução não emite nota (a nota saiu na compra original
// da peça); paga em parte com crédito, a nota sai só da diferença, com o crédito como desconto (a função linum-nfce monta).
// 2.75: tributos aproximados (tabela do IBPT importada em Configurar NFC-e; Lei 12.741/2012) e inutilização de números
// (nota recusada/sem resposta, na boleta; faixa de números sem nota, em Configurar NFC-e).
// 2.94: dois emitentes — Linum Ipanema (padrão) e Linum Gávea (MEI). Na boleta, "Emitir por" vem em Ipanema e pode ser
// trocado para a Gávea (decisão do Marco com o contador em 10/12/2026); cada emitente tem a sua configuração, série e números.
const NFCE_SIT = { enviando: "enviando", autorizada: "autorizada", rejeitada: "recusada", erro: "sem resposta", cancelada: "cancelada", inutilizada: "número inutilizado" };

async function nfceFuncao(body) {
  const { data, error } = await sb.functions.invoke("linum-nfce", { body });
  if (error) { let m = error.message; try { const j = await error.context.json(); m = j.mensagem || m; } catch (e) { /* sem corpo */ } throw new Error(m); }
  return data;
}

// quadro "Nota fiscal (NFC-e)" dentro da boleta
async function nfcePainel(v, c, el, reabrir) {
  if (!el || !controla()) return;   // 2.99: o Estoque só vê e imprime as notas já emitidas (emitir é da Dona/admin)
  const ehDono = dono();
  const [{ data: notas, error }, { data: cfgs }] = await Promise.all([
    sb.from("lin_nfce").select("id, emitente, ambiente, serie, numero, chave, situacao, cstat, xmotivo, protocolo, autorizada_em, valor, dest_cpf, cancel_motivo, obs_nota, obs_interna, criado_em")
      .eq("venda_id", v.id).order("id", { ascending: false }),
    sb.from("lin_nfce_config").select("id, nome, cnpj, ambiente, ie, razao, logradouro, cep").order("id"),
  ]);
  if (error) { el.innerHTML = ""; return; }   // sem a migração: o quadro só não aparece
  const emits = cfgs || [];
  const nomeEm = id => { const x = emits.find(e => e.id === id); return x ? x.nome || "CNPJ " + x.cnpj : ""; };
  // emitente escolhido: o da tentativa pendente desta venda, senão o que estava escolhido, senão Ipanema (1)
  const pend = (notas || []).find(x => ["rejeitada", "erro", "enviando"].includes(x.situacao));
  if (pend) el.dataset.emit = pend.emitente || 1;
  const eid = +(el.dataset.emit || 1);
  const cfg = emits.find(e => e.id === eid) || emits[0];
  const amb = cfg ? cfg.ambiente : 2;
  // 3.0: nota válida (produção, qualquer emitente) encerra a emissão da venda até ser cancelada
  const valida = (notas || []).find(x => x.situacao === "autorizada" && x.ambiente === 1);
  const autorizada = valida || (notas || []).find(x => x.situacao === "autorizada" && x.ambiente === amb);
  const soCredito = Number(v.credito_usado) > 0 && Number(v.credito_usado) >= Number(v.valor_total);   // 2.80: paga inteira com crédito = sem nota
  // 2.97: "Emitir por" aparece também quando a venda já tem nota autorizada pelo emitente escolhido (ex.: nota de teste da Ipanema e a Gávea em produção)
  const selEmit = emits.length > 1 ? `<label for="nfemit">Emitir por</label><select id="nfemit"${pend ? ' disabled title="Há uma tentativa sem autorização por este emitente: tente de novo ou inutilize o número antes de trocar"' : ""}>
        ${emits.map(e => `<option value="${e.id}"${e.id === eid ? " selected" : ""}>${esc(e.nome || e.cnpj)} · CNPJ ${esc(e.cnpj.replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, "$1.$2.$3/$4-$5"))}${e.ambiente === 2 ? " (homologação)" : ""}</option>`).join("")}</select>` : "";
  const cpfCli = c && c.cpf ? String(c.cpf).replace(/\D/g, "") : "";
  el.innerHTML = `<div class="campo"><b>Nota fiscal (NFC-e)</b> ${!ehDono ? "" : amb === 2 && !valida ? '<span class="tag fora" title="Ambiente de testes da SEFAZ: a nota não tem valor fiscal">homologação</span>' : '<span class="tag ok">produção</span>'}
    ${(notas || []).map(x => `<div class="vlin"><span>${x.ambiente === 2 ? "Teste · " : ""}${emits.length > 1 ? `<b>${esc(nomeEm(x.emitente))}</b> · ` : ""}nº ${x.numero} série ${x.serie} · <b>${NFCE_SIT[x.situacao] || x.situacao}</b>
      ${x.situacao === "autorizada" ? `<span class="mut"> · protocolo ${esc(x.protocolo)}</span>` : ""}
      ${x.situacao === "rejeitada" || x.situacao === "erro" ? `<br><span class="mut">${esc([x.cstat, x.xmotivo].filter(Boolean).join(" "))}</span>` : ""}
      ${x.situacao === "cancelada" ? `<br><span class="mut">${esc(x.cancel_motivo)}</span>` : ""}
      ${x.obs_nota ? `<br><span class="mut">Na nota: ${esc(x.obs_nota)}</span>` : ""}
      <br><span class="mut">Interna: ${x.obs_interna ? esc(x.obs_interna) : "—"}</span>${ehDono ? ` <button type="button" class="lnk" data-nfobs="${x.id}">editar</button>` : ""}</span>
      <span>${x.situacao === "autorizada" ? `<button type="button" class="lnk" data-nfterm="${x.id}">Imprimir na térmica</button> · <button type="button" class="lnk" data-nfdanfe="${x.id}">DANFE (página)</button> · <button type="button" class="lnk" data-nfxml="${x.id}">XML</button>${ehDono ? ` · <button type="button" class="lnk" data-nfcanc="${x.id}" style="color:var(--crit)">Cancelar</button>` : ""}` : ""}
      ${x.situacao === "cancelada" ? `<button type="button" class="lnk" data-nfterm="${x.id}">Imprimir na térmica</button> · <button type="button" class="lnk" data-nfdanfe="${x.id}">DANFE (página)</button> · <button type="button" class="lnk" data-nfxml="${x.id}">XML da nota</button> · <button type="button" class="lnk" data-nfxmlc="${x.id}">XML do cancelamento</button>` : ""}
      ${ehDono && (x.situacao === "erro" || x.situacao === "enviando") ? `<button type="button" class="lnk" data-nfcons="${x.id}">Consultar na SEFAZ</button>` : ""}
      ${ehDono && ["rejeitada", "erro", "enviando"].includes(x.situacao) ? `${x.situacao !== "rejeitada" ? " · " : ""}<button type="button" class="lnk" data-nfinut="${x.id}" title="Para a nota que não vai mais ser emitida com este número">Inutilizar número</button>` : ""}</span></div>`).join("")}
    ${!ehDono ? `<div class="mut">${(notas || []).some(x => x.situacao === "autorizada" || x.situacao === "cancelada") ? "Para emitir ou cancelar uma nota, fale com a Dona." : "Esta venda ainda não tem nota emitida. A nota é emitida pela Dona."}</div>` : ""}
    ${ehDono && !v.cancelada_em && valida ? `<div class="mut">Esta venda já tem nota fiscal válida${emits.length > 1 ? ` pela ${esc(nomeEm(valida.emitente))}` : ""}. Para emitir outra, cancele essa antes.</div>` : ""}
    ${ehDono && !v.cancelada_em && autorizada && !valida && !soCredito && emits.length > 1 ? `<div class="duas"><div class="mut" style="align-self:end">Esta venda já tem nota autorizada pela ${esc(cfg.nome || "empresa")}${amb === 2 ? " em teste (homologação)" : ""}. Para emitir pela outra empresa, troque em "Emitir por".</div><div>${selEmit}</div></div>` : ""}
    ${ehDono && !v.cancelada_em && !autorizada && soCredito ? '<div class="msg info">Venda paga inteira com crédito de troca/devolução: não se emite nota fiscal, porque a nota já saiu na compra original da peça.</div>' : ""}
    ${ehDono && !v.cancelada_em && !autorizada && Number(v.credito_usado) > 0 && !soCredito ? `<div class="msg info">Venda com crédito de troca/devolução: a nota sai só da diferença paga (${brl(Number(v.valor_total) - Number(v.credito_usado))}); o crédito de ${brl(v.credito_usado)} entra como desconto.</div>` : ""}
    ${ehDono && !v.cancelada_em && !autorizada && !soCredito ? `<div class="duas"><div><label for="nfcpf">CPF na nota (opcional)</label><input id="nfcpf" inputmode="numeric" maxlength="14" value="${esc(cpfCli)}" placeholder="só se a cliente pedir"></div>
      <div>${selEmit}</div></div>
      <div class="duas"><div><label for="nfobsn">Observação na nota <span class="mut">(sai impressa)</span></label><textarea id="nfobsn" rows="2" maxlength="500" placeholder="ex.: troca em até 30 dias com a etiqueta"></textarea></div>
      <div><label for="nfobsi">Observação interna <span class="mut">(só a Linum vê)</span></label><textarea id="nfobsi" rows="2" maxlength="500" placeholder="ex.: cliente pediu a nota por WhatsApp"></textarea></div></div>
      <div class="duas"><div></div><div style="align-self:end"><button type="button" class="bt pri" id="nfemitir">${(notas || []).some(x => x.ambiente === amb && ["rejeitada", "erro", "enviando"].includes(x.situacao)) ? "Tentar de novo" : "Emitir NFC-e"}</button></div></div>` : ""}
    ${ehDono && (!cfg || !cfg.ie || !cfg.razao || !cfg.logradouro || !cfg.cep ? `<div class="msg err">Antes de emitir pela ${esc(cfg ? cfg.nome : "loja")}, complete a configuração (inscrição estadual, razão social, endereço) em Configurar NFC-e.</div>` : "")}
    <div id="nferr"></div>
    ${ehDono ? '<div class="acoes" style="justify-content:flex-start"><button type="button" class="lnk" id="nfcfg">Configurar NFC-e</button></div>' : ""}</div>`;
  const erroEm = m => { $("nferr").innerHTML = `<div class="msg err">${esc(m)}</div>`; };
  const okEm = m => { $("nferr").innerHTML = `<div class="msg ok">${esc(m)}</div>`; };
  if ($("nfcfg")) $("nfcfg").onclick = () => nfceConfig(() => nfcePainel(v, c, el, reabrir), eid);
  if ($("nfemit")) $("nfemit").onchange = () => { el.dataset.emit = $("nfemit").value; nfcePainel(v, c, el, reabrir); };
  if ($("nfemitir")) $("nfemitir").onclick = async () => {
    const cpf = $("nfcpf").value.replace(/\D/g, "");
    if (Number(v.valor_total) >= 10000 && !cpf &&
        !confirm(`Esta venda é de ${brl(v.valor_total)}. Pela regra geral da NFC-e, venda de R$ 10.000 ou mais precisa do CPF da cliente.\n\nEmitir mesmo assim sem CPF?`)) return;
    if (eid !== 1 && !confirm(`Emitir esta nota pelo CNPJ da ${cfg.nome} (${cfg.cnpj})?`)) return;
    const b = $("nfemitir"); b.disabled = true; b.textContent = "Enviando à SEFAZ…";
    try {
      const r = await nfceFuncao({ acao: "emitir", venda: v.id, emitente: eid, cpf: $("nfcpf").value, obs_nota: $("nfobsn").value, obs_interna: $("nfobsi").value });
      await nfcePainel(v, c, el, reabrir);
      (r.ok ? okEm : erroEm)(r.mensagem);
    } catch (e) { await nfcePainel(v, c, el, reabrir); erroEm(e.message); }
  };
  el.querySelectorAll("[data-nfcons]").forEach(b => b.onclick = async () => {
    try { const r = await nfceFuncao({ acao: "consultar", id: +b.dataset.nfcons }); await nfcePainel(v, c, el, reabrir); okEm(`SEFAZ: ${r.mensagem}`); }
    catch (e) { erroEm(e.message); }
  });
  el.querySelectorAll("[data-nfcanc]").forEach(b => b.onclick = async () => {
    const motivo = prompt("Motivo do cancelamento (pelo menos 15 letras). A SEFAZ só aceita o cancelamento logo depois da emissão.");
    if (motivo === null) return;
    if (motivo.trim().length < 15) return erroEm("O motivo precisa de pelo menos 15 caracteres.");
    try { const r = await nfceFuncao({ acao: "cancelar", id: +b.dataset.nfcanc, motivo }); await nfcePainel(v, c, el, reabrir); (r.ok ? okEm : erroEm)(r.mensagem); }
    catch (e) { erroEm(e.message); }
  });
  el.querySelectorAll("[data-nfinut]").forEach(b => b.onclick = async () => {
    const n = (notas || []).find(x => x.id === +b.dataset.nfinut);
    const motivo = prompt(`Inutilizar o nº ${n.numero} (série ${n.serie}) na SEFAZ? Use quando a nota NÃO vai mais sair com este número; a venda pode emitir de novo com outro.\n\nJustificativa (pelo menos 15 letras):`, "Nota recusada pela SEFAZ, emitida com outro número");
    if (motivo === null) return;
    if (motivo.trim().length < 15) return erroEm("A justificativa precisa de pelo menos 15 caracteres.");
    b.disabled = true; b.textContent = "Inutilizando…";
    try { const r = await nfceFuncao({ acao: "inutilizar", id: n.id, motivo }); await nfcePainel(v, c, el, reabrir); (r.ok ? okEm : erroEm)(r.mensagem); }
    catch (e) { await nfcePainel(v, c, el, reabrir); erroEm(e.message); }
  });
  el.querySelectorAll("[data-nfobs]").forEach(b => b.onclick = async () => {
    const n = (notas || []).find(x => x.id === +b.dataset.nfobs);
    const t = prompt("Observação interna da nota (só a Linum vê; não vai para a SEFAZ):", n.obs_interna || "");
    if (t === null) return;
    const { error: e } = await sb.rpc("lin_nfce_obs_salvar", { p_id: n.id, p_texto: t });
    if (e) return erroEm(e.message);
    await nfcePainel(v, c, el, reabrir); okEm("Observação interna salva.");
  });
  el.querySelectorAll("[data-nfterm]").forEach(b => b.onclick = () => nfceTermica(+b.dataset.nfterm).catch(e => erroEm(e.message)));
  el.querySelectorAll("[data-nfdanfe]").forEach(b => b.onclick = () => nfceDanfe(+b.dataset.nfdanfe).catch(e => erroEm(e.message)));
  el.querySelectorAll("[data-nfxml]").forEach(b => b.onclick = () => nfceBaixarXml(+b.dataset.nfxml).catch(e => erroEm(e.message)));
  el.querySelectorAll("[data-nfxmlc]").forEach(b => b.onclick = () => nfceBaixarXml(+b.dataset.nfxmlc, true).catch(e => erroEm(e.message)));
}

// baixa o XML guardado da nota (nfeProc) ou o do cancelamento (2.96)
async function nfceBaixarXml(id, cancelamento) {
  const { data, error: e } = await sb.from("lin_nfce").select("chave, numero, xml, cancel_xml").eq("id", id).single();
  if (e) throw new Error(e.message);
  const xml = cancelamento ? data.cancel_xml : data.xml;
  if (!xml) throw new Error(cancelamento ? "Esta nota não tem o XML do cancelamento guardado." : "Esta nota não tem XML guardado.");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([xml], { type: "application/xml" }));
  a.download = `${data.chave || "nfce-" + data.numero}-${cancelamento ? "cancelamento" : "nfce"}.xml`; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

// aba Notas fiscais (2.96, pedido do Marco): todas as notas, com filtros, impressão, XML e CSV. Só a Dona/admin.
const FNF = { de: "", ate: "", emit: "", sit: "", amb: "1" };
async function telaNotas() {
  if (!FNF.de) { FNF.de = hoje().slice(0, 8) + "01"; FNF.ate = hoje(); }
  $("tela").innerHTML = '<div class="card">Carregando…</div>';
  let notas, cfgs;
  try {
    const iniUtc = new Date(FNF.de + "T00:00:00-03:00").toISOString(), fimUtc = new Date(new Date(FNF.ate + "T00:00:00-03:00").getTime() + 864e5).toISOString();
    [notas, cfgs] = await Promise.all([
      todas(() => {
        let q = sb.from("lin_nfce").select("id, venda_id, emitente, ambiente, serie, numero, chave, situacao, cstat, xmotivo, protocolo, autorizada_em, criado_em, valor, dest_cpf, cancelada_em, cancel_motivo, obs_nota, obs_interna, criado_nome")
          .gte("criado_em", iniUtc).lt("criado_em", fimUtc).order("criado_em", { ascending: false }).order("id", { ascending: false });
        if (FNF.amb) q = q.eq("ambiente", +FNF.amb);
        if (FNF.emit) q = q.eq("emitente", +FNF.emit);
        if (FNF.sit) q = q.eq("situacao", FNF.sit);
        return q;
      }),
      sb.from("lin_nfce_config").select("id, nome, cnpj").order("id").then(r => { if (r.error) throw new Error(r.error.message); return r.data; })]);
  } catch (e) { $("tela").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; return; }
  const nomeEm = id => { const c = cfgs.find(x => x.id === (id || 1)); return c ? (c.nome || nfceCnpj(c.cnpj)) : "—"; };
  const quandoN = x => new Date(x.autorizada_em || x.criado_em).toLocaleString("pt-BR", { timeZone: TZ, dateStyle: "short", timeStyle: "short" });
  const soma = s => notas.filter(x => x.situacao === s).reduce((t, x) => t + Number(x.valor), 0);
  const cont = s => notas.filter(x => x.situacao === s).length;
  const temImp = x => x.situacao === "autorizada" || x.situacao === "cancelada";
  $("tela").innerHTML = `
    <div class="cabtela"><h2>Notas fiscais (NFC-e)</h2><span class="noprint" style="display:flex;gap:8px"><button class="bt" id="nfcsv">Baixar CSV</button><button class="bt" id="nfimp">Imprimir lista</button></span></div>
    <div class="filtros noprint">
      <label class="chk">De <input type="date" id="nfde" value="${FNF.de}" style="width:auto"></label>
      <label class="chk">até <input type="date" id="nfate" value="${FNF.ate}" style="width:auto"></label>
      <select id="nfem" aria-label="Emitente"><option value="">Todos os emitentes</option>${cfgs.map(c => `<option value="${c.id}" ${String(c.id) === FNF.emit ? "selected" : ""}>${esc(c.nome || nfceCnpj(c.cnpj))}</option>`).join("")}</select>
      <select id="nfsit" aria-label="Situação"><option value="">Todas as situações</option>${Object.entries(NFCE_SIT).map(([k, t]) => `<option value="${k}" ${k === FNF.sit ? "selected" : ""}>${esc(t)}</option>`).join("")}</select>
      <select id="nfamb" aria-label="Ambiente"><option value="1" ${FNF.amb === "1" ? "selected" : ""}>Produção (valem)</option><option value="2" ${FNF.amb === "2" ? "selected" : ""}>Teste (homologação)</option><option value="" ${FNF.amb === "" ? "selected" : ""}>Produção e teste</option></select>
    </div>
    <div class="kpis">
      <div class="kpi"><small>Autorizadas</small><b>${brl(soma("autorizada"))}</b><span>${n(cont("autorizada"))} nota(s)</span></div>
      <div class="kpi"><small>Canceladas</small><b>${brl(soma("cancelada"))}</b><span>${n(cont("cancelada"))} nota(s)</span></div>
      <div class="kpi"><small>Recusadas / sem resposta</small><b>${n(cont("rejeitada") + cont("erro") + cont("enviando"))}</b><span>precisam de atenção</span></div>
      <div class="kpi"><small>Números inutilizados</small><b>${n(cont("inutilizada"))}</b><span>no período</span></div>
    </div>
    <div class="card noprint"><div class="duas"><div><label for="nfvnum">${dono() ? "Emitir ou ver" : "Ver e imprimir"} a nota de uma venda</label><input id="nfvnum" inputmode="numeric" maxlength="9" placeholder="nº da venda"></div>
      <div style="align-self:end"><button type="button" class="bt pri" id="nfvabrir">Abrir a venda</button></div></div>
      <div class="mut">O número está na boleta e na lista de vendas. A nota sai na térmica ou em página (DANFE).</div></div>
    <div class="card"><div id="nflmsg"></div><div class="tw"><table id="nftab"><thead><tr><th>Quando</th><th>Nota</th><th>Emitente</th><th>Venda</th><th>Situação</th><th class="num">Valor</th><th class="noprint"></th></tr></thead><tbody>
      ${notas.length ? notas.map(x => `<tr><td>${quandoN(x)}</td>
        <td>nº ${x.numero} série ${x.serie}${x.ambiente === 2 ? ' <span class="tag fora">teste</span>' : ""}${x.dest_cpf ? `<br><span class="mut">CPF ${esc(nfceCpf(x.dest_cpf))}</span>` : ""}</td>
        <td>${esc(nomeEm(x.emitente))}</td>
        <td><button type="button" class="lnk" data-nfv="${x.venda_id}">nº ${x.venda_id}</button></td>
        <td><b>${esc(NFCE_SIT[x.situacao] || x.situacao)}</b>${x.situacao === "cancelada" ? `<br><span class="mut">${esc(x.cancel_motivo)}</span>` : ""}${["rejeitada", "erro"].includes(x.situacao) && (x.cstat || x.xmotivo) ? `<br><span class="mut">${esc([x.cstat, x.xmotivo].filter(Boolean).join(" "))}</span>` : ""}${x.obs_interna ? `<br><span class="mut">Interna: ${esc(x.obs_interna)}</span>` : ""}</td>
        <td class="num">${brl(x.valor)}</td>
        <td class="noprint">${temImp(x) ? `<button type="button" class="lnk" data-nfterm="${x.id}">Térmica</button> · <button type="button" class="lnk" data-nfdanfe="${x.id}">DANFE</button> · <button type="button" class="lnk" data-nfxml="${x.id}">XML</button>${x.situacao === "cancelada" ? ` · <button type="button" class="lnk" data-nfxmlc="${x.id}">XML do cancelamento</button>` : ""}` : ""}</td></tr>`).join("")
      : '<tr><td colspan="7" class="mut">Nenhuma nota neste período com estes filtros.</td></tr>'}
    </tbody></table></div>
    <div class="mut" style="margin-top:6px">Data = autorização da nota (ou a tentativa, quando não foi autorizada). A nota cancelada continua aqui e sai impressa com a tarja "NFC-e CANCELADA". Clique no número da venda para abrir a boleta.</div></div>`;
  const erroL = m => { $("nflmsg").innerHTML = `<div class="msg err">${esc(m)}</div>`; };
  [["nfde", "de"], ["nfate", "ate"], ["nfem", "emit"], ["nfsit", "sit"], ["nfamb", "amb"]].forEach(([id, k]) => $(id).onchange = e => { FNF[k] = e.target.value || (k === "de" || k === "ate" ? FNF[k] : ""); telaNotas(); });
  $("nfimp").onclick = () => window.print();
  document.querySelectorAll("#nftab [data-nfterm]").forEach(b => b.onclick = () => nfceTermica(+b.dataset.nfterm).catch(e => erroL(e.message)));
  document.querySelectorAll("#nftab [data-nfdanfe]").forEach(b => b.onclick = () => nfceDanfe(+b.dataset.nfdanfe).catch(e => erroL(e.message)));
  document.querySelectorAll("#nftab [data-nfxml]").forEach(b => b.onclick = () => nfceBaixarXml(+b.dataset.nfxml).catch(e => erroL(e.message)));
  document.querySelectorAll("#nftab [data-nfxmlc]").forEach(b => b.onclick = () => nfceBaixarXml(+b.dataset.nfxmlc, true).catch(e => erroL(e.message)));
  const abrirV = () => { const id = Number($("nfvnum").value.replace(/\D/g, "")); if (!id) return erroL("Digite o número da venda."); nfceVendaDlg(id, telaNotas).catch(e => erroL(e.message)); };
  $("nfvabrir").onclick = abrirV;
  $("nfvnum").onkeydown = e => { if (e.key === "Enter") abrirV(); };
  document.querySelectorAll("#nftab [data-nfv]").forEach(b => b.onclick = async () => {
    const id = Number(b.dataset.nfv);
    if (!dono()) return nfceVendaDlg(id, telaNotas).catch(e => erroL(e.message));   // 2.98: o Estoque abre só o resumo para a nota
    if (!VENDAS.find(v => v.id === id)) { try { VENDAS.push(...checar(await sb.from("lin_vendas").select("*").eq("id", id))); ITENS.push(...checar(await sb.from("lin_venda_itens").select("*").eq("venda_id", id))); await carregarClientes(); } catch (e) { return erroL(e.message); } }
    verVenda(id);
  });
  $("nfcsv").onclick = () => {
    const c = x => `"${String(x ?? "").replace(/"/g, '""')}"`, num = x => Number(x || 0).toFixed(2).replace(".", ",");
    const linhas = [["Quando", "Ambiente", "Emitente", "Número", "Série", "Chave", "Situação", "Protocolo", "Venda", "CPF", "Valor", "Motivo do cancelamento", "Observação na nota", "Observação interna"].map(c).join(";"),
      ...notas.map(x => [quandoN(x), x.ambiente === 1 ? "produção" : "teste", nomeEm(x.emitente), x.numero, x.serie, x.chave, NFCE_SIT[x.situacao] || x.situacao, x.protocolo,
        x.venda_id, x.dest_cpf, num(x.valor), x.cancel_motivo, x.obs_nota, x.obs_interna].map(c).join(";"))];
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob(["\ufeff" + linhas.join("\r\n")], { type: "text/csv;charset=utf-8" }));
    a.download = `notas-fiscais-linum-${FNF.de}-a-${FNF.ate}.csv`; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };
}

// 2.98: resumo da venda (sem comissão) com o quadro da nota; 2.99: o Estoque só vê e imprime (não lê as vendas das outras)
async function nfceVendaDlg(id, depois) {
  const { data: r, error } = await sb.rpc("lin_nfce_venda", { p_venda: id });
  if (error) throw new Error(error.message);
  const v = r.venda, its = r.itens || [], c = r.cliente, f = $("dlgf");
  $("dlg").classList.add("largo");
  f.innerHTML = `<h3>Venda nº ${v.id}${v.cancelada_em ? ' <span class="tag">cancelada</span>' : ""}</h3>
    <div class="mut">${dataBR(v.data)} · ${esc(r.loja || "")} · vendedora ${esc(v.vendedora_nome || "")}</div>
    <div class="campo"><b>Cliente:</b> ${c ? esc(c.nome) : '<span class="mut">não informado</span>'}</div>
    <div class="campo tw"><table><thead><tr><th>Peça</th><th class="num">Qtd</th><th class="num">Total</th></tr></thead><tbody>
      ${its.map(i => `<tr><td><b>${esc(i.referencia)}</b> ${esc(i.descricao)}<br><span class="mut">${esc([i.cor, i.tamanho, i.edicao].filter(Boolean).join(" · "))}</span></td><td class="num">${n(i.quantidade)}</td><td class="num">${brl(i.valor_total)}</td></tr>`).join("")}
    </tbody></table></div>
    <div class="campo"><div class="vlin"><span>Total da venda</span><b>${brl(v.valor_total)}</b></div>
      ${Number(v.credito_usado) > 0 ? `<div class="vlin"><span>Crédito de troca usado</span><span>${brl(v.credito_usado)}</span></div>` : ""}
      ${(v.pagamentos || []).map(p => `<div class="vlin"><span>${esc(FORMAS[p.forma] || p.forma)}${Number(p.parcelas) > 1 ? ` · ${p.parcelas}x` : ""}</span><span>${brl(p.valor)}</span></div>`).join("")}</div>
    <div id="vnfce"></div>
    <div class="acoes"><button type="button" class="bt pri" id="vfechar">Fechar</button></div>`;
  $("vfechar").onclick = () => { $("dlg").close(); if (depois) depois(); };
  if (!$("dlg").open) $("dlg").showModal();
  nfcePainel(v, c, $("vnfce"), () => nfceVendaDlg(id, depois));
}

// configuração do emitente (só a Dona/admin)
async function nfceConfig(depois, eid = 1) {
  const { data: todos, error } = await sb.from("lin_nfce_config").select("*").order("id");
  const c = (todos || []).find(x => x.id === eid) || (todos || [])[0];
  const d = $("dlg2"), f = $("dlg2f");
  if (error || !c) { f.innerHTML = `<h3>NFC-e</h3><div class="msg err">${esc(error ? error.message : "Configuração não encontrada")}</div><div class="acoes"><button class="bt">Fechar</button></div>`; d.showModal(); return; }
  const campo = (k, rot, extra = "") => `<div><label for="nfc_${k}">${rot}</label><input id="nfc_${k}" value="${esc(c[k] ?? "")}" ${extra}></div>`;
  f.innerHTML = `<h3>Configurar NFC-e</h3>
    ${(todos || []).length > 1 ? `<div class="campo"><label for="nfc_emit">Emitente</label><select id="nfc_emit">${todos.map(x => `<option value="${x.id}"${x.id === c.id ? " selected" : ""}>${esc(x.nome || x.cnpj)}</option>`).join("")}</select>
      <div class="mut">Cada emitente (CNPJ) tem a sua configuração, série e numeração. Na boleta, a nota vem pela Linum Ipanema e pode ser trocada.</div></div>` : ""}
    <div class="campo"><label for="nfc_ambiente">Ambiente</label><select id="nfc_ambiente">
      <option value="2"${c.ambiente === 2 ? " selected" : ""}>Homologação (testes, sem valor fiscal)</option>
      <option value="1"${c.ambiente === 1 ? " selected" : ""}>Produção (nota fiscal de verdade)</option></select>
      <div class="mut">Produção só depois de testar em homologação e de o contador conferir CFOP, CSOSN e a série.</div></div>
    <div class="campo"><b>Emitente</b>
      <div class="duas">${campo("nome", "Nome no Linum", 'maxlength="40"')}<div></div></div>
      <div class="duas">${campo("cnpj", "CNPJ", 'inputmode="numeric"')}${campo("ie", "Inscrição estadual", 'inputmode="numeric"')}</div>
      <div class="duas">${campo("razao", "Razão social", 'maxlength="60"')}${campo("fantasia", "Nome fantasia", 'maxlength="60"')}</div>
      <div class="duas">${campo("logradouro", "Rua", 'maxlength="60"')}${campo("numero", "Número", 'maxlength="60"')}</div>
      <div class="duas">${campo("complemento", "Complemento", 'maxlength="60"')}${campo("bairro", "Bairro", 'maxlength="60"')}</div>
      <div class="duas">${campo("cep", "CEP", 'inputmode="numeric"')}${campo("fone", "Telefone", 'inputmode="numeric"')}</div>
      <div class="duas">${campo("municipio", "Município")}${campo("cod_municipio", "Código IBGE do município", 'inputmode="numeric"')}</div></div>
    <div class="campo"><b>Regras fiscais</b> <span class="mut">(conferir com o contador)</span>
      <div class="duas">${campo("crt", "CRT (1 = Simples Nacional, 4 = MEI)")}${campo("cfop", "CFOP produção própria (roupas)")}</div>
      <div class="duas">${campo("cfop_revenda", "CFOP revenda (bolsas, bijuteria)")}<div class="mut" style="align-self:end">A classificação tributária da peça diz se é revenda.</div></div>
      <div class="duas">${campo("csosn", "CSOSN")}${campo("origem", "Origem da mercadoria (0 = nacional)")}</div></div>
    <div class="campo"><b>Numeração</b>
      <div class="duas">${campo("serie", "Série (diferente da usada na Tiny)", 'type="number" min="0" max="889"')}${campo("proximo_homolog", "Próximo nº em homologação", 'type="number" min="1"')}</div>
      <div class="duas">${campo("proximo_producao", "Próximo nº em produção", 'type="number" min="1"')}<div></div></div></div>
    <div class="campo"><b>Consulta pelo consumidor</b> <span class="mut">(endereços do RJ; conferir no 1º teste)</span>
      ${campo("url_qrcode", "Endereço do QR Code")}${campo("url_chave", "Endereço da consulta pela chave")}</div>
    <div class="campo">${campo("info_adicional", "Informação adicional impressa na nota (opcional)", 'maxlength="300"')}</div>
    <div class="campo" id="nfcibpt"></div>
    <div class="campo" id="nfcinut"></div>
    <div class="mut">Última alteração: ${c.atualizado_nome ? esc(c.atualizado_nome) + " em " : ""}${new Date(c.atualizado_em).toLocaleString("pt-BR", { timeZone: TZ })}</div>
    <div id="nfcerr"></div>
    <div class="acoes"><button type="button" class="bt" id="nfcstatus">Testar conexão com a SEFAZ</button><button type="button" class="bt" id="nfcvoltar">Voltar</button><button type="button" class="bt pri" id="nfcsalvar">Salvar</button></div>`;
  d.showModal();
  nfceIbptQuadro(c); nfceInutQuadro(c);
  if ($("nfc_emit")) $("nfc_emit").onchange = () => { d.close(); nfceConfig(depois, +$("nfc_emit").value); };
  $("nfcvoltar").onclick = () => d.close();
  $("nfcstatus").onclick = async () => {
    $("nfcerr").innerHTML = '<div class="msg">Consultando a SEFAZ…</div>';
    try { const r = await nfceFuncao({ acao: "status", emitente: c.id }); $("nfcerr").innerHTML = `<div class="msg ${r.ok ? "ok" : "err"}">${r.ambiente === 2 ? "Homologação" : "Produção"}: ${esc(r.mensagem)}</div>`; }
    catch (e) { $("nfcerr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; }
  };
  $("nfcsalvar").onclick = async () => {
    const p = {};
    for (const k of ["nome", "cnpj", "ie", "razao", "fantasia", "logradouro", "numero", "complemento", "bairro", "cep", "fone", "municipio", "cod_municipio",
      "crt", "cfop", "cfop_revenda", "csosn", "origem", "url_qrcode", "url_chave", "info_adicional"]) p[k] = $("nfc_" + k).value;
    for (const k of ["serie", "proximo_homolog", "proximo_producao"]) p[k] = Number($("nfc_" + k).value);
    p.ambiente = Number($("nfc_ambiente").value); p.id = c.id;
    if (p.ambiente === 1 && c.ambiente === 2 && !confirm("Passar para PRODUÇÃO? Daqui em diante as notas emitidas valem como nota fiscal de verdade.")) return;
    const { error: e } = await sb.rpc("lin_nfce_config_salvar", { p });
    if (e) { $("nfcerr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; return; }
    d.close();
    if (depois) depois();
  };
}

// ---------------------------------------------------------------- tributos aproximados (IBPT)
// Lê o CSV do IBPT ("De Olho no Imposto", padrão AFRAC): codigo;ex;tipo;descricao;nacionalfederal;importadosfederal;estadual;
// municipal;vigenciainicio;vigenciafim;chave;versao;fonte. Só as linhas de NCM (tipo 0). Estado pelo nome do arquivo (TabelaIBPTaxRJ…).
function nfceIbptLer(texto, nomeArquivo, ufPadrao) {
  const semAc = t => String(t || "").normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^a-z]/g, "");
  const linhas = String(texto).replace(/^\uFEFF/, "").split(/\r?\n/).filter(l => l.trim());
  if (linhas.length < 2) throw new Error("Arquivo vazio");
  const sep = (linhas[0].match(/;/g) || []).length >= (linhas[0].match(/,/g) || []).length ? ";" : ",";
  const partes = l => { const out = []; let cur = "", q = false; for (const ch of l) { if (ch === '"') q = !q; else if (ch === sep && !q) { out.push(cur); cur = ""; } else cur += ch; } out.push(cur); return out.map(x => x.trim()); };
  const cab = partes(linhas[0]).map(semAc);
  const col = n => cab.indexOf(n);
  const precisa = ["codigo", "tipo", "nacionalfederal", "importadosfederal", "estadual", "municipal", "vigenciainicio", "vigenciafim", "chave"];
  const falta = precisa.filter(n => col(n) < 0);
  if (falta.length) throw new Error("Não parece a tabela do IBPT (faltam as colunas: " + falta.join(", ") + ")");
  const num = x => { const t = String(x || "0").replace(/\s/g, ""); const n = Number(t.includes(",") && !t.includes(".") ? t.replace(",", ".") : t.replace(/,/g, "")); if (!isFinite(n) || n < 0 || n > 100) throw new Error("Alíquota estranha no arquivo: " + x); return n; };
  const data = x => { const m = String(x || "").match(/^(\d{2})\/(\d{2})\/(\d{4})/) || []; if (m.length) return `${m[3]}-${m[2]}-${m[1]}`; const i = String(x || "").match(/^\d{4}-\d{2}-\d{2}/); return i ? i[0] : ""; };
  const out = []; let um = null;
  for (const l of linhas.slice(1)) {
    const p = partes(l);
    if (String(p[col("tipo")]).trim() !== "0") continue;
    const cod = String(p[col("codigo")] || "").replace(/\D/g, "");
    if (cod.length !== 8) continue;
    out.push([cod, col("ex") >= 0 ? (p[col("ex")] || "") : "", col("descricao") >= 0 ? (p[col("descricao")] || "").slice(0, 120) : "",
      num(p[col("nacionalfederal")]), num(p[col("importadosfederal")]), num(p[col("estadual")]), num(p[col("municipal")])]);
    if (!um) um = p;
  }
  if (!um) throw new Error("O arquivo não tem linhas de NCM");
  const uf = ((String(nomeArquivo || "").match(/IBPTax([A-Za-z]{2})/) || [])[1] || ufPadrao || "").toUpperCase();
  return { uf, linhas: out, chave: um[col("chave")] || "", versao: col("versao") >= 0 ? um[col("versao")] || "" : "", fonte: col("fonte") >= 0 ? um[col("fonte")] || "" : "",
    vigencia_inicio: data(um[col("vigenciainicio")]), vigencia_fim: data(um[col("vigenciafim")]) };
}
async function nfceArquivoTexto(f) {
  const buf = await f.arrayBuffer();
  try { return new TextDecoder("utf-8", { fatal: true }).decode(buf); } catch (e) { return new TextDecoder("windows-1252").decode(buf); }
}
const nfceDataBR = d => d ? String(d).slice(0, 10).split("-").reverse().join("/") : "";
async function nfceIbptQuadro(c) {
  const el = $("nfcibpt"); if (!el) return;
  const { data: t, count } = await sb.from("lin_ibpt").select("versao, chave, vigencia_inicio, vigencia_fim, importado_em, importado_nome", { count: "exact" }).limit(1);
  const x = (t || [])[0];
  const hoje = new Date().toLocaleDateString("en-CA", { timeZone: TZ });
  const dias = x && x.vigencia_fim ? Math.round((Date.parse(x.vigencia_fim) - Date.parse(hoje)) / 86400000) : null;
  el.innerHTML = `<b>Tributos aproximados (tabela do IBPT)</b> <span class="mut">(Lei 12.741/2012: valor aproximado dos impostos impresso na nota)</span>
    <div>${x ? `Tabela ${esc(x.versao)} · vale de ${nfceDataBR(x.vigencia_inicio)} a ${nfceDataBR(x.vigencia_fim)} · ${count} NCMs · importada por ${esc(x.importado_nome || "—")} em ${new Date(x.importado_em).toLocaleString("pt-BR", { timeZone: TZ })}
      ${dias < 0 ? ' <span class="tag fora">vencida: baixe a nova no site do IBPT</span>' : dias <= 15 ? ` <span class="tag fora">vence em ${dias} dia${dias === 1 ? "" : "s"}</span>` : ""}`
      : `<span class="tag fora">nenhuma tabela importada</span> <span class="mut">Em produção a nota não sai sem ela; em homologação sai sem os tributos.</span>`}</div>
    <div class="mut">Baixe no site do IBPT (deolhonoimposto.ibpt.org.br) com o CNPJ da Linum e escolha aqui o arquivo do ${esc(c.uf)} (TabelaIBPTax${esc(c.uf)}…csv). A tabela troca a cada semestre.</div>
    <div class="duas"><div><input type="file" id="nfcibptarq" accept=".csv,text/csv"></div><div style="align-self:end"><button type="button" class="bt" id="nfcibptimp">Importar tabela do IBPT</button></div></div>
    <div id="nfcibptmsg"></div>`;
  const aviso = (cls, t) => { $("nfcibptmsg").innerHTML = `<div class="msg ${cls}">${esc(t)}</div>`; };
  $("nfcibptimp").onclick = async () => {
    const f = $("nfcibptarq").files[0];
    if (!f) return aviso("err", "Escolha o arquivo CSV do IBPT.");
    let t;
    try { t = nfceIbptLer(await nfceArquivoTexto(f), f.name, c.uf); } catch (e) { return aviso("err", e.message); }
    if (t.uf !== c.uf) return aviso("err", `Este arquivo é a tabela do ${t.uf || "?"}; escolha a do ${c.uf}.`);
    if (!confirm(`Importar a tabela ${t.versao} do ${t.uf} (${t.linhas.length} NCMs, vale de ${nfceDataBR(t.vigencia_inicio)} a ${nfceDataBR(t.vigencia_fim)})? A tabela atual é trocada.`)) return;
    const b = $("nfcibptimp"); b.disabled = true; b.textContent = "Importando…";
    const { data: r, error: e } = await sb.rpc("lin_ibpt_importar", { p: t });
    b.disabled = false; b.textContent = "Importar tabela do IBPT";
    if (e) return aviso("err", e.message);
    await nfceIbptQuadro(c);
    const sem = r.ncm_sem_aliquota || [];
    aviso(sem.length ? "err" : "ok", `Tabela importada: ${r.linhas} NCMs.` + (sem.length ? ` Atenção: a tabela não tem os NCMs ${sem.join(", ")}, usados nas peças; a nota dessas peças será recusada até corrigir a classificação.` : ""));
  };
}

// ---------------------------------------------------------------- inutilização de números
async function nfceInutQuadro(c) {
  const el = $("nfcinut"); if (!el) return;
  const [{ data: pend }, { data: hist }] = await Promise.all([
    sb.from("lin_nfce").select("id, venda_id, serie, numero, situacao, cstat, xmotivo").eq("emitente", c.id).eq("ambiente", c.ambiente).in("situacao", ["rejeitada", "erro"]).order("numero"),
    sb.from("lin_nfce_inut").select("*").eq("emitente", c.id).order("id", { ascending: false }).limit(8)]);
  const amb = c.ambiente === 2 ? "homologação" : "produção";
  el.innerHTML = `<b>Inutilizar números</b> <span class="mut">(número reservado que nunca virou nota autorizada; regra geral: até o dia 10 do mês seguinte)</span>
    ${(pend || []).length ? `<div class="mut">Notas recusadas ou sem resposta em ${amb} (a venda ainda pode tentar de novo com o mesmo número):</div>` +
      pend.map(x => `<div class="vlin"><span>nº ${x.numero} série ${x.serie} · venda ${x.venda_id} · ${NFCE_SIT[x.situacao]} <span class="mut">${esc([x.cstat, x.xmotivo].filter(Boolean).join(" "))}</span></span>
        <button type="button" class="lnk" data-inutn="${x.id}">Inutilizar</button></div>`).join("") : `<div class="mut">Nenhuma nota recusada esperando em ${amb}.</div>`}
    <div class="mut" style="margin-top:6px">Faixa de números sem nota no sistema (ex.: número pulado), em ${amb}:</div>
    <div class="duas"><div class="duas"><div><label for="inuini">Do nº</label><input id="inuini" inputmode="numeric"></div><div><label for="inufim">Até o nº</label><input id="inufim" inputmode="numeric"></div></div>
      <div><label for="inuser">Série</label><input id="inuser" inputmode="numeric" value="${c.serie}"></div></div>
    <div class="campo"><label for="inumot">Justificativa (15 a 255 letras)</label><input id="inumot" maxlength="255" placeholder="ex.: números pulados por engano na configuração"></div>
    <div class="acoes" style="justify-content:flex-start"><button type="button" class="bt" id="inufaixa">Inutilizar faixa na SEFAZ</button></div>
    <div id="inumsg"></div>
    ${(hist || []).length ? `<div class="mut">Últimos pedidos:</div>` + hist.map(h => `<div class="vlin"><span>${h.ambiente === 2 ? "Teste · " : ""}série ${h.serie} nº ${h.ini}${h.fim !== h.ini ? " a " + h.fim : ""} ·
      <b>${{ homologada: "inutilizado", rejeitada: "recusado", erro: "sem resposta", enviando: "enviando" }[h.situacao]}</b>
      ${h.protocolo ? `<span class="mut"> · protocolo ${esc(h.protocolo)}</span>` : ""}${h.situacao !== "homologada" && h.xmotivo ? `<br><span class="mut">${esc([h.cstat, h.xmotivo].filter(Boolean).join(" "))}</span>` : ""}
      <br><span class="mut">${esc(h.motivo)} · ${esc(h.criado_nome)} em ${new Date(h.criado_em).toLocaleString("pt-BR", { timeZone: TZ })}</span></span>
      ${h.situacao === "homologada" ? `<button type="button" class="lnk" data-inuxml="${h.id}">XML</button>` : ""}</div>`).join("") : ""}`;
  const aviso = (cls, t) => { $("inumsg").innerHTML = `<div class="msg ${cls}">${esc(t)}</div>`; };
  const pedir = async (body, b) => {
    const txt = b.textContent; b.disabled = true; b.textContent = "Enviando à SEFAZ…";
    try { const r = await nfceFuncao(Object.assign({ acao: "inutilizar" }, body)); await nfceInutQuadro(c); aviso(r.ok ? "ok" : "err", r.mensagem); }
    catch (e) { b.disabled = false; b.textContent = txt; aviso("err", e.message); }
  };
  el.querySelectorAll("[data-inutn]").forEach(b => b.onclick = () => {
    const x = pend.find(n => n.id === +b.dataset.inutn);
    const motivo = prompt(`Inutilizar o nº ${x.numero} (série ${x.serie}) da venda ${x.venda_id}? O sistema confere antes na SEFAZ se a nota não foi autorizada.\n\nJustificativa (pelo menos 15 letras):`, "Nota recusada pela SEFAZ, emitida com outro número");
    if (motivo === null) return;
    if (motivo.trim().length < 15) return aviso("err", "A justificativa precisa de pelo menos 15 caracteres.");
    pedir({ id: x.id, motivo }, b);
  });
  $("inufaixa").onclick = () => {
    const ini = Number($("inuini").value), fim = Number($("inufim").value || $("inuini").value), serie = Number($("inuser").value), motivo = $("inumot").value;
    if (!ini || !fim || fim < ini) return aviso("err", "Informe os números (do / até).");
    if (motivo.trim().length < 15) return aviso("err", "A justificativa precisa de pelo menos 15 caracteres.");
    if (!confirm(`Inutilizar na SEFAZ (${amb}) a série ${serie}, nº ${ini}${fim !== ini ? " a " + fim : ""}? Não dá para desfazer: esses números nunca mais poderão ser usados.`)) return;
    pedir({ serie, ini, fim, motivo, emitente: c.id }, $("inufaixa"));
  };
  el.querySelectorAll("[data-inuxml]").forEach(b => b.onclick = () => {
    const h = hist.find(x => x.id === +b.dataset.inuxml);
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([h.xml], { type: "application/xml" }));
    a.download = `inutilizacao-serie${h.serie}-${h.ini}-${h.fim}.xml`; a.click();
  });
}

// DANFE NFC-e (80 mm) montado do XML autorizado guardado; QR Code pela biblioteca qrcode-generator (só ao imprimir)
function nfceQrLib() {
  if (window.qrcode) return Promise.resolve();
  return new Promise((ok, falha) => {
    const s = document.createElement("script");
    s.src = "https://cdnjs.cloudflare.com/ajax/libs/qrcode-generator/1.4.4/qrcode.min.js";
    s.onload = ok; s.onerror = () => falha(new Error("Não carregou o gerador de QR Code (sem internet?)"));
    document.head.appendChild(s);
  });
}

// lê a nota guardada (XML autorizado) para o DANFE da página e o da térmica
// 3.33: aceita também a nota já lida pela lin_nfce_da_venda (a vendedora não lê a tabela)
async function nfceLer(id) {
  let r = id;
  if (typeof id !== "object") { const x = await sb.from("lin_nfce").select("*").eq("id", id).single(); if (x.error) throw new Error(x.error.message); r = x.data; }
  const doc = new DOMParser().parseFromString(r.xml || "", "application/xml");
  const t = (el, tag) => { const x = (el || doc).getElementsByTagName(tag)[0]; return x ? x.textContent.trim() : ""; };
  const todos = tag => [...doc.getElementsByTagName(tag)];
  if (!todos("infNFe").length) throw new Error("XML da nota não encontrado");
  await nfceQrLib();
  return { r, doc, t, todos };
}
// vTotTrib do total (ICMSTot): só na nota emitida com a tabela do IBPT
const nfceTotTrib = (t, todos) => { const tot = todos("ICMSTot")[0]; return tot ? Number(t(tot, "vTotTrib") || 0) : 0; };
const NFCE_TPAG = { "01": "Dinheiro", "02": "Cheque", "03": "Cartão de crédito", "04": "Cartão de débito", "17": "Pix", "20": "Pix", "21": "Crédito em loja", "99": "Outros" };
const nfceCnpj = x => String(x || "").replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, "$1.$2.$3/$4-$5");
const nfceCpf = x => String(x || "").replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, "$1.$2.$3-$4");

// DANFE NFC-e na impressora térmica (2.74): mesmas partes do DANFE da página, em texto + QR Code como imagem
function termNfce(n, w) {
  const { r, t, todos } = n, m = termMontar(w), { linha, sep, quebra, par } = m;
  const emit = todos("emit")[0], ender = todos("enderEmit")[0];
  const num = x => Number(x || 0).toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const dh = s => s ? new Date(s).toLocaleString("pt-BR", { timeZone: TZ }) : "";
  quebra(t(emit, "xFant") || t(emit, "xNome"), { c: 1, b: 1 });
  if (t(emit, "xFant")) quebra(t(emit, "xNome"), { c: 1 });
  quebra(`CNPJ ${nfceCnpj(t(emit, "CNPJ"))}  IE ${t(emit, "IE")}`, { c: 1 });
  quebra([t(ender, "xLgr"), t(ender, "nro"), t(ender, "xCpl"), t(ender, "xBairro"), t(ender, "xMun"), t(ender, "UF")].filter(Boolean).join(", "), { c: 1 });
  sep();
  quebra("DANFE NFC-e - Documento Auxiliar da Nota Fiscal de Consumidor Eletrônica", { c: 1, b: 1 });
  if (t(null, "tpAmb") === "2") quebra("EMITIDA EM AMBIENTE DE HOMOLOGAÇÃO - SEM VALOR FISCAL", { c: 1, b: 1 });
  if (r.situacao === "cancelada") quebra("*** NFC-e CANCELADA ***", { c: 1, b: 1 });
  sep();
  todos("det").forEach(d => {
    quebra(`${t(d, "cProd")} ${t(d, "xProd")}`);
    par(`  ${Number(t(d, "qCom")).toLocaleString("pt-BR")} ${t(d, "uCom")} x ${num(t(d, "vUnCom"))}`, num(t(d, "vProd")));
  });
  sep();
  par("Qtde. total de itens", String(todos("det").length));
  par("Valor total R$", num(t(todos("ICMSTot")[0], "vProd")));
  if (Number(t(todos("ICMSTot")[0], "vDesc"))) par("Desconto R$", num(t(todos("ICMSTot")[0], "vDesc")));
  par("Valor a pagar R$", num(t(todos("ICMSTot")[0], "vNF")), { b: 1 });
  par("FORMA DE PAGAMENTO", "VALOR PAGO R$", { b: 1 });
  todos("detPag").forEach(p => par(NFCE_TPAG[t(p, "tPag")] || t(p, "xPag") || t(p, "tPag"), num(t(p, "vPag"))));
  if (Number(t(null, "vTroco"))) par("Troco R$", num(t(null, "vTroco")));
  if (nfceTotTrib(t, todos)) par("Tributos totais incidentes (Lei Federal 12.741/2012) R$", num(nfceTotTrib(t, todos)));
  sep();
  quebra("Consulte pela chave de acesso em", { c: 1 });
  quebra(t(null, "urlChave"), { c: 1, b: 1 });
  const grupos = (t(null, "chNFe") || r.chave || "").match(/\d{1,4}/g) || [];   // 11 grupos: 6 numa linha e 5 na outra
  [grupos.slice(0, 6), grupos.slice(6)].forEach(g => g.length && linha(g.join(" "), { c: 1 }));
  sep();
  const cpf = t(todos("dest")[0], "CPF");
  quebra(cpf ? "CONSUMIDOR - CPF " + nfceCpf(cpf) : "CONSUMIDOR NÃO IDENTIFICADO", { c: 1 });
  sep();
  quebra(`NFC-e nº ${t(null, "nNF")}  Série ${t(null, "serie")}  ${dh(t(null, "dhEmi"))}`, { c: 1, b: 1 });
  quebra("Protocolo de autorização: " + t(null, "nProt"), { c: 1 });
  quebra("Data de autorização: " + dh(t(null, "dhRecbto")), { c: 1 });
  linha("");
  m.L.push({ qr: t(null, "qrCode"), t: "" });
  if (t(null, "infCpl")) { linha(""); quebra(t(null, "infCpl"), { c: 1 }); }
  return m.L;
}

// 3.33 (pedido do Marco em 28/12/2026): quem vendeu reimprime a nota já emitida (térmica ou DANFE); emitir continua da Dona
async function nfceNotasDaVenda(vendaId) {
  const { data, error } = await sb.rpc("lin_nfce_da_venda", { p_venda: vendaId });
  if (error) throw new Error(error.message);
  return (data || []).filter(x => x.situacao === "autorizada").sort((a, b) => a.ambiente - b.ambiente);
}
async function nfceSoImprimir(v, el) {
  if (!el) return;
  let notas = [];
  try { notas = await nfceNotasDaVenda(v.id); } catch (e) { el.innerHTML = ""; return; }   // sem a migração: o quadro só não aparece
  if (!notas.length) { el.innerHTML = ""; return; }
  el.innerHTML = `<div class="campo"><b>Nota fiscal</b>${notas.map(x => `<div class="acoes" style="justify-content:flex-start;margin-top:6px">
      <span>NFC-e nº ${x.numero}${x.ambiente === 2 ? ' <span class="tag">teste, sem valor fiscal</span>' : ""}</span>
      <button type="button" class="bt" data-nfst="${x.id}">Imprimir na térmica</button><button type="button" class="bt" data-nfsd="${x.id}">DANFE (página)</button></div>`).join("")}
    <div id="nfserr"></div></div>`;
  const nota = id => notas.find(x => x.id === +id);
  const erro = t => { const e = el.querySelector("#nfserr"); if (e) e.innerHTML = `<div class="msg err">${esc(t)}</div>`; };
  el.querySelectorAll("[data-nfst]").forEach(b => b.onclick = () => nfceTermica(nota(b.dataset.nfst)).catch(e => erro(e.message)));
  el.querySelectorAll("[data-nfsd]").forEach(b => b.onclick = () => nfceDanfe(nota(b.dataset.nfsd)).catch(e => erro(e.message)));
}

async function nfceTermica(id) {
  const n = await nfceLer(id);
  termJanela({ titulo: `DANFE NFC-e nº ${n.r.numero}`, nome: `NFC-e nº ${n.r.numero}`,
    desc: "Documento auxiliar da nota (com o QR Code) na impressora térmica de 80 mm, como o extrato da venda.",
    linhas: w => termNfce(n, w) });
}

async function nfceDanfe(id) {
  const { r, t, todos } = await nfceLer(id);
  const qr = qrcode(0, "M"); qr.addData(t(null, "qrCode")); qr.make();
  const emit = todos("emit")[0], ender = todos("enderEmit")[0];
  const homolog = t(null, "tpAmb") === "2";
  const num = x => Number(x || 0).toLocaleString("pt-BR", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  const dh = s => s ? new Date(s).toLocaleString("pt-BR", { timeZone: TZ }) : "";
  const chave = t(null, "chNFe") || r.chave;
  const itens = todos("det").map(d => `<tr><td colspan="4">${esc(t(d, "cProd"))} ${esc(t(d, "xProd"))}</td></tr>
    <tr><td></td><td class="n">${Number(t(d, "qCom")).toLocaleString("pt-BR")} ${esc(t(d, "uCom"))}</td><td class="n">x ${num(t(d, "vUnCom"))}</td><td class="n">${num(t(d, "vProd"))}</td></tr>`).join("");
  const pags = todos("detPag").map(p => `<tr><td>${NFCE_TPAG[t(p, "tPag")] || t(p, "tPag")}</td><td class="n">${num(t(p, "vPag"))}</td></tr>`).join("");
  const cpf = t(todos("dest")[0], "CPF");
  const html = `<!DOCTYPE html><html lang="pt-BR"><head><meta charset="utf-8"><title>NFC-e ${r.numero}</title><style>
    @page{size:80mm auto;margin:3mm} body{font:11px/1.35 Arial,sans-serif;width:74mm;margin:0 auto;color:#000}
    .c{text-align:center} .n{text-align:right;white-space:nowrap} table{width:100%;border-collapse:collapse} td{vertical-align:top;padding:1px 0}
    hr{border:0;border-top:1px dashed #000;margin:4px 0} .b{font-weight:700} .h{border:1px solid #000;padding:3px;margin:4px 0;font-weight:700;text-align:center}
    .ch{word-break:break-all;font-family:monospace;font-size:10px} img{width:42mm;height:42mm;image-rendering:pixelated}
    @media screen{body{margin:10px auto} .bt{display:block;margin:8px auto;padding:6px 14px}} @media print{.bt{display:none}}</style></head><body>
    <div class="c b">${esc(t(emit, "xFant") || t(emit, "xNome"))}</div>
    <div class="c">${esc(t(emit, "xNome"))}<br>CNPJ ${esc(t(emit, "CNPJ").replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, "$1.$2.$3/$4-$5"))} IE ${esc(t(emit, "IE"))}<br>
      ${esc([t(ender, "xLgr"), t(ender, "nro"), t(ender, "xCpl"), t(ender, "xBairro"), t(ender, "xMun"), t(ender, "UF")].filter(Boolean).join(", "))}</div>
    <hr><div class="c b">DANFE NFC-e - Documento Auxiliar da Nota Fiscal de Consumidor Eletrônica</div>
    ${homolog ? '<div class="h">EMITIDA EM AMBIENTE DE HOMOLOGAÇÃO - SEM VALOR FISCAL</div>' : ""}
    ${r.situacao === "cancelada" ? '<div class="h">NFC-e CANCELADA</div>' : ""}
    <hr><table><tr class="b"><td>Código / descrição</td><td class="n">Qtde</td><td class="n">Vl. unit.</td><td class="n">Vl. total</td></tr>${itens}</table><hr>
    <table><tr><td>Qtde. total de itens</td><td class="n">${todos("det").length}</td></tr>
      <tr><td>Valor total R$</td><td class="n">${num(t(todos("ICMSTot")[0], "vProd"))}</td></tr>
      ${Number(t(todos("ICMSTot")[0], "vDesc")) ? `<tr><td>Desconto R$</td><td class="n">${num(t(todos("ICMSTot")[0], "vDesc"))}</td></tr>` : ""}
      <tr class="b"><td>Valor a pagar R$</td><td class="n">${num(t(todos("ICMSTot")[0], "vNF"))}</td></tr>
      <tr class="b"><td>Forma de pagamento</td><td class="n">Valor pago R$</td></tr>${pags}
      ${Number(t(null, "vTroco")) ? `<tr><td>Troco R$</td><td class="n">${num(t(null, "vTroco"))}</td></tr>` : ""}
      ${nfceTotTrib(t, todos) ? `<tr><td>Tributos totais incidentes (Lei Federal 12.741/2012) R$</td><td class="n">${num(nfceTotTrib(t, todos))}</td></tr>` : ""}</table>
    <hr><div class="c">Consulte pela chave de acesso em<br><b>${esc(t(null, "urlChave"))}</b></div>
    <div class="c ch">${chave.replace(/(\d{4})/g, "$1 ").trim()}</div>
    <hr><div class="c">${cpf ? `CONSUMIDOR - CPF ${cpf.replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, "$1.$2.$3-$4")}` : "CONSUMIDOR NÃO IDENTIFICADO"}</div>
    <hr><div class="c b">NFC-e nº ${t(null, "nNF")} Série ${t(null, "serie")} ${dh(t(null, "dhEmi"))}</div>
    <div class="c">Protocolo de autorização: ${esc(t(null, "nProt"))}<br>Data de autorização: ${dh(t(null, "dhRecbto"))}</div>
    <div class="c"><img alt="QR Code da NFC-e" src="${qr.createDataURL(4, 0)}"></div>
    ${t(null, "infCpl") ? `<div class="c">${esc(t(null, "infCpl"))}</div>` : ""}
    <button class="bt" onclick="print()">Imprimir</button></body></html>`;
  const w = window.open("", "_blank");
  if (!w) throw new Error("O navegador bloqueou a janela da nota: libere as janelas deste site.");
  w.document.write(html); w.document.close();
}
