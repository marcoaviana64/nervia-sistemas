// Sistema Linum — Etiquetas (versão 2.27, pedido do Marco em 31/10/2026): o "Gerador de Etiquetas" da Linum
// (marcoaviana64/linum, gerador_etiquetas.html) dentro do app, para toda a equipe (vendedoras inclusive).
// Mesmo papel ("Etiqueta Tripla" do Singlabel, folha Carta, 4 × 3 = 12 por folha) e mesmo cabeçalho; nas duas partes de baixo
// entram o TAMANHO e o CÓDIGO DE BARRAS (Code 128, deitado), sem sair da área que o texto já ocupava (pedido do Marco:
// "não sair do molde"). Os dados vêm do cadastro (lin_estoque_ler: referência, descrição, tecido, preço, código) ou são
// digitados. O código da etiqueta é o da peça especial ou, nas outras, o do produto (o mesmo que a venda já procura).
// Usa os ajudantes do index.html ($, esc, msg, brl, n, hoje, PRODUTOS, LOJAS, MINHA_LOJA, qtd, ordemVar, nomeVar…).

// ---------------------------------------------------------------- molde (coordenadas do PDF de referência "Etiqueta_Tripla64_Carta.pdf", em pt)
const ETQ_M = { COLS: 4, ROWS: 3, COL_PITCH: 136.0, ROW_PITCH: 216.3, CENTER_X: 99.5, LEFT_X: 38.0, RIGHT_X: 163.0, LARG: 86.0 };
ETQ_M.POR_FOLHA = ETQ_M.COLS * ETQ_M.ROWS;
// as duas partes de baixo: r = linha da referência (no começo, a mesma do gerador antigo); base = onde ficava a linha do preço,
// que continua sendo o limite de baixo de tudo (o código de barras termina nela)
// 3.23 (16/12/2026, Marco na loja): do telefone ao código de barras da 1ª parte, tudo 1 linha (7,5 pt ≈ 2,6 mm) acima,
// para o telefone e as barras não caírem no picote; a 2ª parte (a de baixo) continua igual
const ETQ_PARTES = [{ r: 158.8, base: 187.4 }, { r: 218.9, base: 246.7 }];
const ETQ_ALT_BARRAS = 8.4;   // altura das barras (≈ 3 mm); módulo até 0,9 pt (≈ 0,32 mm) com 10 módulos de margem de cada lado

// ---------------------------------------------------------------- código de barras Code 128 (B para texto, C para pares de dígitos)
const ETQ_C128 = ["212222","222122","222221","121223","121322","131222","122213","122312","132212","221213","221312","231212","112232","122132","122231","113222","123122","123221","223211","221132","221231","213212","223112","312131","311222","321122","321221","312212","322112","322211","212123","212321","232121","111323","131123","131321","112313","132113","132311","211313","231113","231311","112133","112331","132131","113123","113321","133121","313121","211331","231131","213113","213311","213131","311123","311321","331121","312113","312311","332111","314111","221411","431111","111224","111422","121124","121421","141122","141221","112214","112412","122114","122411","142112","142211","241211","221114","413111","241112","134111","111242","121142","121241","114212","124112","124211","411212","421112","421211","212141","214121","412121","111143","111341","131141","114113","114311","411113","411311","113141","114131","311141","411131","211412","211214","211232","2331112"];
// devolve a sequência de larguras (barra, espaço, barra…) em módulos; null se o texto tiver caractere fora do Code 128 B
function etqCode128(txt) {
  txt = String(txt || "").trim();
  if (!txt || /[^\x20-\x7e]/.test(txt)) return null;
  const cods = [];
  if (/^\d+$/.test(txt) && txt.length >= 2) {   // dígitos: conjunto C (2 por símbolo); número ímpar = o último vai no B
    cods.push(105);
    const par = txt.length - txt.length % 2;
    for (let i = 0; i < par; i += 2) cods.push(+txt.slice(i, i + 2));
    if (par < txt.length) cods.push(100, txt.charCodeAt(par) - 32);
  } else {
    cods.push(104);
    for (const c of txt) cods.push(c.charCodeAt(0) - 32);
  }
  cods.push(cods.reduce((s, c, i) => s + c * (i || 1), 0) % 103, 106);
  return cods.map(c => ETQ_C128[c]).join("");
}

