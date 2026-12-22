// Confere no oEmbed oficial do YouTube quais vídeos do catálogo do karaokê (site/karaoke/catalogo.js) tocam fora do YouTube:
// 200 = toca; 401 = o dono não deixa; 400/404 = não existe. Precisa de acesso a www.youtube.com.
// Uso: node ferramentas/karaoke_conferir.cjs [outros ids…]   (usa o curl por causa do proxy das sessões)
const { execFile } = require("child_process"), path = require("path");
global.window = {}; require(path.resolve(__dirname, "../site/karaoke/catalogo.js"));
const itens = window.KARAOKE_CATALOGO.flatMap(([, m, , ...ids]) => ids.map((id, i) => [id, m + (i ? ` (reserva ${i})` : "")])).concat(process.argv.slice(2).map((id) => [id, "avulso"]));
const ver = ([id, nome]) => new Promise((ok) => execFile("curl", ["-s", "-m", "15", "-w", "\n%{http_code}", "https://www.youtube.com/oembed?format=json&url=" + encodeURIComponent("https://www.youtube.com/watch?v=" + id)], (e, s) => {
  const i = s.lastIndexOf("\n"), cod = s.slice(i + 1); let d = {}; try { d = JSON.parse(s.slice(0, i)); } catch { /* erro vem em texto */ }
  ok([cod, id, nome, d.title || "", d.author_name || ""].join(" | "));
}));
(async () => { for (let i = 0; i < itens.length; i += 6) (await Promise.all(itens.slice(i, i + 6).map(ver))).forEach((l) => console.log(l)); })();
