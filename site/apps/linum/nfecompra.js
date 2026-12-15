// Sistema Linum 3.9 — Importar NF-e de compra (Dona e Estoque).
// Escolhe uma NF-e recebida que o Buscador de NF já baixou (ou envia o XML); o SERVIDOR lê a nota e calcula quantidade
// e custo de cada item (lin_nfe_compra_previa / lin_nfe_compra_importar); a tela só diz o que fazer com cada item:
// peça nova, peça que já existe (cor/tamanho existente ou novo) ou "não entra no estoque". Custo só para a Dona.
const NFC = { notas: null, nf: null, xml: "", origem: "" };
const nfcTitulo = t => String(t || "").toLowerCase().replace(/\s+/g, " ").trim()
  .replace(/(^|\s)(\S)/g, (m, a, c) => a + c.toUpperCase()).replace(/ (De|Da|Do|Das|Dos|E|Com|Em) /g, m => m.toLowerCase());
const nfcForn = t => nfcTitulo(String(t || "").replace(/\s+\d{11,14}\s*$/, ""));
const nfcNcm = n => /^\d{8}$/.test(n || "") ? `${n.slice(0, 4)}.${n.slice(4, 6)}.${n.slice(6)}` : (n || "—");
const nfcInteiro = q => Number(q) > 0 && Number(q) === Math.trunc(Number(q)) ? String(Number(q)) : "";

