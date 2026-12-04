// Sistema Linum 2.81 — PEÇAS EM COR/TAMANHO DESATIVADO (pedido do Marco em 04/12/2026, depois da importação do
// levantamento da Gávea): a variação desativada não aparece no Estoque e as peças dela não contam, mas o aviso diz que
// elas existem. Dono e Estoque abrem a lista e, com o motivo, dão SAÍDA das peças (a variação continua desativada; é o
// mesmo que "ativar, dar saída e desativar de novo", num passo só) ou REATIVAM a cor/tamanho, se as peças são reais.
// Regras no banco: lin_desativadas_estoque (só lê), lin_movimentar (saída, auditada) e lin_variante_ativar.
// Usa as globais do index.html (sb, $, esc, checar, n, LOJAS, loja, controla, carregar, render, msg...).

let DESAT = [];   // [{variante_id, produto_id, referencia, descricao, cor, tamanho, edicao, loja_id, quantidade, variante_ativa, produto_ativo}]

async function carregarDesativadas() {
  if (!controla()) { DESAT = []; return; }
  const r = await sb.rpc("lin_desativadas_estoque");
  DESAT = r.error ? [] : r.data || [];   // antes da migração a tela segue sem o aviso
}

const dsPecas = () => DESAT.reduce((s, x) => s + Number(x.quantidade || 0), 0);
const dsNome = x => `${esc(x.descricao)}${x.referencia ? ` <span class="mut">(${esc(x.referencia)})</span>` : ""}`;
const dsVar = x => esc([x.cor || "—", x.tamanho, x.edicao].filter(Boolean).join(" "));

function avisoDesativadas() {
  if (!controla() || !DESAT.length) return "";
  return `<div class="msg aviso" id="dsaviso" style="display:flex;gap:10px;align-items:center;flex-wrap:wrap"><span>⚠ <b>${n(dsPecas())} peça(s) em ${n(DESAT.length)} cor(es)/tamanho(s) desativado(s)</b> ainda estão no estoque. Elas não aparecem nem entram nas contas: confira, dê saída com o motivo ou reative.</span>
    <button type="button" class="bt" id="dsver">Ver peças desativadas</button></div>`;
}
function ligarAvisoDesativadas() { if ($("dsver")) $("dsver").onclick = () => verDesativadas(); }

function verDesativadas(aviso) {
  const f = $("dlgf"), marc = new Set();
  const desenhar = (erro, ok) => {
    const lista = DESAT;
    f.innerHTML = `<h3>Peças em cor/tamanho desativado</h3>
      <p class="mut" style="margin-top:0">Estas peças estão no estoque, mas a cor/tamanho (ou a peça inteira) foi desativada: não aparecem no Estoque e não contam no total.
        Se as peças <b>não existem</b> na loja, marque e dê <b>saída</b> com o motivo (a cor/tamanho continua desativada). Se <b>existem</b>, use <b>Reativar</b> para voltarem a aparecer.</p>
      ${ok ? `<div class="msg ok">${esc(ok)}</div>` : ""}
      ${lista.length ? `<div class="tw" style="max-height:48vh;overflow:auto"><table><thead><tr><th><input type="checkbox" id="dstodas" title="Marcar todas" style="width:auto"></th><th>Peça</th><th>Cor / tamanho</th><th>Loja</th><th class="num">Peças</th><th></th></tr></thead><tbody>
        ${lista.map((x, i) => `<tr><td><input type="checkbox" data-dsm="${i}" style="width:auto" ${marc.has(i) ? "checked" : ""}></td><td>${dsNome(x)}${x.produto_ativo ? "" : ' <span class="tag fora">peça desativada</span>'}</td>
          <td>${dsVar(x)}</td><td>${esc(loja(x.loja_id).nome)}</td><td class="num"><b>${n(x.quantidade)}</b></td>
          <td>${x.produto_ativo && !x.variante_ativa ? `<button type="button" class="lnk" data-dsre="${i}">Reativar</button>` : '<span class="mut" title="Reative a peça em Produtos">—</span>'}</td></tr>`).join("")}
        </tbody></table></div>
        <div class="campo"><label for="dsmot">Motivo da saída (vai para o histórico de cada peça)</label><input id="dsmot" maxlength="200" placeholder="Ex.: peça não existe na loja — erro da importação de 02/11"></div>
        <div class="campo"><label for="dsdata">Data</label><input id="dsdata" type="date" value="${hoje()}" max="${hoje()}"></div>`
      : '<div class="vazio">Nenhuma peça em cor/tamanho desativado. Tudo certo.</div>'}
      ${erro ? `<div class="msg err">${esc(erro)}</div>` : ""}
      <div class="acoes"><button type="button" class="bt" id="dsx">Fechar</button>${lista.length ? `<button type="button" class="bt pri" id="dssai">Dar saída nas marcadas</button>` : ""}</div>`;
    $("dsx").onclick = () => { $("dlg").close(); render(); };
    if (!lista.length) return;
    f.querySelectorAll("[data-dsm]").forEach(c => c.onchange = () => { c.checked ? marc.add(+c.dataset.dsm) : marc.delete(+c.dataset.dsm); });
    $("dstodas").onchange = e => { lista.forEach((_, i) => e.target.checked ? marc.add(i) : marc.delete(i)); f.querySelectorAll("[data-dsm]").forEach(c => c.checked = e.target.checked); };
    f.querySelectorAll("[data-dsre]").forEach(b => b.onclick = async () => {
      const x = lista[+b.dataset.dsre];
      if (!confirm(`Reativar ${x.descricao} — ${[x.cor, x.tamanho, x.edicao].filter(Boolean).join(" ")}? Ela volta a aparecer no Estoque com as peças.`)) return;
      try {
        checar(await sb.rpc("lin_variante_ativar", { p_variante: x.variante_id, p_ativo: true }));
        await carregar(); marc.clear(); desenhar("", "Cor/tamanho reativado: voltou a aparecer no Estoque.");
      } catch (e) { desenhar(e.message); }
    });
    $("dssai").onclick = async () => {
      const mot = $("dsmot").value.trim(), data = $("dsdata").value || hoje();
      const sel = [...marc].sort((a, b) => a - b).map(i => lista[i]);
      if (!sel.length) return desenhar("Marque as peças que vão sair.");
      if (mot.length < 5) return desenhar("Escreva o motivo da saída (pelo menos 5 letras).");
      if (sel.some(x => x.quantidade < 0)) return desenhar("Há quantidade negativa marcada: fale com a Nervia.");
      const tot = sel.reduce((s, x) => s + x.quantidade, 0);
      if (!confirm(`Dar saída de ${tot} peça(s) em ${sel.length} cor(es)/tamanho(s)?\n\nMotivo: ${mot}`)) return;
      $("dssai").disabled = true;
      const falhas = [];
      for (const x of sel) {
        const r = await sb.rpc("lin_movimentar", { p_variante: x.variante_id, p_loja: x.loja_id, p_tipo: "saida", p_quantidade: x.quantidade,
          p_data: data, p_observacao: "Peça em cor/tamanho desativado: " + mot });
        if (r.error) falhas.push(`${x.descricao} ${[x.cor, x.tamanho].filter(Boolean).join(" ")}: ${r.error.message}`);
      }
      await carregar(); marc.clear();
      if (falhas.length) desenhar(`Não saíram ${falhas.length}: ` + falhas.join(" · "), falhas.length < sel.length ? "As outras saíram." : "");
      else desenhar("", `Saída registrada: ${tot} peça(s). A cor/tamanho continua desativada.`);
    };
  };
  desenhar("", aviso);
  $("dlg").showModal();
}
