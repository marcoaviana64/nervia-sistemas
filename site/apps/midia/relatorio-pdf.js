// Mídia Indoor — PDF do relatório de tempo de tela, para mandar ao cliente (pedido do Marco em 28/12/2026: a 1ª página saía
// só com o cabeçalho e as outras sem cabeçalho nenhum). As folhas A4 são montadas AQUI, medindo linha por linha, e não pelo
// navegador: toda folha tem cabeçalho, rodapé e "Página X de Y"; tabela comprida continua na folha seguinte com o título e as
// colunas repetidos. Margem da folha zero (@page) = o navegador não tem onde pôr o cabeçalho e o rodapé dele.
// Usa relCalcular, REL e os formatadores do relatorio.js e esc, CONTA, msg, TZ do index.

const PDF_CSS = `
  @page{size:A4;margin:0}
  *{box-sizing:border-box}
  body{margin:0;background:#dfe6ea;font:12px/1.4 "Segoe UI",system-ui,-apple-system,Roboto,Arial,sans-serif;color:#0f1b2d;-webkit-print-color-adjust:exact;print-color-adjust:exact}
  .folha{width:210mm;height:296mm;margin:16px auto;padding:12mm 14mm 9mm;background:#fff;display:flex;flex-direction:column;overflow:hidden;break-after:page}
  .folha:last-child{break-after:auto}
  @media print{body{background:#fff}.folha{margin:0}}
  .topo{display:flex;justify-content:space-between;align-items:center;gap:16px;border-bottom:2px solid #107e99;padding-bottom:9px;margin-bottom:14px;flex:none}
  .topo img{height:34px;display:block}.topo div{text-align:right;color:#4f5f73;font-size:11px}.topo div b{color:#0b2545;font-size:12.5px}
  .corpo{flex:1;min-height:0;overflow:hidden}
  .pe{flex:none;display:flex;justify-content:space-between;gap:12px;border-top:1px solid #ccd6de;padding-top:7px;margin-top:10px;color:#4f5f73;font-size:10px}
  .capa{background:#0b2545;color:#fff;border-radius:10px;padding:18px 20px;margin-bottom:12px}
  .capa small{display:block;color:#bfe3ec;font-size:11px;font-weight:600;letter-spacing:.08em;text-transform:uppercase}
  .capa h1{font-size:25px;line-height:1.2;margin:4px 0 6px;overflow-wrap:anywhere}.capa p{margin:0;font-size:12.5px;color:#dbe8ef}
  .kpis{display:grid;grid-template-columns:repeat(4,1fr);gap:9px;margin-bottom:12px}
  .kpi{border:1px solid #ccd6de;border-radius:8px;padding:10px 12px}.kpi b{font-size:19px;display:block;color:#0b2545;white-space:nowrap}.kpi span{font-size:11px;color:#4f5f73}
  .resumo{margin:0 0 14px;font-size:12.5px}
  .q{margin-bottom:18px}.q h2{font-size:14.5px;color:#0b2545;margin:0 0 2px}.q h2 i{font-style:normal;font-weight:400;font-size:11px;color:#4f5f73}.q .sub{margin:0 0 6px;color:#4f5f73;font-size:11px}
  svg{display:block;width:100%;height:auto}svg text{font:9.5px "Segoe UI",system-ui,Arial,sans-serif;fill:#4f5f73}
  table{width:100%;border-collapse:collapse;font-size:11.5px;table-layout:fixed}
  th,td{text-align:left;padding:5.5px 6px;border-bottom:1px solid #dde6ec;vertical-align:middle;overflow-wrap:anywhere}
  th{background:#eaf1f4;color:#33475b;font-size:10px;font-weight:700;border-bottom:0}
  .num{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}
  tr.tot td{font-weight:700;border-top:1.5px solid #0b2545;border-bottom:0}
  .barra{display:block;height:7px;background:#eaf1f4;border-radius:4px}.barra i{display:block;height:7px;background:#107e99;border-radius:4px;min-width:1px}
  .nota{border-left:3px solid #107e99;padding:2px 0 2px 10px;color:#4f5f73;font-size:11px}.nota p{margin:0 0 4px}.nota b{color:#0f1b2d}`;

