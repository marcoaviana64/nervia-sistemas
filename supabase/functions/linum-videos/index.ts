// Sistema Linum 2.49 — vídeos do produto para mostrar à cliente (pedido do Marco em 12/11/2026).
// Quem chama: login com papel no Linum (horário incluído; conferido no banco pela _lin_video_pasta).
// Lê a pasta do Google Drive do produto (compartilhada com "qualquer pessoa com o link") com a chave da API (segredo
// GOOGLE_DRIVE_CHAVE, a mesma do Mídia Indoor; não vai para o navegador) e devolve só vídeos e fotos, em ordem de nome.
// 3.17: cada vídeo vem com `url` = endereço ASSINADO desta mesma função (GET, válido por 6 h) que repassa o arquivo do
// Drive com Range, para o <video> sem controles do navegador (inclusive iPhone). Tráfego de saída das funções conta na
// cota do plano (Pro: 250 GB/mês incluídos), como o download pela Nervia do Mídia Indoor.
import { admin, chaveSecreta } from "../_shared/banco.ts";
import { erro, json, servir } from "../_shared/http.ts";
import { listarPasta } from "../_shared/drive.ts";
import { arquivosParaMostrar, assinarVideo, conferirVideo, repassarVideo } from "../_shared/linum_videos.ts";

const sb = admin();
const VALIDADE_S = 6 * 3600;
// 3.18: vídeo pela Nervia DESLIGADO (decisão do Marco: sem custo por enquanto). Sem url na lista e GET recusado.
const PELA_NERVIA = false;
const base = () => (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/+$/, "") + "/functions/v1/linum-videos";

servir(async (req, quem) => {
  if (quem.tipo === "cron") return erro("Acesso negado", 401);
  const c = await req.json();
  const produto = String(c.produto ?? "");
  if (!/^[0-9a-f-]{36}$/.test(produto)) return erro("Produto inválido.");
  const { data, error } = await sb.rpc("_lin_video_pasta", { p_user: quem.userId, p_produto: produto });
  if (error) return erro(error.message, 403);
  const p = Array.isArray(data) ? data[0] : data;
  if (!p?.pasta_id) return erro("Este produto ainda não tem pasta de vídeos.");
  const chaveApi = Deno.env.get("GOOGLE_DRIVE_CHAVE") ?? "";
  if (!chaveApi) return erro("Falta a chave do Google Drive (segredo GOOGLE_DRIVE_CHAVE) nas funções.", 500);
  const itens = await listarPasta(p.pasta_id, p.chave ?? "", chaveApi);
  const exp = Math.floor(Date.now() / 1000) + VALIDADE_S, segredo = chaveSecreta();
  const arquivos = await Promise.all(arquivosParaMostrar(itens).map(async (a) =>
    PELA_NERVIA && a.tipo === "video" ? { ...a, url: `${base()}?${await assinarVideo(a.id, a.chave, exp, segredo)}` } : a));
  return json({ ok: true, produto: p.descricao, arquivos });
}, {
  permiteCliente: true,
  get: async (req) => {
    if (!PELA_NERVIA) return new Response("Vídeos desligados.", { status: 410 });
    const ok = await conferirVideo(new URL(req.url).searchParams, chaveSecreta());
    if (!ok) return new Response("Endereço do vídeo inválido ou vencido. Abra a ficha de novo.", { status: 403 });
    return await repassarVideo(ok.id, ok.chave, req.headers.get("range"), Deno.env.get("GOOGLE_DRIVE_CHAVE") ?? "");
  },
});
