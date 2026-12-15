// Sistema Linum 3.8 — CONFERÊNCIA DE PRODUTOS E PREÇOS (pedido do Marco em 15/12/2026: "um relatório de produtos e
// valor de fácil visualização para que a Gorette possa validar os preços, nome dos produtos, referência"; modelo aprovado
// por ele com a quantidade por cor e por tamanho). Folha A4 para imprimir: por categoria, cada peça com referência, nome,
// tecido, cores (peças de todos os tamanhos), tamanhos (peças de todas as cores), preço de venda e uma coluna em branco
// para a correção; peças especiais embaixo, com ★, preço e quantidade. NÃO é conferência de estoque (essa virá depois,
// por loja e por cor × tamanho). Sem custo. Só tela: usa PRODS/VARS (lin_catalogo ou as tabelas do Dono) e QTD
// (lin_estoque_ler), globais do index.html, como os outros arquivos.

const CF = { cat: "", loja: "", problemas: false, comEstoque: false };

function cfPecas(v) {   // peças da variação nas lojas escolhidas
  return LOJAS.filter(l => !CF.loja || l.id === CF.loja).reduce((s, l) => s + qtd(v.id, l.id), 0);
}

function cfMontar() {
  const grupos = new Map();
  let nEsp = 0, nSem = 0, nProv = 0, nProd = 0;
  const prods = PRODS.filter(p => p.ativo !== false && (!CF.cat || (p.categoria || "") === CF.cat))
    .sort((a, b) => (a.referencia || "").localeCompare(b.referencia || "", "pt-BR", { numeric: true }) || (a.descricao || "").localeCompare(b.descricao || "", "pt-BR"));
  for (const p of prods) {
    const vs = VARS.filter(v => v.produto_id === p.id && v.ativo !== false);
    const cor = new Map(), tam = new Map(), esp = new Map();
    let tot = 0;
    for (const v of vs) {
      const q = cfPecas(v); tot += q;
      if (v.edicao) {
        const k = v.edicao.trim(), e = esp.get(k) || { ed: k, q: 0, preco: 0 };
        e.q += q; e.preco = Math.max(e.preco, Number(v.preco_venda != null ? v.preco_venda : p.preco_venda) || 0); esp.set(k, e);
      } else {
        const c = v.cor || "—"; cor.set(c, (cor.get(c) || 0) + q);
        const t = v.tamanho || "—"; tam.set(t, (tam.get(t) || 0) + q);
      }
    }
    const semPrecoP = !(Number(p.preco_venda) > 0), prov = refProvisoria(p);
    const espL = [...esp.values()].sort((a, b) => a.ed.localeCompare(b.ed, "pt-BR"));
    if (CF.problemas && !semPrecoP && !prov && !espL.some(e => !e.preco)) continue;
    if (CF.comEstoque && !tot) continue;
    nProd++; nEsp += espL.length; if (semPrecoP && !espL.length) nSem++; if (prov) nProv++;
    const g = (p.categoria || "").trim() || "Sem categoria";
    if (!grupos.has(g)) grupos.set(g, []);
    grupos.get(g).push({ p, tot, prov, semPreco: semPrecoP,
      cores: [...cor].sort((a, b) => a[0].localeCompare(b[0], "pt-BR")),
      tams: [...tam].sort((a, b) => ordemTam(a[0], b[0])), esp: espL });
  }
  const cats = [...grupos.keys()].sort((a, b) => (a === "Sem categoria") - (b === "Sem categoria") || a.localeCompare(b, "pt-BR"));
  return { grupos, cats, nEsp, nSem, nProv, nProd };
}

