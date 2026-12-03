# Corrida online com cartas de piloto — ARQUIVADO (03/12/2026)

Ideia do Marco (03/12/2026): jogo de corrida online no navegador, até 8 jogadores, cada piloto com uma carta (raridade, nível, atributos).
Demo feita e arquivada no mesmo dia por decisão do Marco: **"custa muito e ainda não temos receita"**.

- `index.html`: a demo (Three.js r128 do cdnjs; adversários simulados no navegador; pilotos fictícios; nome provisório "TurboLiga").
  Fica FORA de `site/`, então não é publicada. Também está no artifact privado "Corrida online — demo".
- Custo levantado (documentação oficial do Supabase, 03/12/2026): Realtime Broadcast conta 1 mensagem enviada + 1 por quem recebe
  (sala de 8 = 8 por envio). Pro: 5 milhões de mensagens/mês incluídas, US$ 2,50 por milhão acima; 500 conexões; **500 mensagens/s
  com limite de gasto** (2.500/s sem). Uma corrida (8 jogadores, ~100 s) = ~32 mil mensagens a 5 atualizações/s (320/s) ou ~64 mil a 10/s
  (640/s, acima do limite do Pro com limite de gasto). Estimativa: 20 corridas/dia ≈ US$ 37/mês; 100/dia ≈ US$ 228/mês.
- Alternativa não conferida: servidor de jogo próprio (Cloudflare Durable Objects ou Cloud Run); a página de preços da Cloudflare
  não abriu na sessão. Para retomar: ler os preços oficiais antes.
- Só voltar a isto se o Marco pedir; um "joguinho" sem custo de servidor (ex.: só um jogador, sem tempo real) seria aceitável.
