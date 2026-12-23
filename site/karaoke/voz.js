"use strict";
// Nota da voz do NVKaraoke: o celular de quem canta ouve pelo microfone e só manda para a TV os pontos.
// Nada é gravado. É brincadeira: vale cantar bastante, com a voz firme e com vontade; não compara com a melodia.
(function (alvo) {
  /** Tom da voz no trecho: { hz, clareza de 0 a 1 }. Voz perto do microfone tem clareza alta; ruído e fala da sala, baixa. */
  function tom(x, taxa) {
    const n = x.length, meio = n >> 1, min = Math.floor(taxa / 1000), max = Math.min(meio, Math.ceil(taxa / 75)), r = new Float32Array(max + 1);
    let maior = 0;
    for (let d = min; d <= max; d++) {
      let ac = 0, m = 0;
      for (let i = 0; i < n - d; i += 2) { const a = x[i], b = x[i + d]; ac += a * b; m += a * a + b * b; }
      r[d] = m ? 2 * ac / m : 0; if (d > min && r[d] > maior) maior = r[d];
    }
    for (let d = min + 1; d < max; d++) if (r[d] > 0.9 * maior && r[d] >= r[d - 1] && r[d] >= r[d + 1]) {
      const c = r[d - 1] - 2 * r[d] + r[d + 1]; return { hz: taxa / (d + (c ? (r[d - 1] - r[d + 1]) / (2 * c) : 0)), clareza: r[d] };
    }
    return { hz: 0, clareza: 0 };
  }
  const volume = (x) => { let s = 0; for (const v of x) s += v * v; return 10 * Math.log10(s / x.length + 1e-10); };
  /** Junta os trechos de uma música. passo = segundos entre um trecho e outro. */
  function juiz(passo) {
    const dbs = []; let total = 0, voz = 0, firmes = 0, pares = 0, forca = 0, antes = 0;
    const lim = (v) => Math.max(0, Math.min(1, v));
    return {
      ouvir(x, taxa) {
        const db = volume(x); total++; dbs.push(db); if (dbs.length > 40 / passo) dbs.shift();
        // o som da TV fica no fundo o tempo todo: só vale o que está bem acima dele
        const fundo = [...dbs].sort((a, b) => a - b)[Math.floor(dbs.length / 10)], corte = Math.max(-55, Math.min(-28, fundo + 9));
        let cantou = false;
        if (db > corte) {
          const t = tom(x, taxa);
          if (t.clareza > 0.75) {
            cantou = true; voz++; forca += lim((db - fundo - 8) / 16);
            if (antes) { pares++; if (Math.abs(12 * Math.log2(t.hz / antes)) < 0.7) firmes++; }
            antes = t.hz;
          }
        }
        if (!cantou) antes = 0;
        return { db, cantou };
      },
      segundos: () => voz * passo,
      nota: () => Math.round(60 + 18 * lim(voz / Math.max(1, total) / 0.35) + 12 * (pares ? lim(firmes / pares / 0.85) : 0) + 10 * (voz ? forca / voz : 0)),
    };
  }
  alvo.KARAOKE_VOZ = { tom, volume, juiz };
})(typeof window === "undefined" ? module.exports : window);
