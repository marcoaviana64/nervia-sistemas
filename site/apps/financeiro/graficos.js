// Gráficos do Financeiro Nervia (versão 1.1), em SVG próprio, sem biblioteca: colunas agrupadas (entrou × saiu por mês)
// e linha do saldo projetado (fluxo de caixa), com valores negativos. Mesmas cores do Dashboard do Contratos (paleta
// validada: 1 = entradas #2a78d6, 2 = saídas #eb6834); abaixo de zero usa a cor de alerta, sempre com rótulo.
// Cada elemento com data-dica mostra a dica ao passar o mouse (ou tocar). Uso: window.FIN_GRAF.colunas(...)/.linha(...).
(function () {
  "use strict";
  const COR = { s1: "#2a78d6", s2: "#eb6834", alerta: "#b3261e", grade: "#e3eaef", eixo: "#6b7a8c" };
  const NS = "http://www.w3.org/2000/svg";
  function svg(tag, attrs, ...kids) {
    const n = document.createElementNS(NS, tag);
    for (const [k, v] of Object.entries(attrs || {})) if (v != null) n.setAttribute(k, v);
    for (const c of kids.flat()) if (c != null) n.append(c.nodeType ? c : document.createTextNode(String(c)));
    return n;
  }
  const curto = v => { const a = Math.abs(v); return a >= 1e6 ? (v / 1e6).toLocaleString("pt-BR", { maximumFractionDigits: 1 }) + " mi"
    : a >= 1e3 ? (v / 1e3).toLocaleString("pt-BR", { maximumFractionDigits: 1 }) + " mil" : Math.round(v).toLocaleString("pt-BR"); };
  // grade "redonda" entre mín e máx (inclui o zero)
  function escala(min, max) {
    min = Math.min(0, min); max = Math.max(0, max);
    if (max - min <= 0) return { de: 0, ate: 1, passo: 1 };
    const bruto = (max - min) / 4, p = Math.pow(10, Math.floor(Math.log10(bruto))), f = bruto / p;
    const passo = (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p;
    return { de: Math.floor(min / passo) * passo, ate: Math.ceil(max / passo) * passo, passo };
  }
  let dicaEl;
  function dicas(raiz) {
    if (!dicaEl) { dicaEl = document.createElement("div"); dicaEl.className = "dica"; dicaEl.hidden = true; document.body.append(dicaEl); }
    raiz.addEventListener("pointermove", e => {
      const t = e.target.closest("[data-dica]");
      if (!t) { dicaEl.hidden = true; return; }
      dicaEl.textContent = t.getAttribute("data-dica"); dicaEl.hidden = false;
      dicaEl.style.left = Math.min(e.clientX + 14, window.innerWidth - dicaEl.offsetWidth - 8) + "px"; dicaEl.style.top = (e.clientY + 14) + "px";
    });
    raiz.addEventListener("pointerleave", () => { dicaEl.hidden = true; });
    return raiz;
  }
  function grade(g, m, larg, h, esc) {
    const y = v => m.t + h - (v - esc.de) / (esc.ate - esc.de) * h;
    for (let v = esc.de; v <= esc.ate + 1e-9; v += esc.passo) {
      g.append(svg("line", { x1: m.l, x2: larg - m.r, y1: y(v), y2: y(v), stroke: Math.abs(v) < 1e-9 ? COR.eixo : COR.grade, "stroke-width": 1 }),
        svg("text", { x: m.l - 6, y: y(v) + 4, "text-anchor": "end", class: "eixo" }, curto(v)));
    }
    return y;
  }

  // colunas agrupadas: cats = [{rot, curto}], series = [{nome, cor, valores}] (valores ≥ 0)
  function colunas(larg, cats, series, fmt) {
    const H = 230, m = { t: 12, r: 8, b: 26, l: 50 }, w = larg - m.l - m.r, h = H - m.t - m.b;
    const g = svg("svg", { width: larg, height: H, viewBox: `0 0 ${larg} ${H}`, role: "img", class: "grafico" });
    const esc = escala(0, Math.max(0, ...series.flatMap(s => s.valores))), y = grade(g, m, larg, h, esc);
    const banda = w / Math.max(1, cats.length), gap = 2, bw = Math.max(2, Math.min(22, (banda * 0.72 - gap * (series.length - 1)) / series.length));
    const cada = Math.max(1, Math.ceil(cats.length / Math.max(1, Math.floor(w / 46))));
    cats.forEach((c, i) => {
      const x0 = m.l + banda * i + (banda - (bw * series.length + gap * (series.length - 1))) / 2;
      series.forEach((s, j) => {
        const v = s.valores[i]; if (!v) return;
        const topo = y(v), base = y(0), r = Math.min(4, bw / 2, base - topo), x = x0 + j * (bw + gap);
        g.append(svg("path", { d: `M${x},${base}V${topo + r}Q${x},${topo} ${x + r},${topo}H${x + bw - r}Q${x + bw},${topo} ${x + bw},${topo + r}V${base}Z`, fill: s.cor }));
      });
      g.append(svg("rect", { x: m.l + banda * i, y: m.t, width: banda, height: h, fill: "transparent",
        "data-dica": c.rot + " · " + series.map(s => s.nome + ": " + fmt(s.valores[i] || 0)).join(" · ") }));
      if (i % cada === 0) g.append(svg("text", { x: m.l + banda * i + banda / 2, y: H - 8, "text-anchor": "middle", class: "eixo" }, c.curto));
    });
    return g;
  }

  // linha em degraus do saldo dia a dia: pontos = [{d (rótulo curto), dica, v}]; abaixo de zero pinta de alerta
  function linha(larg, pontos, fmt) {
    const H = 240, m = { t: 14, r: 12, b: 26, l: 56 }, w = larg - m.l - m.r, h = H - m.t - m.b;
    const g = svg("svg", { width: larg, height: H, viewBox: `0 0 ${larg} ${H}`, role: "img", class: "grafico" });
    const vs = pontos.map(p => p.v), esc = escala(Math.min(...vs), Math.max(...vs)), y = grade(g, m, larg, h, esc);
    const passo = w / Math.max(1, pontos.length - 1), x = i => m.l + passo * i;
    let d = "";
    pontos.forEach((p, i) => { d += (i ? `H${x(i)}V${y(p.v)}` : `M${x(0)},${y(p.v)}`); });
    const id = "corte" + Math.random().toString(36).slice(2, 8);
    // acima de zero na cor 1; abaixo de zero na cor de alerta (recorte pela linha do zero)
    g.append(svg("defs", {}, svg("clipPath", { id: id + "a" }, svg("rect", { x: 0, y: 0, width: larg, height: y(0) })),
      svg("clipPath", { id: id + "b" }, svg("rect", { x: 0, y: y(0), width: larg, height: H }))));
    g.append(svg("path", { d: d + `V${y(0)}H${m.l}Z`, fill: COR.s1, opacity: 0.12, "clip-path": `url(#${id}a)` }),
      svg("path", { d: d + `V${y(0)}H${m.l}Z`, fill: COR.alerta, opacity: 0.12, "clip-path": `url(#${id}b)` }),
      svg("path", { d, fill: "none", stroke: COR.s1, "stroke-width": 2, "clip-path": `url(#${id}a)` }),
      svg("path", { d, fill: "none", stroke: COR.alerta, "stroke-width": 2, "clip-path": `url(#${id}b)` }));
    const cada = Math.max(1, Math.ceil(pontos.length / Math.max(1, Math.floor(w / 52))));
    pontos.forEach((p, i) => {
      g.append(svg("rect", { x: x(i) - passo / 2, y: m.t, width: Math.max(passo, 2), height: h, fill: "transparent", "data-dica": p.dica + " · saldo " + fmt(p.v) }));
      if (i % cada === 0) g.append(svg("text", { x: x(i), y: H - 8, "text-anchor": "middle", class: "eixo" }, p.d));
    });
    // menor saldo marcado
    let iMin = 0; vs.forEach((v, i) => { if (v < vs[iMin]) iMin = i; });
    g.append(svg("circle", { cx: x(iMin), cy: y(vs[iMin]), r: 4, fill: vs[iMin] < 0 ? COR.alerta : COR.s1, stroke: "#fff", "stroke-width": 1.5,
      "data-dica": "Menor saldo: " + pontos[iMin].dica + " · " + fmt(vs[iMin]) }));
    return g;
  }
  window.FIN_GRAF = { COR, colunas, linha, dicas };
})();
