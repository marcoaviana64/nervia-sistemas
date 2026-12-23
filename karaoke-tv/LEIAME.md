# NVKaraoke, app da TV (Fire TV, Google TV, TV box)
WebView em tela cheia que abre `https://nervia.com.br/karaoke/?app=1`; mudança na página chega sem APK novo. Pacote `br.com.nervia.karaoke`, minSdk 24.
- Controle: as setas e o OK viram `karaokeTecla(nome)` na página (`controleRemoto` em `site/karaoke/karaoke.js`). O teclado é o da própria página (`abrirTeclado`; campos só leitura): o do Fire TV prendia a pessoa no nome (23/12/2026), então a resposta `campo` não é mais usada; `ponteiro` liga a seta que clica dentro do vídeo (anúncio, play). Menu também liga o ponteiro. Voltar duas vezes sai.
- Voltar chega por KEYCODE_BACK: com targetSdk 36 isso depende de `enableOnBackInvokedCallback="false"` no manifesto.
- Só `/karaoke` do site abre na janela. Sem internet tenta de novo a cada 6 s; página encerrada por falta de memória é remontada.
- Fire TV com **Vega OS** (Stick 4K Select e os modelos de 2026) não instala APK.

Compilar: SDK 36, `local.properties` com `sdk.dir`, `./gradlew testReleaseUnitTest lintRelease assembleRelease` (Maven bloqueado: ver `iptv-tv/LEIAME.md`; Robolectric 14 e 15 em `-Probolectric.dir`). A cada versão: subir `versionCode`/`versionName`, copiar para `site/nvkaraoke.apk` e atualizar `site/nvkaraoke.json` (codigo, nome, novidades) no mesmo merge; o app avisa ao abrir e se atualiza (`Atualizador.kt`).
Assinatura: `assinatura.properties` + `nvkaraoke.jks` FORA do git (entregues ao Marco em 22/12/2026; SHA-256 `47402d21…8767`). Sem eles a atualização não instala por cima.
Ícones: `python3 ferramentas/karaoke_icone.py`. Guia em PDF: `divulgacao/nvkaraoke/gerar.js`.