// ---------------------------------------------------------------- PDF
const etqValor = v => "R$ " + Math.round(Number(v || 0)).toLocaleString("pt-BR");
function etqCaber(doc, txt, tam, larg, estilo, min) {
  doc.setFont("helvetica", estilo || "normal");
  for (; tam > (min || 5); tam -= 0.5) { doc.setFontSize(tam); if (doc.getTextWidth(txt) <= larg) break; }
  doc.setFontSize(tam);
  return tam;
}
// mesmo na letra mínima não cabe: corta com reticências (nada passa da borda da etiqueta)
function etqCortar(doc, txt, larg) {
  if (doc.getTextWidth(txt) <= larg) return txt;
  while (txt.length > 1 && doc.getTextWidth(txt + "…") > larg) txt = txt.slice(0, -1);
  return txt.trimEnd() + "…";
}
function etqCabecalho(doc, logo, ox, oy) {   // igual ao gerador antigo
  const M = ETQ_M;
  doc.addImage(logo, "PNG", 43.3 + ox, 64.1 + oy, 27.5, 27.6);
  doc.setFont("helvetica", "bold"); doc.setFontSize(14.97);
  doc.text("LINUM", 74.8 + ox, 81.3 + oy);
  etqCaber(doc, "Roupas de Linho", 8.98, M.RIGHT_X + ox - (74.8 + ox));
  doc.text("Roupas de Linho", 74.8 + ox, 89.7 + oy);
  doc.setFontSize(5.03); doc.text("Instagram: @linumipanema", 68.4 + ox, 97.4 + oy);
  doc.setFontSize(8.29);
  doc.text("Prazo de troca: 30 dias", 58.2 + ox, 108.6 + oy);
  doc.text("Rio de Janeiro, _____/_____/____", 41.0 + ox, 121.6 + oy);
  doc.setFontSize(6.0);
  doc.text("Rua Visconde de Pirajá, 444, loja 111", 51.8 + ox, 129.7 + oy);
  doc.text("Telefones: (21) 3734-1350 - (21) 97437-4263", 42.1 + ox, 137.3 + oy);
}
// uma parte de baixo: referência | descrição | tecido e preço | código de barras
// Sem tamanho (decisão do Marco em 02/11/2026): a mesma etiqueta serve para qualquer tamanho da peça, então a
// referência usa a largura toda (a 2.27 imprimia "Tam. M" e a 2.28 tinha um quadro para escrever à caneta).
function etqParte(doc, it, parte, ox, oy) {
  const M = ETQ_M, L = M.LEFT_X + ox, R = M.RIGHT_X + ox, r = parte.r + oy;
  etqCaber(doc, it.ref, 6.74, R - L);
  doc.text(etqCortar(doc, it.ref, R - L), L, r);
  etqCaber(doc, it.desc, 9, M.LARG + 30, "normal", 5.5);
  doc.text(etqCortar(doc, it.desc, M.LARG + 30), M.CENTER_X + ox, r + 9.2, { align: "center" });
  const preco = it.valorFmt;
  doc.setFont("helvetica", "normal"); doc.setFontSize(8.5);
  const lp = doc.getTextWidth(preco);
  doc.text(preco, R, r + 17.8, { align: "right" });
  if (it.tecido) { etqCaber(doc, it.tecido, 7.5, R - L - lp - 4, "normal", 4.5); doc.text(etqCortar(doc, it.tecido, R - L - lp - 4), L, r + 17.8); }
  const pad = etqCode128(it.codigo);
  if (!pad) return;
  const mods = [...pad].reduce((s, w) => s + +w, 0);
  const x0 = Math.min(0.9, (R - L) / (mods + 20));   // largura do módulo
  let x = M.CENTER_X + ox - mods * x0 / 2;
  const y = parte.base + oy - ETQ_ALT_BARRAS;
  doc.setFillColor(0, 0, 0);
  [...pad].forEach((w, i) => { if (i % 2 === 0) doc.rect(x, y, w * x0, ETQ_ALT_BARRAS, "F"); x += w * x0; });
}
// itens = [{ref, desc, tecido, tamanho, valorFmt, codigo, qtd}]; as etiquetas seguem em fluxo pelas folhas (como no gerador antigo)
// ajuste = { fileiras, tudo } em mm (positivo = desce): cada impressora puxa o papel de um jeito, e o ajuste fica
// guardado no computador (pedido do Marco em 16/12/2026: na loja a 2ª e a 3ª fileira saíam abaixo do picote)
const ETQ_AJ_CHAVE = "linum-etiquetas-ajuste", ETQ_PT_MM = 72 / 25.4;
function etqAjusteLer() {
  try { const a = JSON.parse(localStorage.getItem(ETQ_AJ_CHAVE) || "{}"); return { fileiras: +a.fileiras || 0, tudo: +a.tudo || 0 }; }
  catch (e) { return { fileiras: 0, tudo: 0 }; }
}
function etqDesenhar(jsPDF, logo, itens, ajuste) {
  const aj = ajuste || { fileiras: 0, tudo: 0 }, passo = ETQ_M.ROW_PITCH + aj.fileiras * ETQ_PT_MM, base = aj.tudo * ETQ_PT_MM;
  const M = ETQ_M, doc = new jsPDF({ unit: "pt", format: "letter" });
  let pos = 0, comecou = false;
  itens.forEach(it => {
    for (let i = 0; i < it.qtd; i++) {
      if (pos === 0) { if (comecou) doc.addPage(); comecou = true; }
      const ox = (pos % M.COLS) * M.COL_PITCH, oy = base + Math.floor(pos / M.COLS) * passo;
      etqCabecalho(doc, logo, ox, oy);
      ETQ_PARTES.forEach(p => etqParte(doc, it, p, ox, oy));
      pos = (pos + 1) % M.POR_FOLHA;
    }
  });
  return doc;
}
// quantas folhas e quantos espaços sobram na última
function etqFolhas(itens) {
  const total = itens.reduce((s, i) => s + i.qtd, 0), P = ETQ_M.POR_FOLHA;
  return { total, folhas: Math.ceil(total / P), vazios: total % P ? P - total % P : 0 };
}

