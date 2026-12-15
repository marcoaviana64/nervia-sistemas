// Plataforma Nervia — "olho" nos campos de senha (pedido do Marco em 15/12/2026: "uma forma de ver o que foi digitado
// na senha, aquele ícone de olho, para ver se está certo"). Vale para todo <input type="password"> da página, inclusive
// os que aparecem depois (janelas, formulários montados pela tela). Tocar no olho mostra/esconde o texto.
(function () {
  if (window.__nerviaOlho) return; window.__nerviaOlho = true;
  const ABERTO = '<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><path fill="none" stroke="currentColor" stroke-width="2" d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7S1 12 1 12z"/><circle cx="12" cy="12" r="3" fill="none" stroke="currentColor" stroke-width="2"/></svg>';
  const FECHADO = '<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><path fill="none" stroke="currentColor" stroke-width="2" d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7S1 12 1 12z"/><circle cx="12" cy="12" r="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3 3l18 18" stroke="currentColor" stroke-width="2"/></svg>';
  const css = document.createElement("style");
  css.textContent = ".nv-olho{position:relative;display:block;flex:1 1 auto;min-width:0}.nv-olho>input{width:100%;box-sizing:border-box;padding-right:42px !important}"
    + ".nv-olho-bt{position:absolute;right:4px;top:50%;transform:translateY(-50%);width:34px;height:34px;display:flex;align-items:center;justify-content:center;"
    + "border:0;background:transparent;color:inherit;opacity:.6;cursor:pointer;padding:0;margin:0;border-radius:6px;min-width:0;box-shadow:none}"
    + ".nv-olho-bt:hover,.nv-olho-bt:focus-visible{opacity:1}";
  document.head.appendChild(css);
  function preparar() {
    document.querySelectorAll('input[type="password"]:not([data-olho])').forEach((i) => {
      i.dataset.olho = "1";
      const w = document.createElement("span");
      w.className = "nv-olho";
      i.parentNode.insertBefore(w, i);
      w.appendChild(i);
      const b = document.createElement("button");
      b.type = "button"; b.className = "nv-olho-bt"; b.tabIndex = -1;
      const marca = (ver) => { b.innerHTML = ver ? FECHADO : ABERTO; b.title = ver ? "Esconder a senha" : "Ver a senha digitada"; b.setAttribute("aria-label", b.title); };
      marca(false);
      b.addEventListener("mousedown", (e) => e.preventDefault());   // não tira o foco do campo
      b.addEventListener("click", () => { const ver = i.type === "password"; i.type = ver ? "text" : "password"; marca(ver); i.focus(); });
      w.appendChild(b);
    });
  }
  const iniciar = () => { preparar(); new MutationObserver(preparar).observe(document.body, { childList: true, subtree: true }); };
  if (document.body) iniciar(); else document.addEventListener("DOMContentLoaded", iniciar);
})();