// iPad, iPhone e Safari (WebKit; no iPad o Chrome também é WebKit): a impressão ignora a margem zero do @page e põe a do sistema.
// Folha mais baixa, com folga, e margem interna menor (a do sistema soma): sem isso, cada folha passava do papel e saía uma em branco.
const PDF_CSS_WEBKIT = ".folha{height:262mm;padding:3mm 7mm 2mm}";
const ehWebkit = () => /^Apple/.test(navigator.vendor || "");

const semExt = n => String(n || "").replace(/\.(mp4|m4v|jpe?g|png)$/i, "");
const barraPdf = (v, max) => `<span class="barra"><i style="width:${max ? (v / max * 100).toFixed(1) : 0}%"></i></span>`;
const plural = (n, um, varios) => `${numBR(n)} ${n === 1 ? um : varios}`;

/** Horas de tela por dia do período (dia sem exibição fica sem barra). */
function graficoDias(porDia, dias, mes) {
  const L = 688, A = 150, esq = 34, base = 128, topo = 10, passo = (L - esq) / dias;
  const val = new Map(porDia.map(d => [+d.dia.slice(8, 10), d.segundos / 3600]));
  const max = Math.max(...val.values(), 0), unid = max >= 1 ? 1 : 1 / 60, m = max / unid;   // menos de 1 h: em minutos
  const passoEixo = [1, 2, 5, 10, 15, 20, 30, 50, 100, 200, 500, 1000, 2000].find(p => m / p <= 4) || Math.ceil(m / 4);
  const teto = Math.max(passoEixo, Math.ceil(m / passoEixo) * passoEixo), y = v => base - v / teto * (base - topo);
  let s = "";
  for (let v = 0; v <= teto; v += passoEixo) s += `<line x1="${esq}" x2="${L}" y1="${y(v)}" y2="${y(v)}" stroke="${v ? "#e6edf1" : "#9fb0bd"}"/><text x="${esq - 6}" y="${y(v) + 3}" text-anchor="end">${v}${unid === 1 ? " h" : " min"}</text>`;
  const larg = Math.min(18, passo - 3);
  for (let d = 1; d <= dias; d++) {
    const x = esq + passo * (d - 1) + (passo - larg) / 2, v = (val.get(d) || 0) / unid;
    if (v > 0) { const h = Math.max(1, base - y(v)), q = Math.min(3, h); s += `<path class="col" fill="#107e99" d="M${x} ${base}v${-(h - q)}q0 ${-q} ${q} ${-q}h${larg - 2 * q}q${q} 0 ${q} ${q}v${h - q}z"/>`; }
    s += `<text x="${x + larg / 2}" y="${base + 13}" text-anchor="middle">${d}</text>`;
  }
  return `<svg viewBox="0 0 ${L} ${A}" role="img" aria-label="Tempo de tela por dia em ${esc(mesNome(mes))}">${s}</svg>`;
}