// ---------------------------------------------------------------- tela
let ETQ_LISTA = [];
const FET = { q: "", prod: null, loja: "" };
const ETQ_CHAVE = "linum-etiquetas-lista";
function etqGuardar() { try { localStorage.setItem(ETQ_CHAVE, JSON.stringify(ETQ_LISTA)); } catch (e) {} }
function etqLer() { try { const l = JSON.parse(localStorage.getItem(ETQ_CHAVE) || "[]"); if (Array.isArray(l)) ETQ_LISTA = l.filter(i => i && i.qtd > 0); } catch (e) {} }
let ETQ_LIDO = false;
const etqSemAcento = s => String(s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

function telaEtiquetas() {
  if (!ETQ_LIDO) { etqLer(); ETQ_LIDO = true; }
  if (!FET.loja) FET.loja = MINHA_LOJA || (LOJAS[0] || {}).id || "";
  $("tela").innerHTML = `
    <div class="cabtela"><h2>Etiquetas</h2><span class="mut">Etiqueta Tripla · folha Carta · 12 por folha</span></div>
    <div class="card">
      <h2>Do cadastro</h2>
      <p class="mut" style="margin:0 0 8px">Busque a peça pela referência, pelo nome ou lendo o código de barras. Referência, descrição, tecido, tamanho, preço e código vêm do cadastro.</p>
      <div class="filtros"><input id="etq" type="search" placeholder="Referência, nome ou código de barras" value="${esc(FET.q)}" autocomplete="off"></div>
      <div id="etqres"></div>
      <div id="etqprod"></div>
    </div>
    <div class="card">
      <h2>Digitar à mão</h2>
      <p class="mut" style="margin:0 0 8px">Para a peça que ainda não está no cadastro. Sem código de barras, a etiqueta sai sem as barras.</p>
      <div class="grade3">
        <div><label for="em_ref">Referência</label><input id="em_ref" maxlength="30"></div>
        <div><label for="em_desc">Descrição</label><input id="em_desc" maxlength="60"></div>
        <div><label for="em_tec">Tecido</label><input id="em_tec" value="100% Linho" maxlength="40"></div>
        <div><label for="em_tam">Tamanho</label><input id="em_tam" maxlength="10" placeholder="Ex.: M"></div>
        <div><label for="em_val">Valor (R$)</label><input id="em_val" inputmode="decimal" placeholder="Ex.: 989"></div>
        <div><label for="em_cod">Código de barras (opcional)</label><input id="em_cod" maxlength="30"></div>
        <div><label for="em_qtd">Quantidade</label><input id="em_qtd" type="number" min="1" max="500" value="1"></div>
        <div style="align-self:end"><button class="bt" id="em_add" type="button">Adicionar à lista</button></div>
      </div>
    </div>
    <div class="card" id="etqlista"></div>`;
  const busca = $("etq");
  busca.oninput = () => { FET.q = busca.value; FET.prod = null; etqResultados(); };
  busca.onkeydown = e => {   // leitor de código de barras termina com Enter: abre a peça se o código for exato
    if (e.key !== "Enter") return;
    e.preventDefault();
    const t = busca.value.trim();
    const p = PRODUTOS.find(p => p.codigo_barras === t || p.referencia.toLowerCase() === t.toLowerCase() || p.variantes.some(v => v.codigo_barras === t));
    if (p) { FET.prod = p.id; etqResultados(); }
  };
  $("em_add").onclick = etqManual;
  etqResultados();
  etqListaDesenhar();
}

function etqResultados() {
  const t = etqSemAcento(FET.q.trim());
  const res = $("etqres");
  if (FET.prod) { res.innerHTML = ""; return etqProduto(PRODUTOS.find(p => p.id === FET.prod)); }
  $("etqprod").innerHTML = "";
  if (t.length < 2) { res.innerHTML = ""; return; }
  const achados = PRODUTOS.filter(p => etqSemAcento(p.referencia + " " + p.descricao).includes(t) || p.codigo_barras === FET.q.trim()
    || p.variantes.some(v => v.codigo_barras === FET.q.trim())).slice(0, 30);
  res.innerHTML = achados.length ? `<div style="display:flex;flex-wrap:wrap;gap:6px">${achados.map(p =>
    `<button type="button" class="pilula" data-ep="${p.id}">${esc(p.referencia)} · ${esc(p.descricao)}</button>`).join("")}</div>`
    : '<p class="mut">Nenhuma peça encontrada. Confira a referência ou use "Digitar à mão".</p>';
  res.querySelectorAll("[data-ep]").forEach(b => b.onclick = () => { FET.prod = b.dataset.ep; etqResultados(); });
}

// a peça escolhida: uma linha por variação, com a quantidade de etiquetas de cada uma
function etqProduto(p) {
  const box = $("etqprod");
  if (!p) { box.innerHTML = ""; return; }
  const vs = [...p.variantes].sort(ordemVar);
  const precoV = v => v.preco_venda != null ? v.preco_venda : p.preco_venda;
  const codV = v => v.codigo_barras || p.codigo_barras || "";
  box.innerHTML = `
    <div style="border-top:1px dashed var(--border);margin-top:10px;padding-top:10px">
      <div class="cabtela"><b>${esc(p.referencia)} · ${esc(p.descricao)}</b><button type="button" class="bt" id="ep_fechar">Escolher outra peça</button></div>
      ${vs.length ? `
      <div class="grade3">
        <div><label for="ep_tec">Tecido na etiqueta</label><input id="ep_tec" value="${esc(p.tecido || "100% Linho")}" maxlength="40"></div>
        <div><label for="ep_loja">Estoque da loja</label><select id="ep_loja">${LOJAS.map(l => `<option value="${l.id}" ${l.id === FET.loja ? "selected" : ""}>${esc(l.nome)}</option>`).join("")}</select></div>
        <div style="align-self:end;display:flex;gap:6px;flex-wrap:wrap"><button type="button" class="bt" id="ep_est">Uma por peça em estoque</button><button type="button" class="bt" id="ep_zero">Zerar</button></div>
      </div>
      <div style="overflow-x:auto;margin-top:8px"><table>
        <tr><th>Variação</th><th>Código</th><th class="num">Preço</th><th class="num">Estoque</th><th class="num">Etiquetas</th></tr>
        ${vs.map(v => `<tr${v.edicao ? ' class="esp"' : ""}><td>${esc(nomeVar(v))}${v.edicao ? '<span class="tag">peça especial</span>' : ""}</td>
          <td class="mut">${esc(codV(v)) || "sem código"}</td><td class="num">${etqValor(precoV(v))}</td>
          <td class="num" data-est="${v.id}"></td>
          <td class="num"><input type="number" min="0" max="500" value="0" data-eq="${v.id}" style="width:80px;text-align:right" aria-label="Etiquetas de ${esc(nomeVar(v))}"></td></tr>`).join("")}
      </table></div>
      <div class="btn-row" style="display:flex;gap:8px;margin-top:10px;flex-wrap:wrap"><button type="button" class="bt pri" id="ep_add">Adicionar à lista</button><span class="mut" id="ep_tot"></span></div>`
      : '<p class="mut">Esta peça ainda não tem cores e tamanhos cadastrados. Cadastre em Produtos ou use "Digitar à mão".</p>'}
    </div>`;
  $("ep_fechar").onclick = () => { FET.prod = null; etqResultados(); $("etq").focus(); };
  if (!vs.length) return;
  const estoque = () => vs.forEach(v => box.querySelector(`[data-est="${v.id}"]`).textContent = n(qtd(v.id, FET.loja)));
  const total = () => { const t = [...box.querySelectorAll("[data-eq]")].reduce((s, i) => s + Math.max(0, parseInt(i.value, 10) || 0), 0); $("ep_tot").textContent = t ? `${t} etiqueta${t === 1 ? "" : "s"}` : ""; };
  estoque();
  $("ep_loja").onchange = () => { FET.loja = $("ep_loja").value; estoque(); };
  $("ep_est").onclick = () => { vs.forEach(v => box.querySelector(`[data-eq="${v.id}"]`).value = Math.max(0, qtd(v.id, FET.loja))); total(); };
  $("ep_zero").onclick = () => { box.querySelectorAll("[data-eq]").forEach(i => i.value = 0); total(); };
  box.querySelectorAll("[data-eq]").forEach(i => i.oninput = total);
  $("ep_add").onclick = () => {
    const tecido = $("ep_tec").value.trim();
    let novos = 0;
    vs.forEach(v => {
      const q = Math.min(500, Math.max(0, parseInt(box.querySelector(`[data-eq="${v.id}"]`).value, 10) || 0));
      if (!q) return;
      etqJuntar({ ref: p.referencia, desc: [p.descricao, v.edicao].filter(Boolean).join(" "), tecido, tamanho: v.tamanho || "",
        valor: Number(precoV(v) || 0), codigo: codV(v), qtd: q });
      novos += q;
    });
    if (!novos) return msg("err", "Informe quantas etiquetas de cada tamanho (ou use “Uma por peça em estoque”).");
    msg("ok", `${novos} etiqueta${novos === 1 ? "" : "s"} de ${p.referencia} na lista.`);
    FET.prod = null; FET.q = ""; $("etq").value = ""; etqResultados(); etqListaDesenhar(); $("etq").focus();
  };
}

// a mesma etiqueta (peça, tamanho, tecido, preço, código) soma a quantidade em vez de repetir a linha
function etqJuntar(it) {
  if (!(it.valor > 0)) return;
  it.valorFmt = etqValor(it.valor);
  const igual = ETQ_LISTA.find(x => ["ref", "desc", "tecido", "tamanho", "valorFmt", "codigo"].every(k => (x[k] || "") === (it[k] || "")));
  if (igual) igual.qtd = Math.min(999, igual.qtd + it.qtd); else ETQ_LISTA.push(it);
  etqGuardar();
}

function etqManual() {
  const g = id => $(id).value.trim();
  const valor = Number(g("em_val").replace(/\./g, "").replace(",", ".")), q = parseInt(g("em_qtd"), 10);
  if (!g("em_ref")) return msg("err", "Informe a referência.");
  if (!g("em_desc")) return msg("err", "Informe a descrição.");
  if (!(valor > 0)) return msg("err", "O valor não pode ser zero.");
  if (!(q > 0 && q <= 500)) return msg("err", "Informe a quantidade de etiquetas (1 a 500).");
  if (g("em_cod") && !etqCode128(g("em_cod"))) return msg("err", "O código de barras só pode ter letras sem acento, números e símbolos simples.");
  etqJuntar({ ref: g("em_ref"), desc: g("em_desc"), tecido: g("em_tec"), tamanho: g("em_tam").toUpperCase(), valor, codigo: g("em_cod"), qtd: q });
  ["em_ref", "em_desc", "em_tam", "em_val", "em_cod"].forEach(id => $(id).value = ""); $("em_qtd").value = 1;
  msg("ok", "Etiqueta na lista."); etqListaDesenhar(); $("em_ref").focus();
}

function etqListaDesenhar() {
  const box = $("etqlista");
  if (!box) return;
  const f = etqFolhas(ETQ_LISTA);
  box.innerHTML = `<h2>Lista para imprimir</h2>` + (!ETQ_LISTA.length ? '<p class="mut">Nenhuma etiqueta na lista.</p>' : `
    <div style="overflow-x:auto"><table>
      <tr><th>Referência</th><th>Descrição</th><th>Tam.</th><th>Tecido</th><th class="num">Valor</th><th>Código</th><th class="num">Qtd.</th><th></th></tr>
      ${ETQ_LISTA.map((i, k) => `<tr><td>${esc(i.ref)}</td><td>${esc(i.desc)}</td><td>${esc(i.tamanho || "—")}</td><td>${esc(i.tecido || "—")}</td>
        <td class="num">${esc(i.valorFmt)}</td><td class="mut">${esc(i.codigo || "sem código")}</td>
        <td class="num"><input type="number" min="1" max="999" value="${i.qtd}" data-lq="${k}" style="width:72px;text-align:right" aria-label="Quantidade"></td>
        <td><button type="button" class="lnk" data-lx="${k}">tirar</button></td></tr>`).join("")}
    </table></div>
    <div class="kpis" style="margin-top:10px">
      <div class="kpi"><small>Etiquetas</small><b>${n(f.total)}</b></div>
      <div class="kpi"><small>Folhas</small><b>${n(f.folhas)}</b></div>
      <div class="kpi"><small>Espaços vazios</small><b>${n(f.vazios)}</b><span>${f.vazios ? `na última folha: com mais ${f.vazios} etiqueta${f.vazios === 1 ? "" : "s"} ela fecha` : "nenhum desperdício"}</span></div>
    </div>
    <div style="display:flex;gap:8px;flex-wrap:wrap"><button type="button" class="bt pri" id="etq_pdf">Gerar PDF para imprimir</button><button type="button" class="bt" id="etq_limpar">Limpar lista</button></div>
    <p class="mut" style="margin:10px 0 0">Imprima em tamanho real (100%, sem "ajustar à página"), no papel Etiqueta Tripla Carta. Na primeira vez, imprima numa folha comum e confira contra a luz, por cima do papel de etiquetas.</p>
    <details id="etqaj" style="margin-top:8px"${etqAjusteLer().fileiras || etqAjusteLer().tudo ? " open" : ""}><summary>Ajuste da impressão neste computador</summary>
      <p class="mut" style="margin:6px 0">Se a 2ª e a 3ª fileira saem fora do picote, mude a distância entre as fileiras (número negativo = sobe; −1,5 mm ≈ meia linha). Se a folha toda sai deslocada, use "Subir ou descer tudo". Fica guardado só neste computador.</p>
      <div style="display:flex;gap:14px;flex-wrap:wrap;align-items:flex-end">
        <div><label for="etqaj_f">Entre as fileiras (mm)</label><input id="etqaj_f" type="number" step="0.5" min="-10" max="10" style="width:90px"></div>
        <div><label for="etqaj_t">Subir ou descer tudo (mm)</label><input id="etqaj_t" type="number" step="0.5" min="-10" max="10" style="width:90px"></div>
        <button type="button" class="bt" id="etqaj_zero">Voltar ao padrão</button>
      </div>
    </details>
    <div id="etqniim" style="border-top:1px dashed var(--border);margin-top:14px;padding-top:12px">
      <h2>Impressora pequena Niimbot D110</h2>
      <p class="mut" style="margin:0 0 8px">A mesma lista em etiquetas pequenas de 30 × 15 mm (rolo T15*30): referência, valor e o nome da peça em letra grande (sem código de barras). Pelo Bluetooth, no Chrome do celular Android ou do computador.</p>
      <div style="display:flex;gap:14px;flex-wrap:wrap;align-items:flex-end">
        <div><small class="mut">Como sai a 1ª etiqueta</small><br><canvas id="etqniim_cv" width="${ETQ_NIIM.W}" height="${ETQ_NIIM.H}" style="width:${ETQ_NIIM.W * 1.5}px;height:${ETQ_NIIM.H * 1.5}px;image-rendering:pixelated;border:1px solid var(--border);border-radius:6px;background:#fff"></canvas></div>
        <div><label for="etqniim_dens">Escuro da impressão</label><select id="etqniim_dens"><option value="1">Claro</option><option value="2">Normal</option><option value="3">Escuro</option></select></div>
        <button type="button" class="bt pri" id="etqniim_imp">Imprimir na Niimbot (${n(f.total)})</button>
      </div>
      <p class="mut" id="etqniim_st" style="margin:8px 0 0"></p>
    </div>`);
  box.querySelectorAll("[data-lq]").forEach(i => i.onchange = () => { ETQ_LISTA[+i.dataset.lq].qtd = Math.min(999, Math.max(1, parseInt(i.value, 10) || 1)); etqGuardar(); etqListaDesenhar(); });
  box.querySelectorAll("[data-lx]").forEach(b => b.onclick = () => { ETQ_LISTA.splice(+b.dataset.lx, 1); etqGuardar(); etqListaDesenhar(); });
  if (!ETQ_LISTA.length) return;
  $("etq_limpar").onclick = () => { ETQ_LISTA = []; etqGuardar(); etqListaDesenhar(); };
  $("etq_pdf").onclick = etqGerar;
  const aj = etqAjusteLer();
  $("etqaj_f").value = aj.fileiras; $("etqaj_t").value = aj.tudo;
  const ajSalvar = () => {
    const lim = v => Math.max(-10, Math.min(10, Math.round((parseFloat(String(v).replace(",", ".")) || 0) * 10) / 10));
    try { localStorage.setItem(ETQ_AJ_CHAVE, JSON.stringify({ fileiras: lim($("etqaj_f").value), tudo: lim($("etqaj_t").value) })); } catch (e) {}
  };
  $("etqaj_f").onchange = ajSalvar; $("etqaj_t").onchange = ajSalvar;
  $("etqaj_zero").onclick = () => { $("etqaj_f").value = 0; $("etqaj_t").value = 0; ajSalvar(); };
  etqMini($("etqniim_cv"), ETQ_LISTA[0]);
  try { $("etqniim_dens").value = localStorage.getItem("linum-niimbot-escuro") || "2"; } catch (e) { $("etqniim_dens").value = "2"; }
  $("etqniim_dens").onchange = () => { try { localStorage.setItem("linum-niimbot-escuro", $("etqniim_dens").value); } catch (e) {} };
  $("etqniim_imp").onclick = etqNiimImprimir;
  if (ETQ_NIIM.temBt()) etqNiimCarregar().catch(() => {});   // carrega antes do clique: o Bluetooth só abre logo depois de um toque
  else $("etqniim_st").textContent = "Este navegador não fala com impressora Bluetooth (o Safari do iPhone não tem essa função). Use o Chrome num celular Android ou no computador.";
}

// jsPDF e o logo só são buscados na hora de gerar
let ETQ_LOGO = null;
function etqScript(src) { return new Promise((ok, erro) => { const s = document.createElement("script"); s.src = src; s.onload = ok; s.onerror = () => erro(new Error("não foi possível carregar o gerador de PDF")); document.head.appendChild(s); }); }
async function etqGerar() {
  const b = $("etq_pdf"); b.disabled = true; b.textContent = "Gerando…";
  try {
    if (!window.jspdf) await etqScript("https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js");
    if (!ETQ_LOGO) {
      const r = await fetch("etiqueta-logo.png");
      if (!r.ok) throw new Error("não foi possível carregar o logo da etiqueta");
      const blob = await r.blob();
      ETQ_LOGO = await new Promise(ok => { const f = new FileReader(); f.onload = () => ok(f.result); f.readAsDataURL(blob); });
    }
    const doc = etqDesenhar(window.jspdf.jsPDF, ETQ_LOGO, ETQ_LISTA, etqAjusteLer());
    doc.save(`Etiquetas Linum ${hoje().split("-").reverse().join("-")}.pdf`);
    msg("ok", "PDF gerado. Imprima em tamanho real (100%).");
  } catch (e) { msg("err", "Não foi possível gerar o PDF: " + e.message + ". Confira a internet e tente de novo."); }
  finally { b.disabled = false; b.textContent = "Gerar PDF para imprimir"; }
}

// ---------------------------------------------------------------- Niimbot D110 (etiqueta pequena 30 × 15 mm, Bluetooth)
// Biblioteca aberta NiimBlueLib (MIT, https://github.com/MultiMote/niimbluelib), carregada só nesta aba.
// A D110 imprime 12 mm de largura (cabeça de 96 pontos, 203 dpi): o desenho é 240 × 96 pontos, deitado ao longo da etiqueta.
const ETQ_NIIM = { W: 240, H: 96, URL: "https://cdn.jsdelivr.net/npm/@mmote/niimbluelib@0.50.0/dist/umd/niimbluelib.min.js",
  temBt: () => !!(navigator.bluetooth && navigator.bluetooth.requestDevice) };
let ETQ_NIIM_CLI = null, ETQ_NIIM_LIB = null;
function etqNiimCarregar() {
  if (window.niimbluelib) return Promise.resolve();
  if (!ETQ_NIIM_LIB) ETQ_NIIM_LIB = etqScript(ETQ_NIIM.URL).catch(e => { ETQ_NIIM_LIB = null; throw new Error("não foi possível carregar a comunicação com a impressora"); });
  return ETQ_NIIM_LIB;
}
// texto que cabe na largura: diminui a letra até o mínimo e, se ainda não couber, corta com reticências
function etqMiniTexto(ctx, txt, peso, tam, min, larg) {
  txt = String(txt || "");
  for (; tam > min; tam--) { ctx.font = `${peso} ${tam}px Arial, Helvetica, sans-serif`; if (ctx.measureText(txt).width <= larg) return txt; }
  ctx.font = `${peso} ${min}px Arial, Helvetica, sans-serif`;
  if (ctx.measureText(txt).width <= larg) return txt;
  while (txt.length > 1 && ctx.measureText(txt + "…").width > larg) txt = txt.slice(0, -1);
  return txt.trimEnd() + "…";
}
// desenha uma etiqueta no canvas (240 × 96) e deixa só preto e branco (cinza viraria preto na impressora)
function etqMini(cv, it) {
  const ctx = cv.getContext("2d"), W = ETQ_NIIM.W, H = ETQ_NIIM.H, M = 12, larg = W - 2 * M;   // 3.38: margem maior (a impressora cortava a borda)
  ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, W, H);
  if (!it) return cv;
  ctx.fillStyle = "#000"; ctx.textBaseline = "top";
  const valor = it.valorFmt || etqValor(it.valor);
  // preço em destaque (pedido do Marco: "o preço tem que estar visível"), referência menor ao lado
  ctx.font = "bold 22px Arial, Helvetica, sans-serif";
  const lv = ctx.measureText(valor).width;
  ctx.textAlign = "right"; ctx.fillText(valor, W - M, 4);
  ctx.textAlign = "left"; ctx.fillText(etqMiniTexto(ctx, it.ref, "bold", 14, 10, larg - lv - 8), M, 8);
  // sem código de barras (pedido do Marco em 15/12/2026): o nome da peça grande, em até duas linhas
  // (a maior letra em que o nome inteiro cabe em duas linhas; só corta com reticências se nem em 14 pt couber)
  const pal = String(it.desc || "").split(/\s+/).filter(Boolean);
  const quebra = () => { const ls = []; let l = "";
    for (const w of pal) { const t = (l + " " + w).trim(); if (!l || ctx.measureText(t).width <= larg) l = t; else { ls.push(l); l = w; } }
    if (l) ls.push(l); return ls; };
  // 3.38 (pedido do Marco em 31/12/2026: o texto cortava): letra menor (até 20 pt) e até 3 linhas
  let tam = 20, linhas = [];
  for (; tam >= 11; tam--) {
    ctx.font = `bold ${tam}px Arial, Helvetica, sans-serif`;
    linhas = quebra();
    if (linhas.length <= 3 && linhas.every(l => ctx.measureText(l).width <= larg)) break;
  }
  tam = Math.max(tam, 11);
  if (linhas.length > 3) linhas = [linhas[0], linhas[1], linhas.slice(2).join(" ")];
  const topo = 30, passo = tam + 1;
  const y0 = topo + Math.max(0, Math.round((H - topo - (linhas.length * passo - 1)) / 2)); // centralizado na parte de baixo
  linhas.forEach((l, k) => ctx.fillText(etqMiniTexto(ctx, l, "bold", tam, 10, larg), M, y0 + k * passo));
  const img = ctx.getImageData(0, 0, W, H), d = img.data;
  for (let i = 0; i < d.length; i += 4) { const p = 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2] < 150 ? 0 : 255; d[i] = d[i + 1] = d[i + 2] = p; d[i + 3] = 255; }
  ctx.putImageData(img, 0, 0);
  return cv;
}
async function etqNiimImprimir() {
  const b = $("etqniim_imp"), st = $("etqniim_st");
  if (!ETQ_LISTA.length) return;
  if (!ETQ_NIIM.temBt()) return msg("err", "Este navegador não fala com impressora Bluetooth. Use o Chrome num celular Android ou no computador.");
  const rotulo = b.textContent; b.disabled = true;
  const total = ETQ_LISTA.reduce((s, i) => s + i.qtd, 0);
  let tarefa = null;
  try {
    await etqNiimCarregar();
    const L = window.niimbluelib;
    if (!ETQ_NIIM_CLI || !ETQ_NIIM_CLI.isConnected()) {
      st.textContent = "Escolha a impressora D110 na lista do Bluetooth (ligue a impressora antes, segurando o botão).";
      ETQ_NIIM_CLI = new L.NiimbotBluetoothClient();
      ETQ_NIIM_CLI.on("disconnect", () => { ETQ_NIIM_CLI = null; });
      await ETQ_NIIM_CLI.connect();
    }
    const cli = ETQ_NIIM_CLI, tipo = cli.getPrintTaskType() || "D110";
    tarefa = cli.protocol.newPrintTask(tipo, { totalPages: total, density: Number($("etqniim_dens").value) || 2,
      labelType: L.LabelType.WithGaps, statusPollIntervalMs: 100, statusTimeoutMs: 8000 });
    await tarefa.printInit();
    let feitas = 0;
    for (const it of ETQ_LISTA) {
      st.textContent = `Imprimindo ${it.ref}… (${feitas} de ${total} prontas)`;
      const cv = document.createElement("canvas"); cv.width = ETQ_NIIM.W; cv.height = ETQ_NIIM.H; etqMini(cv, it);
      await tarefa.printPage(L.ImageEncoder.encodeCanvas(cv, L.PageColorType.SingleColor, "left"), it.qtd);
      await tarefa.waitForPageFinished();
      feitas += it.qtd;
    }
    st.textContent = `${total} etiqueta${total === 1 ? "" : "s"} impressa${total === 1 ? "" : "s"} na Niimbot.`;
    msg("ok", st.textContent);
  } catch (e) {
    const t = String(e && e.message || e);
    const txt = /cancel|chosen|NotFoundError/i.test(t) ? "Nenhuma impressora escolhida." : "Não foi possível imprimir na Niimbot: " + t + ". Confira se ela está ligada, perto, com o rolo de etiquetas, e tente de novo.";
    st.textContent = txt; msg("err", txt);
  } finally {
    if (tarefa) try { await tarefa.printEnd(); } catch (e) {}
    b.disabled = false; b.textContent = rotulo;
  }
}
