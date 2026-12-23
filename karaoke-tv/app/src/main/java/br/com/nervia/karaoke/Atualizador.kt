package br.com.nervia.karaoke

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/** Versão publicada no site (nvkaraoke.json). */
data class Versao(val codigo: Long, val nome: String, val apk: String, val novidades: String)

/** Atualização pelo próprio app (1.1, pedido do Marco em 23/12/2026, como no NVPlayer): ao abrir, compara com o site,
 *  pergunta, baixa e abre o instalador do Android. avisar(null) tira o aviso da tela. */
class Atualizador(private val act: Activity, private val avisar: (String?) -> Unit) {
    companion object {
        const val ARQUIVO = "https://nervia.com.br/nvkaraoke.json"
        const val DIA = 24 * 3_600_000L
        fun lerVersao(json: String): Versao? {
            val o = JSONObject(json); val c = o.optLong("codigo"); val apk = o.optString("apk")
            return if (c <= 0 || !apk.startsWith("https://nervia.com.br/")) null else Versao(c, o.optString("nome").ifBlank { "$c" }, apk, o.optString("novidades"))
        }
        fun codigo(i: PackageInfo): Long = if (Build.VERSION.SDK_INT >= 28) i.longVersionCode else @Suppress("DEPRECATION") i.versionCode.toLong()
        /** Oferece? Na abertura respeita o "Depois" (1 dia). */
        fun deveOferecer(v: Versao, instalada: Long, automatico: Boolean, agora: Long, adiadaAte: Long) = v.codigo > instalada && (!automatico || agora >= adiadaAte)
    }
    private val instalada = act.packageManager.getPackageInfo(act.packageName, 0)
    private val guarda = act.getSharedPreferences("atualizacao", Context.MODE_PRIVATE)
    private var ocupado = false
    private var pendente: File? = null   // baixado, esperando a pessoa liberar a instalação nas configurações

    fun nomeAtual(): String = instalada.versionName ?: "?"
    private fun toast(t: String) = Toast.makeText(act, t, Toast.LENGTH_LONG).show()
    private fun naTela(f: () -> Unit) = act.runOnUiThread { if (!act.isFinishing && !act.isDestroyed) f() }

    fun procurar(automatico: Boolean) {
        if (ocupado) return
        ocupado = true
        thread {
            val v = try { lerVersao(abrir(ARQUIVO) { it.inputStream.bufferedReader().readText() }) } catch (_: Exception) { null }
            naTela { ocupado = false; responder(v, automatico) }
        }
    }
    internal fun responder(v: Versao?, automatico: Boolean) {
        if (v == null) { if (!automatico) toast("Não consegui conferir a versão. Veja a internet."); return }
        if (!deveOferecer(v, codigo(instalada), automatico, System.currentTimeMillis(), guarda.getLong("adiada", 0))) {
            if (!automatico) toast("Você já está na versão mais nova (${nomeAtual()}).")
            return
        }
        janela().setTitle("Nova versão do NVKaraoke: ${v.nome}")
            .setMessage("Versão instalada: ${nomeAtual()}\n\n" + (if (v.novidades.isBlank()) "" else "O que mudou: ${v.novidades}\n\n") + "Quer atualizar? A chave, a fila e as notas continuam.")
            .setPositiveButton("Atualizar agora") { _, _ -> baixar(v) }
            .setNegativeButton("Depois") { _, _ -> guarda.edit().putLong("adiada", System.currentTimeMillis() + DIA).apply() }
            .show()
    }
    private fun janela() = AlertDialog.Builder(act, android.R.style.Theme_DeviceDefault_Dialog_Alert)

    private fun <T> abrir(url: String, usar: (HttpURLConnection) -> T): T {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 15000; c.readTimeout = 30000; c.useCaches = false
        try { if (c.responseCode != 200) error("O site respondeu ${c.responseCode}"); return usar(c) } finally { c.disconnect() }
    }
    private fun baixar(v: Versao) {
        if (ocupado) return
        ocupado = true; avisar("Baixando a versão ${v.nome}…")
        thread {
            val r = runCatching {
                val dir = File(act.cacheDir, "atualizacao").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
                val arq = File(dir, "nvkaraoke.apk")
                abrir(v.apk) { c ->
                    val total = c.contentLength; var lido = 0L; var antes = -1L
                    c.inputStream.use { de -> arq.outputStream().use { para ->
                        val b = ByteArray(64 * 1024)
                        while (true) {
                            val n = de.read(b); if (n < 0) break
                            para.write(b, 0, n); lido += n
                            val p = if (total > 0) lido * 100 / total else -1
                            if (p >= antes + 5) { antes = p; naTela { avisar("Baixando a versão ${v.nome}… $p%") } }
                        }
                    } }
                }
                val i = act.packageManager.getPackageArchiveInfo(arq.path, 0)
                if (i == null || i.packageName != act.packageName || codigo(i) <= codigo(instalada)) { arq.delete(); error("O arquivo veio incompleto") }
                arq
            }
            naTela { ocupado = false; avisar(null); r.fold({ instalar(it) }, { toast("Não consegui atualizar: ${it.message}. Tente de novo em Notas, Procurar atualização.") }) }
        }
    }
    private fun instalar(arq: File) {
        if (Build.VERSION.SDK_INT >= 26 && !act.packageManager.canRequestPackageInstalls()) {
            pendente = arq
            janela().setTitle("Liberar a atualização")
                .setMessage("Só na primeira vez: o aparelho precisa permitir que o NVKaraoke instale a atualização.\n\nNa tela que vai abrir, ligue o NVKaraoke e aperte Voltar.\n\n" +
                    "No Fire TV: Configurações, Minha Fire TV, Opções do desenvolvedor, Instalar apps desconhecidos, NVKaraoke: Ligado.")
                .setPositiveButton("Abrir a configuração") { _, _ ->
                    try { act.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${act.packageName}"))) }
                    catch (_: ActivityNotFoundException) { toast("Libere o NVKaraoke em Configurações, Minha Fire TV, Opções do desenvolvedor, Instalar apps desconhecidos. Depois volte aqui.") }
                }
                .setNegativeButton("Agora não") { _, _ -> pendente = null }.show()
            return
        }
        pendente = null
        val i = Intent(Intent.ACTION_VIEW).setDataAndType(FileProvider.getUriForFile(act, "${act.packageName}.arquivos", arq), "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        try { act.startActivity(i) } catch (_: ActivityNotFoundException) { toast("O aparelho não abriu o instalador. Use o Downloader: nervia.com.br/nvkaraoke.apk") }
    }
    /** No onResume: se a pessoa acabou de liberar a permissão, continua a instalação. */
    fun voltou() { pendente?.let { if (Build.VERSION.SDK_INT < 26 || act.packageManager.canRequestPackageInstalls()) instalar(it) } }
}