/** Conteúdo do relatório, na ordem: {html} = bloco inteiro; {titulo, sub, larguras, cab, linhas, total} = tabela que pode continuar na folha seguinte. */
function blocosRelatorio(c, periodo) {
  const uma = !!REL.tela, b = [];
  const mTopo = c.porMidia[0], maxM = mTopo.segundos;
  const comExib = c.porDia.length;
  b.push({ html: `<div class="capa"><small>Relatório de tempo de tela</small><h1>${esc(CONTA.nome)}</h1><p>${esc(periodo)} · ${uma ? "TV " + esc(c.telaSel) : plural(c.porTela.length, "TV", "TVs")}</p></div>` });
  b.push({ html: `<div class="kpis"><div class="kpi"><b>${tempoTxt(c.total)}</b><span>tempo de tela</span></div><div class="kpi"><b>${numBR(c.vezes)}</b><span>exibições</span></div>
    <div class="kpi"><b>${numBR(c.porMidia.length)}</b><span>mídias exibidas</span></div><div class="kpi"><b>${tempoTxt(c.total / c.dias)}</b><span>média por dia${uma || c.porTela.length === 1 ? "" : ", TVs somadas"}</span></div></div>` });
  b.push({ html: `<p class="resumo">No período, houve exibição em <b>${comExib} de ${plural(c.dias, "dia", "dias")}</b>. A mídia com mais tempo na tela foi <b>${esc(semExt(mTopo.nome))}</b>, com ${tempoTxt(mTopo.segundos)} (${pctTxt(mTopo.segundos, c.total)} do total) em ${plural(mTopo.vezes, "exibição", "exibições")}.</p>` });
  b.push({ html: `<div class="q"><h2>Tempo de tela por dia</h2><p class="sub">${uma || c.porTela.length === 1 ? "Tempo de exibição em cada dia do período" : "Soma de todas as TVs em cada dia do período"}</p>${graficoDias(c.porDia, c.dias, REL.mes)}</div>` });
  if (!uma) b.push({
    titulo: "Resultado por TV", larguras: [30, 18, 15, 19, 18], cab: ["TV", "#Dias com exibição", "#Exibições", "#Tempo de tela", "#Média por dia"],
    linhas: c.porTela.map(t => [`<b>${esc(t.nome)}</b>`, `${t.dias.size} de ${c.dias}`, numBR(t.vezes), tempoTxt(t.segundos), tempoTxt(t.segundos / c.dias)]),
  });
  b.push({
    titulo: "Resultado por mídia", sub: "Da mídia com mais tempo na tela para a de menos tempo",
    larguras: uma ? [35, 10, 12, 16, 18, 9] : [31, 9, 7, 12, 16, 16, 9],
    cab: ["Mídia", "Tipo", ...(uma ? [] : ["#TVs"]), "#Exibições", "#Tempo de tela", "", "#% do total"],
    linhas: c.porMidia.map(m => [`<b>${esc(semExt(m.nome))}</b>`, tipoTxt(m.tipo), ...(uma ? [] : [m.telas.size]), numBR(m.vezes), tempoTxt(m.segundos), barraPdf(m.segundos, maxM), pctTxt(m.segundos, c.total)]),
    total: ["Total", "", ...(uma ? [] : [c.porTela.length]), numBR(c.vezes), tempoTxt(c.total), "", "100,0%"],
  });
  if (!uma && c.porTela.length > 1) for (const t of c.porTela) {
    const ms = c.porTelaMidia.filter(x => x.tela === t.id).sort((x, y) => y.segundos - x.segundos);
    b.push({
      titulo: `Mídias na TV ${t.nome}`, sub: `${plural(ms.length, "mídia", "mídias")} · ${tempoTxt(t.segundos)} de tela · exibição em ${t.dias.size} de ${plural(c.dias, "dia", "dias")}`,
      larguras: [40, 12, 18, 20, 10], cab: ["Mídia", "#Exibições", "#Tempo de tela", "", "#% da TV"],
      linhas: ms.map(m => [esc(semExt(m.nome)), numBR(m.vezes), tempoTxt(m.segundos), barraPdf(m.segundos, ms[0].segundos), pctTxt(m.segundos, t.segundos)]),
    });
  }
  b.push({ html: `<div class="nota"><p><b>Como os números são medidos.</b> A própria TV registra o tempo em que cada mídia ficou de fato na tela, com a TV ligada e o aplicativo aberto, em horário de Brasília. Exibições de menos de 1 segundo não contam.</p><p>Média por dia = tempo de tela ÷ ${plural(c.dias, "dia", "dias")} do período. Os percentuais são arredondados.</p></div>` });
  return b;
}