function cfHtml(m) {
  const qn = x => `<span class="q${x ? "" : " z"}">(${String(x).padStart(2, "0")})</span>`;
  const preco = v => Number(v) > 0 ? brl(v) : null;
  const semP = '<i class="tg red">sem preço</i>';
  const linhas = [];
  for (const g of m.cats) {
    const l = m.grupos.get(g);
    linhas.push(`<tr class="grp"><td colspan="7">${esc(g)} <span>· ${l.length} peça${l.length > 1 ? "s" : ""}</span></td></tr>`);
    for (const x of l) {
      const p = x.p, pr = preco(p.preco_venda);
      linhas.push(`<tr class="pc"><td class="ck">☐</td><td class="ref">${esc(p.referencia || "")}${x.prov ? '<i class="tg">ref. provisória</i>' : ""}</td>
        <td class="nm"><b>${esc(p.descricao || "")}</b>${p.tecido ? `<div class="sub">${esc(p.tecido)}</div>` : ""}<div class="tot">${x.tot} peça${x.tot === 1 ? "" : "s"} no total</div></td>
        <td class="cor">${x.cores.length ? x.cores.map(([c, q]) => `${esc(c)}&nbsp;${qn(q)}`).join(", ") : "—"}</td>
        <td class="tm">${x.tams.map(([t, q]) => `<span class="nw">${esc(t)}&nbsp;${qn(q)}</span>`).join(" ")}</td>
        <td class="pr">${pr ? `<b>${pr}</b>` : semP}</td><td class="obs"></td></tr>`);
      for (const e of x.esp) linhas.push(`<tr class="esp"><td class="ck">☐</td><td></td><td colspan="3"><span class="st">★</span> Peça especial: ${esc(e.ed)} ${qn(e.q)}</td>
        <td class="pr">${preco(e.preco) || semP}</td><td class="obs"></td></tr>`);
    }
  }
  const quando = new Date().toLocaleString("pt-BR", { timeZone: TZ, day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit" }).replace(",", " às");
  const filtros = [CF.cat && "categoria " + CF.cat, CF.problemas && "só peças com problema", CF.comEstoque && "só peças com estoque"].filter(Boolean).join(" · ");
  const lojaTxt = CF.loja ? "na loja " + loja(CF.loja).nome : (LOJAS.length > 1 ? "as lojas somadas" : "na loja");
  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Linum — conferência de produtos e preços</title>
<style>
@page{size:A4;margin:12mm 10mm 14mm}
body{font:9pt Arial,Helvetica,sans-serif;color:#222;margin:0}
header{display:flex;justify-content:space-between;align-items:flex-end;border-bottom:2px solid #6b5b45;padding-bottom:6px;margin-bottom:8px}
h1{font:bold 15pt Georgia,serif;margin:0;letter-spacing:.5px} h1 small{display:block;font:9pt Arial;color:#666;letter-spacing:0}
.res{text-align:right;font-size:8.5pt;color:#444;line-height:1.5}
.leg{font-size:8pt;color:#555;margin:0 0 6px}
table{width:100%;border-collapse:collapse} thead{display:table-header-group}
thead th{font-size:7.5pt;text-transform:uppercase;color:#666;text-align:left;border-bottom:1px solid #999;padding:3px 4px}
td{padding:4px;vertical-align:top;border-bottom:1px solid #e3ded6} tr{page-break-inside:avoid}
tr.grp td{background:#efe9df;font:bold 10pt Georgia,serif;padding:5px 6px;border-bottom:1px solid #c9bda9} tr.grp span{font:8pt Arial;color:#666}
.ck{width:14px;font-size:11pt;color:#888} .ref{width:68px;font-weight:bold;white-space:nowrap} .ref .tg{display:block;width:max-content}
.nm .sub{font-size:7.5pt;color:#777} .tot{font-size:7.5pt;color:#6b5b45;margin-top:1px}
.cor{width:165px;font-size:8pt;color:#444} .tm{width:105px;font-size:8pt;color:#444} .nw{white-space:nowrap}
.q{color:#6b5b45;font-weight:bold} .q.z{color:#bbb;font-weight:normal}
.pr{width:70px;text-align:right;white-space:nowrap;font-size:10pt} .obs{width:95px;border-bottom:1px solid #bbb}
tr.esp td{border-bottom:1px dotted #e3ded6;font-size:8.5pt;color:#444;padding-top:2px} tr.esp .pr{font-size:9pt}
.st{color:#c9a227}
.tg{font:normal 7pt Arial;color:#8a6d00;background:#fff3c4;border-radius:3px;padding:0 3px;white-space:nowrap;-webkit-print-color-adjust:exact;print-color-adjust:exact} .tg.red{color:#a00;background:#fde2e2}
tr.grp td{-webkit-print-color-adjust:exact;print-color-adjust:exact}
footer{margin-top:14px;display:flex;gap:30px;font-size:8.5pt} footer div{flex:1;border-top:1px solid #444;padding-top:3px}
.vazio{padding:30px;text-align:center;color:#777}
</style></head><body>
<header><h1>LINUM <small>Conferência de produtos e preços</small></h1>
<div class="res">Gerado em ${quando}${filtros ? "<br>" + esc(filtros) : ""}<br>${m.nProd} produto${m.nProd === 1 ? "" : "s"} · ${m.nEsp} peça${m.nEsp === 1 ? "" : "s"} especia${m.nEsp === 1 ? "l" : "is"} com preço próprio<br>${m.nSem} sem preço · ${m.nProv} com referência provisória</div></header>
<p class="leg">Marque ☐ o que estiver certo. Se algo estiver errado (nome, referência ou preço), escreva a correção na coluna "Correção". Preço = preço de venda do cadastro. O número entre parênteses é a quantidade em estoque (${esc(lojaTxt)}): na cor, de todos os tamanhos; no tamanho, de todas as cores. Não é conferência de estoque.</p>
${m.nProd ? `<table><thead><tr><th></th><th>Ref.</th><th>Produto / tecido</th><th>Cores</th><th>Tamanhos</th><th style="text-align:right">Preço</th><th>Correção</th></tr></thead><tbody>
${linhas.join("\n")}</tbody></table>` : '<div class="vazio">Nenhum produto com essas escolhas.</div>'}
<footer><div>Conferido por</div><div>Data</div></footer>
</body></html>`;
}

function imprimirConferencia() {
  const f = $("dlgf");
  const cats = [...new Set(PRODS.filter(p => p.ativo !== false).map(p => (p.categoria || "").trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b, "pt-BR"));
  f.innerHTML = `<h3>Conferência de produtos e preços</h3>
    <p class="mut" style="margin-top:0">Folha para conferir referência, nome e preço de cada peça ativa, com a quantidade por cor e por tamanho. Custo não aparece.</p>
    <div class="campo"><label for="cfcat">Categoria</label><select id="cfcat"><option value="">Todas</option>${cats.map(c => `<option ${c === CF.cat ? "selected" : ""}>${esc(c)}</option>`).join("")}</select></div>
    <div class="campo"><label for="cfloja">Quantidades</label><select id="cfloja"><option value="">${LOJAS.length > 1 ? "Lojas somadas" : "Da loja"}</option>${LOJAS.length > 1 ? LOJAS.map(l => `<option value="${l.id}" ${l.id === CF.loja ? "selected" : ""}>Só ${esc(l.nome)}</option>`).join("") : ""}</select></div>
    <label style="display:flex;gap:6px;align-items:center;margin:6px 0"><input type="checkbox" id="cfprob" style="width:auto" ${CF.problemas ? "checked" : ""}> Só as peças sem preço ou com referência provisória</label>
    <label style="display:flex;gap:6px;align-items:center;margin:6px 0"><input type="checkbox" id="cfest" style="width:auto" ${CF.comEstoque ? "checked" : ""}> Só as peças com estoque</label>
    <div id="cfmsg"></div>
    <div class="acoes"><button type="button" class="bt" id="cfx">Fechar</button><button type="button" class="bt pri" id="cfimp">Imprimir / PDF</button></div>`;
  $("cfx").onclick = () => $("dlg").close();
  $("cfimp").onclick = () => {
    CF.cat = $("cfcat").value; CF.loja = $("cfloja").value; CF.problemas = $("cfprob").checked; CF.comEstoque = $("cfest").checked;
    const w = window.open("", "_blank");
    if (!w) { $("cfmsg").innerHTML = '<div class="msg err">O navegador bloqueou a janela de impressão. Permita janelas deste site e tente de novo.</div>'; return; }
    w.document.write(cfHtml(cfMontar())); w.document.close(); w.focus(); w.print();
    $("dlg").close();
  };
  $("dlg").showModal();
}
