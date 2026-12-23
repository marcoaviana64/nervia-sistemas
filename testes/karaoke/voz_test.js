// Nota da voz (site/karaoke/voz.js) com sons fabricados. Uso: node testes/karaoke/voz_test.js [arquivo.wav para o teste de tela]
const { KARAOKE_VOZ: V } = require("../../site/karaoke/voz.js");
let falhas = 0; const ok = (c, n) => { console.log((c ? "ok  " : "FALHOU  ") + n); if (!c) falhas++; };
const TX = 48000, N = 2048, P = 0.1;
let s = 7; const acaso = () => (s = (s * 16807) % 2147483647) / 1073741823.5 - 1;
const voz = (hz, v) => (t) => v * (Math.sin(6.2832 * hz * t) + 0.6 * Math.sin(12.566 * hz * t) + 0.4 * Math.sin(18.85 * hz * t));
const TV = (t) => 0.008 * (Math.sin(6.2832 * 220 * t) + Math.sin(6.2832 * 277.2 * t) + Math.sin(6.2832 * 329.6 * t) + Math.sin(6.2832 * 87 * t)) + 0.01 * acaso();
function musica(canta, seg = 60) { const j = V.juiz(P); for (let k = 0; k < seg / P; k++) { const t0 = k * P, f = canta(t0, k); j.ouvir(Float32Array.from({ length: N }, (_, i) => TV(t0 + i / TX) + (f ? f(t0 + i / TX) : 0)), TX); } return { n: j.nota(), s: j.segundos() }; }
for (const hz of [90, 220, 440, 880]) { const r = V.tom(Float32Array.from({ length: N }, (_, i) => voz(hz, 0.1)(i / TX)), TX); ok(Math.abs(r.hz - hz) < hz * 0.01 && r.clareza > 0.9, `acha o tom de ${hz} Hz (${r.hz.toFixed(1)})`); }
ok(V.tom(Float32Array.from({ length: N }, acaso), TX).clareza < 0.5, "chiado não é voz");
const notas = [220, 247, 262, 294], bem = musica((t) => (t % 5 < 3 ? voz(notas[Math.floor(t) % 4], 0.12) : null)), pouco = musica((t) => (t % 20 < 1.5 ? voz(220, 0.04) : null)), mudo = musica(() => null), falando = musica((t, k) => (t % 5 < 3 ? voz(120 + (k * 53) % 90, 0.05) : null));
ok(bem.n >= 90 && bem.n <= 100, "canta bastante, firme e com vontade: " + bem.n); ok(falando.n < bem.n, "voz solta vale menos: " + falando.n); ok(pouco.n < 85 && pouco.n >= 60, "canta pouco e baixinho: " + pouco.n); ok(mudo.s < 5, `só o som da TV não conta como voz (${mudo.s.toFixed(1)} s)`);
if (process.argv[2]) { const n = TX * 12, b = Buffer.alloc(44 + n * 2); b.write("RIFF", 0); b.writeUInt32LE(36 + n * 2, 4); b.write("WAVEfmt ", 8); b.writeUInt32LE(16, 16); b.writeUInt16LE(1, 20); b.writeUInt16LE(1, 22); b.writeUInt32LE(TX, 24); b.writeUInt32LE(TX * 2, 28); b.writeUInt16LE(2, 32); b.writeUInt16LE(16, 34); b.write("data", 36); b.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) { const t = i / TX; b.writeInt16LE(Math.round(32000 * (TV(t) + (t % 3 < 2 ? voz(notas[Math.floor(t) % 4], 0.12)(t) : 0))), 44 + i * 2); } require("fs").writeFileSync(process.argv[2], b); }
console.log(falhas ? falhas + " FALHA(S)" : "TUDO OK"); process.exit(falhas ? 1 : 0);