/** Distribui os blocos em folhas A4 no documento da janela de impressão. */
function montarFolhas(doc, blocos, topo, pe) {
  let corpo;
  const nova = () => {
    const f = doc.createElement("section"); f.className = "folha";
    f.innerHTML = `<header class="topo">${topo}</header><div class="corpo"></div><footer class="pe"><span>${pe}</span><span class="pag"></span></footer>`;
    doc.body.appendChild(f); corpo = f.querySelector(".corpo");
  };
  // overflow de margem: compara o fim do último elemento com o fim do corpo
  const cabe = () => !corpo.lastElementChild || corpo.lastElementChild.getBoundingClientRect().bottom <= corpo.getBoundingClientRect().bottom + .5;
  nova();
  for (const b of blocos) {
    if (b.html) {
      const d = doc.createElement("div"); d.innerHTML = b.html;
      const el = d.firstElementChild; corpo.appendChild(el);
      if (!cabe() && corpo.children.length > 1) { nova(); corpo.appendChild(el); }
      continue;
    }
    const num = b.cab.map(x => x.startsWith("#"));
    const linhas = b.linhas.map(l => ({ l })); if (b.total) linhas.push({ l: b.total, tot: true });
    const celulas = l => l.map((x, i) => `<td${num[i] ? ' class="num"' : ""}>${x}</td>`).join("");
    const quadro = cont => {
      const q = doc.createElement("div"); q.className = "q";
      q.innerHTML = `<h2>${esc(b.titulo)}${cont ? " <i>(continuação)</i>" : ""}</h2>${b.sub && !cont ? `<p class="sub">${esc(b.sub)}</p>` : ""}
        <table><colgroup>${b.larguras.map(w => `<col style="width:${w}%">`).join("")}</colgroup><thead><tr>${b.cab.map((x, i) => `<th${num[i] ? ' class="num"' : ""}>${esc(x.replace("#", ""))}</th>`).join("")}</tr></thead><tbody></tbody></table>`;
      corpo.appendChild(q); return q;
    };
    let q = quadro(false), tb = q.querySelector("tbody"), cont = false;
    for (let i = 0; i < linhas.length; i++) {
      const tr = doc.createElement("tr"); if (linhas[i].tot) tr.className = "tot";
      tr.innerHTML = celulas(linhas[i].l); tb.appendChild(tr);
      if (cabe()) continue;
      const nq = tb.children.length;
      if (nq === 1 && corpo.children.length === 1) continue;   // linha maior que a folha: não há o que dividir
      if (nq <= 3 && corpo.children.length > 1) {               // só o título e 1 ou 2 linhas caberiam: o quadro inteiro vai para a folha nova
        nova(); corpo.appendChild(q); continue;
      }
      // nunca sobram só 1 ou 2 linhas (ou o total sozinho) na folha seguinte: as anteriores vão junto
      const levar = [...tb.children].slice(-Math.min(nq - 1, Math.max(1, 3 - (linhas.length - 1 - i))));
      nova(); cont = true; q = quadro(cont); tb = q.querySelector("tbody"); levar.forEach(x => tb.appendChild(x));
    }
  }
  const pags = doc.querySelectorAll(".pag");
  pags.forEach((p, i) => { p.textContent = `Página ${i + 1} de ${pags.length}`; });
}

async function relImprimir() {
  const c = relCalcular();
  if (!c.linhas.length) return;
  const w = window.open("", "_blank");
  if (!w) { msg("err", "O navegador bloqueou a janela da impressão. Permita janelas deste site e tente de novo."); return; }
  const mes = mesNome(REL.mes), parcial = REL.mes === hojeBR().slice(0, 7);
  const periodo = `${c.dias === 1 ? "1º" : `1º a ${c.dias}`} de ${mes}${parcial ? " (mês em andamento)" : ""}`;
  const titulo = `Tempo de tela - ${CONTA.nome} - ${mes}${c.telaSel ? " - " + c.telaSel : ""}`;
  const gerado = new Date().toLocaleString("pt-BR", { timeZone: TZ, day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit" });
  w.document.write(`<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>${esc(titulo)}</title><style>${PDF_CSS}${ehWebkit() ? PDF_CSS_WEBKIT : ""}</style></head><body></body></html>`);
  w.document.close();
  montarFolhas(w.document, blocosRelatorio(c, periodo),
    `<img src="${location.origin}/img/nervia-logo.png" alt="Nervia Tecnologia"><div><b>Relatório de tempo de tela</b><br>${esc(CONTA.nome)} · ${esc(mes)}${c.telaSel ? " · " + esc(c.telaSel) : ""}</div>`,
    `Relatório gerado pela Nervia Tecnologia · Mídia Indoor · nervia.com.br · ${gerado}`);
  // espera o logo (no máximo 3 s) para ele não faltar no PDF
  await Promise.race([Promise.all([...w.document.images].map(i => i.decode().catch(() => {}))), new Promise(r => setTimeout(r, 3000))]);
  if (w.closed) return;
  w.addEventListener("afterprint", () => w.close());
  w.focus(); w.print();
}
