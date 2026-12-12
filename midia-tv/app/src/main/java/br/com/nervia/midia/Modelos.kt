package br.com.nervia.midia

import org.json.JSONArray
import org.json.JSONObject

/** Um arquivo da playlist, como a função midia-tv entrega. */
data class Item(
    val id: String,              // id do arquivo no Google Drive
    val nome: String,
    val tipo: String,            // "video" | "imagem"
    val md5: String,
    val tamanho: Long,
    val tempoS: Int?,            // imagens: segundos na tela
    val url: String,             // download pela API do Drive (sem a chave)
    val chaveRecurso: String?,   // resource key de pastas antigas
) {
    /** Nome do arquivo no aparelho: muda quando o conteúdo muda (md5), então arquivo trocado é baixado de novo. */
    val arquivo: String
        get() {
            val ext = nome.substringAfterLast('.', "").lowercase().takeIf { it.matches(Regex("[a-z0-9]{2,4}")) }
                ?: if (tipo == "video") "mp4" else "img"
            val marca = md5.ifBlank { tamanho.toString() }.filter { it.isLetterOrDigit() }.take(32)
            return "${id.filter { it.isLetterOrDigit() || it == '_' || it == '-' }}_$marca.$ext"
        }
}

data class Playlist(
    val tela: String,
    val playlist: String,
    val itens: List<Item>,
    val conteudo: String,        // muda quando qualquer arquivo, ordem ou tempo muda
    val chaveApi: String,
    val intervaloPlaylistS: Int,
    val intervaloSinalS: Int,
    val rotacao: Int,            // graus no sentido horário: 0, 90, 180, 270 (posição da TV, escolhida no painel)
    val pausada: Boolean = false,       // sem créditos de dias: tela de espera com a mensagem neutra
    val liberadaAte: String? = null,    // "AAAA-MM-DD": último dia em que pode passar sem falar com a Nervia (null = sem limite)
    val atualizar: PedidoApp? = null,   // atualização do app pedida pelo painel (2.7)
    val rodape: RodapeCfg = RodapeCfg(), // faixa por cima do vídeo: hora, texto do local e marca (2.11)
) {
    companion object {
        fun deJson(j: JSONObject): Playlist {
            val arr = j.optJSONArray("itens") ?: JSONArray()
            val itens = (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                Item(
                    id = o.getString("id"), nome = o.optString("nome"), tipo = o.optString("tipo"), md5 = o.optString("md5"),
                    tamanho = o.optLong("tamanho"), tempoS = if (o.isNull("tempo_s")) null else o.optInt("tempo_s"),
                    url = o.getString("url"), chaveRecurso = o.optString("chave_recurso").takeIf { it.isNotBlank() && it != "null" },
                )
            }.filter { it.tipo == "video" || it.tipo == "imagem" }
            return Playlist(
                tela = j.optString("tela"), playlist = j.optString("playlist"), itens = itens, conteudo = j.optString("conteudo"),
                chaveApi = j.optString("chave_api"),
                intervaloPlaylistS = j.optInt("intervalo_playlist_s", 300).coerceIn(20, 3600),
                intervaloSinalS = j.optInt("intervalo_sinal_s", 180).coerceIn(60, 3600),
                rotacao = j.optInt("rotacao", 0).let { if (it in listOf(0, 90, 180, 270)) it else 0 },
                pausada = j.optBoolean("pausada", false),
                atualizar = PedidoApp.deJson(j.optJSONObject("atualizar")),
                rodape = RodapeCfg.deJson(j.optJSONObject("rodape")),
                liberadaAte = j.optString("liberada_ate").takeIf { it.matches(Regex("\\d{4}-\\d{2}-\\d{2}")) },
            )
        }
    }
}

/** Rodapé por cima do vídeo (escolhido no painel, por TV). Desligado = como antes. */
data class RodapeCfg(val ligado: Boolean = false, val texto: String = "", val marca: Boolean = true) {
    fun json(): JSONObject = JSONObject().put("ligado", ligado).put("texto", texto).put("marca", marca)
    companion object {
        fun deJson(j: JSONObject?): RodapeCfg = if (j == null) RodapeCfg() else RodapeCfg(
            ligado = j.optBoolean("ligado", false),
            texto = j.optString("texto").filter { !it.isISOControl() }.trim().take(60),
            marca = j.optBoolean("marca", true),
        )
    }
}

/** Créditos de dias: a data de hoje em Brasília, no formato da liberada_ate (sem java.time: minSdk 24). */
object Creditos {
    const val MENSAGEM = "Esta TV está pausada no momento. Para voltar a exibir, fale com a Nervia."
    fun hoje(agora: java.util.Date = java.util.Date()): String =
        java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US).apply { timeZone = java.util.TimeZone.getTimeZone("America/Sao_Paulo") }.format(agora)
    /** Passou do último dia liberado? (sem data = sem limite) */
    fun vencida(liberadaAte: String?, hoje: String = hoje()): Boolean = liberadaAte != null && hoje > liberadaAte
}

/** A TV foi desvinculada no painel (o token deixou de valer). */
class Desvinculada : Exception("TV desvinculada")