async function importarNfeCompra() {
  const f = $("dlgf"); $("dlg").classList.add("largo");
  f.innerHTML = '<h3>Importar NF-e de compra</h3><div class="mut">Carregando as notas…</div>';
  if (!$("dlg").open) $("dlg").showModal();
  try { NFC.notas = checar(await sb.rpc("lin_nfe_compras_ler")); }
  catch (e) { f.innerHTML = `<h3>Importar NF-e de compra</h3><div class="msg err">${esc(e.message)}</div><div class="acoes"><button type="button" class="bt" id="nfcx">Fechar</button></div>`; $("nfcx").onclick = () => $("dlg").close(); return; }
  const imp = new Map(NFC.notas.importadas.map(i => [i.chave, i]));
  const notas = NFC.notas.buscador;
  f.innerHTML = `<h3>Importar NF-e de compra</h3>
    <div class="msg info">Notas de compra que a Linum recebeu (baixadas pelo Buscador de NF). Escolha a nota: para cada item você diz se é <b>peça nova</b>, <b>peça que já existe</b> ou se <b>não entra no estoque</b>; as peças entram na loja escolhida${dono() ? " com o custo da nota (frete, seguro, outras despesas, IPI e ST rateados, menos o desconto)" : ""}. Peça nova entra com preço de venda R$ 0 e só vende depois que a Dona definir o preço. Nota de tecido continua na Produção (Rolos → Importar XML).</div>
    <div class="tw"><table><thead><tr><th>Data</th><th>Nº</th><th>Fornecedor</th>${dono() ? '<th class="num">Valor</th>' : ""}<th></th></tr></thead><tbody>
    ${notas.length ? notas.map((n, k) => { const ja = imp.get(n.chave);
      const acao = ja ? `<span class="mut">importada em ${dataBR(ja.criado_em)}${ja.criado_nome ? " por " + esc(ja.criado_nome) : ""}</span>`
        : n.rolos ? '<span class="mut">tecido: já importada na Produção</span>'
        : /cancel/i.test(n.situacao || "") ? '<span class="mut">cancelada</span>'
        : !n.completo || !n.xml_path ? '<span class="mut">só o resumo (falta a ciência no Buscador)</span>'
        : `<button type="button" class="bt pri" data-nfck="${k}">Importar</button>`;
      return `<tr><td>${dataBR(n.data)}</td><td>${esc(n.numero)}</td><td>${esc(n.emitente)}</td>${dono() ? `<td class="num">${n.valor == null ? "" : brl(n.valor)}</td>` : ""}<td>${acao}</td></tr>`; }).join("")
      : `<tr><td colspan="5" class="mut">Nenhuma NF-e de compra no Buscador.</td></tr>`}
    </tbody></table></div>
    <p style="margin-top:10px"><label>Ou envie o XML da nota <input type="file" id="nfcarq" accept=".xml,text/xml,application/xml"></label></p>
    <div id="nfcerr"></div><div class="acoes"><button type="button" class="bt" id="nfcx">Fechar</button></div>`;
  $("nfcx").onclick = () => $("dlg").close();
  f.querySelectorAll("[data-nfck]").forEach(b => b.onclick = async () => {
    const n = notas[Number(b.dataset.nfck)]; b.disabled = true;
    try {
      const { data, error } = await sb.storage.from("nf-xml").download(n.xml_path);
      if (error) throw new Error("Não consegui baixar o XML da nota: " + error.message);
      await nfcAbrir(await data.text(), "buscador");
    } catch (e) { $("nfcerr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; b.disabled = false; }
  });
  $("nfcarq").onchange = async ev => {
    const a = ev.target.files[0]; ev.target.value = ""; if (!a) return;
    try { await nfcAbrir(await a.text(), "arquivo"); } catch (e) { $("nfcerr").innerHTML = `<div class="msg err">${esc(e.message)}</div>`; }
  };
}

async function nfcAbrir(xml, origem) {
  const nf = checar(await sb.rpc("lin_nfe_compra_previa", { p_xml: xml }));
  if (!nf.para_linum) throw new Error(`Esta nota não foi emitida para a Linum (destinatário ${nf.destino || "sem CNPJ"}).`);
  if (nf.ja_importada) throw new Error(`Esta nota já foi importada (importação ${nf.ja_importada}).`);
  if (nf.rolos) throw new Error("Esta nota já foi importada como rolos de tecido na Produção.");
  NFC.nf = nf; NFC.xml = xml; NFC.origem = origem;
  NFC.itens = nf.itens.map(it => {
    const p = it.produto_id ? PRODS.find(x => x.id === it.produto_id) : null, vs = p ? varsDe(p.id).filter(v => v.ativo !== false) : [];
    return { acao: p ? "existe" : "nova", produto: p ? p.id : "", variante: vs.length === 1 ? vs[0].id : (p ? "" : ""), busca: "",
      quantidade: nfcInteiro(it.qcom), referencia: it.cprod || "", descricao: nfcTitulo(it.xprod), categoria: "", cor: "Única", tamanho: "Único",
      classificacao: (it.classificacoes || []).length === 1 ? it.classificacoes[0] : "", custo: false };
  });
  nfcDesenhar();
}

function nfcClassifOpc(sel, ncm) {
  const l = (CLASSIF || []).filter(c => c.ativo || c.id === sel);
  const daNota = l.filter(c => c.ncm === ncm), outras = l.filter(c => c.ncm !== ncm);
  const op = c => `<option value="${c.id}" ${c.id === sel ? "selected" : ""}>${esc(c.grupo)} — ${esc(c.tipo_peca)} ${esc(c.material)} · NCM ${nfcNcm(c.ncm)}</option>`;
  return `<option value="">${daNota.length ? "Escolher (vazio = pelo NCM da nota)" : "Sem classificação (escolher depois)"}</option>`
    + (daNota.length ? `<optgroup label="Mesmo NCM da nota">${daNota.map(op).join("")}</optgroup>` : "")
    + `<optgroup label="Todas">${outras.map(op).join("")}</optgroup>`;
}

function nfcDesenhar() {
  const nf = NFC.nf, f = $("dlgf");
  const cats = [...new Set(PRODS.map(p => p.categoria).filter(Boolean))].sort((a, b) => a.localeCompare(b, "pt-BR"));
  const lojaPad = NFC.loja || (LOJAS.find(l => l.nome === "Ipanema") || LOJAS[0] || {}).id;
  f.innerHTML = `<h3>Importar NF-e nº ${esc(nf.numero)}</h3>
    <div class="mut">${esc(nf.emitente)}${nf.emit_doc ? " · " + esc(nf.emit_doc) : ""} · emitida em ${dataBR(nf.data)}${dono() && nf.valor != null ? " · total " + brl(nf.valor) : ""} · chave ${esc(nf.chave)}</div>
    <div class="grade2" style="margin:10px 0"><label>Loja onde as peças entram <select id="nfcloja">${LOJAS.map(l => `<option value="${l.id}" ${l.id === lojaPad ? "selected" : ""}>${esc(l.nome)}</option>`).join("")}</select></label>
      <label>Fornecedor (no cadastro da peça nova) <input id="nfcforn" value="${esc(NFC.forn ?? nfcForn(nf.emitente))}"></label></div>
    ${nf.itens.map((it, k) => nfcItemHtml(it, NFC.itens[k], k, cats)).join("")}
    <datalist id="nfccats">${cats.map(c => `<option value="${esc(c)}">`).join("")}</datalist>
    <div id="nfcerr2"></div>
    <div class="acoes"><button type="button" class="bt" id="nfcvolta">Voltar às notas</button><button type="button" class="bt pri" id="nfcok">Importar e dar entrada no estoque</button></div>`;
  $("nfcloja").onchange = e => NFC.loja = e.target.value;
  $("nfcforn").oninput = e => NFC.forn = e.target.value;
  $("nfcvolta").onclick = () => importarNfeCompra();
  nf.itens.forEach((it, k) => nfcLigar(it, NFC.itens[k], k));
  $("nfcok").onclick = nfcImportar;
}

function nfcItemHtml(it, s, k, cats) {
  const p = s.produto ? PRODS.find(x => x.id === s.produto) : null;
  const custo = dono() && it.valor != null && Number(s.quantidade) > 0 ? Number(it.valor) / Number(s.quantidade) : null;
  let corpo = "";
  if (s.acao === "nova") {
    corpo = `<div class="grade2">
      <label>Referência <input data-nfcf="referencia" value="${esc(s.referencia)}" placeholder="vazio = referência provisória"></label>
      <label>Nome da peça <input data-nfcf="descricao" value="${esc(s.descricao)}"></label>
      <label>Categoria <input data-nfcf="categoria" list="nfccats" value="${esc(s.categoria)}" placeholder="ex.: Colar"></label>
      <label>Classificação tributária <select data-nfcf="classificacao">${nfcClassifOpc(s.classificacao, it.ncm)}</select></label>
      <label>Cor <input data-nfcf="cor" value="${esc(s.cor)}"></label><label>Tamanho <input data-nfcf="tamanho" value="${esc(s.tamanho)}"></label></div>`;
  } else if (s.acao === "existe") {
    const t = semAc(s.busca.trim()), achados = t.length >= 2 ? PRODS.filter(x => x.ativo !== false && semAc(`${x.referencia} ${x.descricao}`).includes(t)).slice(0, 8) : [];
    const vs = p ? varsDe(p.id) : [];
    corpo = p ? `<div>Peça: <b>${esc(p.referencia)}</b> ${esc(p.descricao)} <button type="button" class="bt" data-nfctroca>trocar</button></div>
      <div class="grade2"><label>Cor e tamanho <select data-nfcf="variante"><option value="">+ Outra cor / tamanho</option>${vs.map(v => `<option value="${v.id}" ${v.id === s.variante ? "selected" : ""}>${esc(v.cor)} · ${esc(v.tamanho)}${v.edicao ? " ★ " + esc(v.edicao) : ""}${v.ativo === false ? " (desativado)" : ""}</option>`).join("")}</select></label>
      ${s.variante ? "" : `<label>Cor <input data-nfcf="cor" value="${esc(s.cor)}"></label><label>Tamanho <input data-nfcf="tamanho" value="${esc(s.tamanho)}"></label>`}</div>
      ${dono() && custo != null ? `<label class="chk"><input type="checkbox" data-nfcf="custo" ${s.custo ? "checked" : ""}> Atualizar o custo da peça para ${brl(custo)} (sem custo cadastrado, recebe o da nota de qualquer jeito)</label>` : ""}`
      : `<label>Procurar a peça (referência ou nome) <input data-nfcf="busca" value="${esc(s.busca)}" placeholder="digite 2 letras" autocomplete="off"></label>
      <div>${achados.map(x => `<button type="button" class="bt" data-nfcp="${x.id}" style="margin:2px">${esc(x.referencia)} · ${esc(x.descricao)}</button>`).join("")}${t.length >= 2 && !achados.length ? '<span class="mut">Nenhuma peça com esse texto.</span>' : ""}</div>`;
  }
  return `<div class="card nfcitem" data-nfci="${k}" style="margin:8px 0;padding:10px">
    <div><b>${it.item}. ${esc(it.xprod)}</b></div>
    <div class="mut">cód. ${esc(it.cprod || "—")} · NCM ${nfcNcm(it.ncm)} · ${esc(Number(it.qcom).toLocaleString("pt-BR"))} ${esc(it.ucom)}${custo != null ? ` · custo por peça ${brl(custo)}` : ""}</div>
    <div class="grade2" style="margin-top:6px"><label>O que fazer <select data-nfcf="acao">
      <option value="nova" ${s.acao === "nova" ? "selected" : ""}>Peça nova</option>
      <option value="existe" ${s.acao === "existe" ? "selected" : ""}>Peça que já existe</option>
      <option value="pular" ${s.acao === "pular" ? "selected" : ""}>Não entra no estoque</option></select></label>
      ${s.acao === "pular" ? "" : `<label>Peças que entram <input data-nfcf="quantidade" inputmode="numeric" value="${esc(s.quantidade)}" placeholder="quantas peças"></label>`}</div>
    ${corpo}</div>`;
}

function nfcLigar(it, s, k) {
  const box = $("dlgf").querySelector(`[data-nfci="${k}"]`), redesenha = () => { box.outerHTML = nfcItemHtml(it, s, k); nfcLigar(it, s, k); };
  box.querySelectorAll("[data-nfcf]").forEach(el => {
    const c = el.dataset.nfcf;
    el.addEventListener(el.tagName === "SELECT" || el.type === "checkbox" ? "change" : "input", () => {
      s[c] = el.type === "checkbox" ? el.checked : el.value; const e2 = $("nfcerr2"); if (e2) e2.innerHTML = "";
      if (c === "acao" || c === "variante") redesenha();
      else if (c === "busca") { redesenha(); const b = $("dlgf").querySelector(`[data-nfci="${k}"] [data-nfcf="busca"]`); b.focus(); b.setSelectionRange(b.value.length, b.value.length); }
      else if (c === "quantidade" && dono()) { const sp = box.querySelector(".mut"); if (sp) sp.outerHTML = nfcItemHtml(it, s, k).match(/<div class="mut">.*?<\/div>/)[0]; }
    });
  });
  box.querySelectorAll("[data-nfcp]").forEach(b => b.onclick = () => {
    s.produto = b.dataset.nfcp; const vs = varsDe(s.produto).filter(v => v.ativo !== false); s.variante = vs.length === 1 ? vs[0].id : ""; redesenha();
  });
  const tr = box.querySelector("[data-nfctroca]"); if (tr) tr.onclick = () => { s.produto = ""; s.variante = ""; redesenha(); };
}

async function nfcImportar() {
  const nf = NFC.nf, err = t => { $("nfcerr2").innerHTML = `<div class="msg err">${esc(t)}</div>`; };
  const itens = [];
  for (let k = 0; k < nf.itens.length; k++) {
    const it = nf.itens[k], s = NFC.itens[k], rot = `Item ${it.item} (${it.xprod})`;
    if (s.acao === "pular") { itens.push({ item: it.item, acao: "pular" }); continue; }
    const q = String(s.quantidade || "").trim();
    if (!/^\d+$/.test(q) || Number(q) <= 0) return err(`${rot}: informe quantas peças entram (número inteiro).`);
    if (s.acao === "nova") {
      if (!s.descricao.trim()) return err(`${rot}: informe o nome da peça.`);
      itens.push({ item: it.item, acao: "nova", quantidade: q, referencia: s.referencia.trim(), descricao: s.descricao.trim(), categoria: s.categoria.trim(),
        classificacao_id: s.classificacao, cor: s.cor.trim(), tamanho: s.tamanho.trim() });
    } else {
      if (!s.produto) return err(`${rot}: escolha a peça que já existe (ou marque "Peça nova").`);
      itens.push(s.variante ? { item: it.item, acao: "variante", quantidade: q, variante_id: s.variante, atualizar_custo: !!s.custo }
        : { item: it.item, acao: "produto", quantidade: q, produto_id: s.produto, cor: s.cor.trim(), tamanho: s.tamanho.trim(), atualizar_custo: !!s.custo });
    }
  }
  if (!itens.some(i => i.acao !== "pular")) return err("Nenhum item entra no estoque.");
  $("nfcok").disabled = true;
  try {
    const r = checar(await sb.rpc("lin_nfe_compra_importar", { p: { xml: NFC.xml, origem: NFC.origem, loja_id: $("nfcloja").value, fornecedor: $("nfcforn").value, itens } }));
    $("dlg").close(); NFC.loja = NFC.forn = undefined;
    const novas = (r.itens || []).filter(i => i.nova).length;
    await telaProdutos();
    msg("ok", `NF-e ${r.numero} importada: ${n(r.pecas)} peça(s) no estoque${novas ? `; ${novas} peça(s) nova(s) com preço R$ 0 (a Dona define o preço em Produtos)` : ""}.`);
  } catch (e) { err(e.message); $("nfcok").disabled = false; }
}
