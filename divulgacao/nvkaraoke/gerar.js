// Guia do NVKaraoke em PDF. Antes: testes/karaoke/tela_karaoke_test.js <prints>. Uso: node divulgacao/nvkaraoke/gerar.js <prints> <saida.pdf>
const fs = require("fs"), path = require("path"), { chromium } = require("playwright");
(async () => {
  const [prints, saida] = process.argv.slice(2), tmp = path.join(prints, "guia.html");
  fs.writeFileSync(tmp, fs.readFileSync(path.join(__dirname, "guia.html"), "utf8").replaceAll("PRINTS/", ""));
  const n = await chromium.launch(), p = await n.newPage(); await p.goto("file://" + tmp);
  await p.pdf({ path: saida, preferCSSPageSize: true, printBackground: true, displayHeaderFooter: true, headerTemplate: "<span></span>",
    footerTemplate: '<div style="font:8px sans-serif;color:#6a5a80;width:100%;padding:0 16mm;display:flex;justify-content:space-between"><span>NVKaraoke · Guia gerado pela Nervia</span><span>Página <span class="pageNumber"></span> de <span class="totalPages"></span></span></div>' });
  await n.close();
})();
