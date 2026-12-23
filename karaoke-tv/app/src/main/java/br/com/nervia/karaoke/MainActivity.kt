package br.com.nervia.karaoke

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.TextView
import android.widget.Toast

/** NVKaraoke na TV: abre https://nervia.com.br/karaoke/ em tela cheia e traduz o controle remoto.
 *  As setas e o OK vão para a função karaokeTecla da página; o ponteiro serve para clicar DENTRO do vídeo do YouTube. */
class MainActivity : Activity() {
    companion object {
        const val PAGINA = "https://nervia.com.br/karaoke/?app=1"
        /** Tecla do controle -> nome usado pela página; null = segue o caminho normal do Android. */
        fun nomeDaTecla(codigo: Int): String? = when (codigo) {
            KeyEvent.KEYCODE_DPAD_UP -> "cima"
            KeyEvent.KEYCODE_DPAD_DOWN -> "baixo"
            KeyEvent.KEYCODE_DPAD_LEFT -> "esquerda"
            KeyEvent.KEYCODE_DPAD_RIGHT -> "direita"
            KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER, KeyEvent.KEYCODE_BUTTON_A -> "ok"
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_MEDIA_PLAY, KeyEvent.KEYCODE_MEDIA_PAUSE -> "pausa"
            KeyEvent.KEYCODE_MEDIA_NEXT, KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> "pular"
            else -> null
        }
        /** Só a página do karaokê abre na janela; link do player ou de rodapé não tira a festa da tela. */
        fun podeAbrir(esquema: String?, host: String?, caminho: String?) =
            esquema == "https" && (host == "nervia.com.br" || host == "www.nervia.com.br") && caminho?.startsWith("/karaoke") == true
    }

    internal lateinit var atualizador: Atualizador
    private var procurou = false
    private lateinit var raiz: FrameLayout
    private lateinit var aviso: TextView
    private lateinit var ponteiro: View
    internal var web: WebView? = null
    private val relogio = Handler(Looper.getMainLooper())
    private var falhou = false
    private var voltarEm = 0L
    internal var comPonteiro = false
    private var px = 0f
    private var py = 0f

    override fun onCreate(estado: Bundle?) {
        super.onCreate(estado)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        raiz = FrameLayout(this).apply { setBackgroundColor(Color.rgb(25, 13, 43)) }
        aviso = TextView(this).apply {
            setTextColor(Color.rgb(255, 246, 230)); textSize = 24f; gravity = Gravity.CENTER
            setBackgroundColor(Color.rgb(25, 13, 43)); setPadding(80, 40, 80, 40)
        }
        ponteiro = View(this).apply { setBackgroundResource(R.drawable.ponteiro); visibility = View.GONE }
        atualizador = Atualizador(this) { t -> if (t != null) avisar(t) else if (!falhou) aviso.visibility = View.GONE }
        setContentView(raiz)
        montar()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun montar() {
        raiz.removeAllViews(); usarPonteiro(false)
        val cheio = ViewGroup.LayoutParams.MATCH_PARENT
        val w = try { WebView(this) } catch (e: Exception) {
            raiz.addView(aviso, cheio, cheio)
            return avisar("Este aparelho está sem o navegador interno (WebView).\nAtualize o sistema do aparelho e abra o NVKaraoke de novo.")
        }
        web = w
        w.setBackgroundColor(Color.rgb(25, 13, 43))
        w.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true                    // a fila e as notas ficam guardadas no aparelho
            mediaPlaybackRequiresUserGesture = false    // a próxima música começa sozinha
            allowFileAccess = false
            allowContentAccess = false
        }
        w.isVerticalScrollBarEnabled = false
        w.webChromeClient = WebChromeClient()           // perguntas da página (ex.: festa nova)
        w.webViewClient = Cliente()
        raiz.addView(w, cheio, cheio)
        raiz.addView(aviso, cheio, cheio)
        val t = (28 * resources.displayMetrics.density).toInt()
        raiz.addView(ponteiro, t, t)
        carregar()
    }

    private fun carregar() {
        falhou = false
        if (aviso.visibility != View.VISIBLE || aviso.text.isEmpty()) avisar("Abrindo o NVKaraoke…")
        web?.loadUrl("$PAGINA&v=${Uri.encode(atualizador.nomeAtual())}")
        web?.requestFocus()
    }
    private fun avisar(texto: String) { aviso.text = texto; aviso.visibility = View.VISIBLE }
    private fun semConexao(motivo: String) {
        falhou = true
        avisar("Não consegui abrir o NVKaraoke.\nConfira a internet deste aparelho. Vou tentar de novo sozinho.\n\n$motivo")
        relogio.removeCallbacksAndMessages(null)
        relogio.postDelayed({ if (!isFinishing) carregar() }, 6000)
    }

    private inner class Cliente : WebViewClient() {
        override fun shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean =
            r.isForMainFrame && !podeAbrir(r.url.scheme, r.url.host, r.url.path)
        override fun onPageStarted(v: WebView, url: String?, icone: Bitmap?) { usarPonteiro(false) }
        override fun onPageFinished(v: WebView, url: String?) {
            if (falhou) return
            v.evaluateJavascript("typeof window.karaokeTecla") { r ->
                if (falhou || v !== web) return@evaluateJavascript
                if (r == "\"function\"") {
                    aviso.visibility = View.GONE
                    if (!procurou) { procurou = true; atualizador.procurar(true) }   // uma vez, ao abrir o app
                }
                else {
                    val versao = v.settings.userAgentString?.let { Regex("Chrome/(\\d+)").find(it)?.groupValues?.get(1) } ?: "?"
                    avisar("A página abriu incompleta.\nSe continuar assim, atualize o sistema do aparelho (navegador interno versão $versao) e abra de novo.")
                }
            }
        }
        override fun onReceivedError(v: WebView, r: WebResourceRequest, e: WebResourceError) {
            if (r.isForMainFrame) semConexao("${e.description} (${e.errorCode})")
        }
        override fun onReceivedHttpError(v: WebView, r: WebResourceRequest, e: WebResourceResponse) {
            if (r.isForMainFrame) semConexao("O site respondeu ${e.statusCode}")
        }
        /** Aparelho com pouca memória pode encerrar a página: monta de novo (a fila está guardada). */
        override fun onRenderProcessGone(v: WebView, d: RenderProcessGoneDetail): Boolean {
            if (v === web) { web = null; raiz.removeView(v); v.destroy(); if (!isFinishing) montar() }
            return true
        }
    }

    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        val w = web ?: return super.dispatchKeyEvent(e)
        if (e.keyCode == KeyEvent.KEYCODE_BACK) {
            if (e.action == KeyEvent.ACTION_UP && !e.isCanceled) voltar()
            return true
        }
        if (e.keyCode == KeyEvent.KEYCODE_MENU) {
            if (e.action == KeyEvent.ACTION_UP) usarPonteiro(!comPonteiro)
            return true
        }
        val nome = nomeDaTecla(e.keyCode) ?: return super.dispatchKeyEvent(e)
        if (e.action != KeyEvent.ACTION_DOWN) return true
        if (comPonteiro && nome in setOf("cima", "baixo", "esquerda", "direita", "ok")) {
            if (nome != "ok") mover(nome, e.repeatCount) else if (e.repeatCount == 0) clicar(w)
            return true
        }
        if (e.repeatCount > 0 && (nome == "ok" || nome == "pausa" || nome == "pular")) return true
        w.evaluateJavascript("window.karaokeTecla ? karaokeTecla('$nome') : ''") { r ->
            when (r) {
                "\"campo\"" -> teclado(w)
                "\"ponteiro\"" -> usarPonteiro(true)
                "\"atualizar\"" -> atualizador.procurar(false)
            }
        }
        return true
    }

    private fun teclado(w: WebView) {
        w.requestFocus()
        // o campo acabou de receber o foco: dá tempo de a página avisar o Android
        w.postDelayed({ (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(w, 0) }, 120)
    }

    private fun voltar() {
        if (comPonteiro) return usarPonteiro(false)
        val agora = SystemClock.elapsedRealtime()
        if (voltarEm != 0L && agora - voltarEm < 3000) return finish()
        voltarEm = agora
        Toast.makeText(this, "Aperte Voltar de novo para sair do NVKaraoke", Toast.LENGTH_SHORT).show()
    }

    /* ---------- ponteiro (clicar em "Pular anúncio" e nos botões do player) ---------- */
    internal fun usarPonteiro(sim: Boolean) {
        comPonteiro = sim
        ponteiro.visibility = if (sim) View.VISIBLE else View.GONE
        if (!sim) return
        px = raiz.width * 0.6f; py = raiz.height * 0.7f; posicionar()
        Toast.makeText(this, "Setas movem, OK clica, Voltar termina", Toast.LENGTH_SHORT).show()
    }
    private fun mover(nome: String, repetida: Int) {
        val passo = resources.displayMetrics.density * (if (repetida == 0) 14 else minOf(44, 14 + repetida * 2))
        when (nome) { "cima" -> py -= passo; "baixo" -> py += passo; "esquerda" -> px -= passo; else -> px += passo }
        px = px.coerceIn(0f, maxOf(0f, raiz.width - 1f)); py = py.coerceIn(0f, maxOf(0f, raiz.height - 1f)); posicionar()
    }
    private fun posicionar() { ponteiro.translationX = px; ponteiro.translationY = py }
    private fun clicar(w: WebView) {
        val t = SystemClock.uptimeMillis()
        for ((acao, quando) in listOf(MotionEvent.ACTION_DOWN to t, MotionEvent.ACTION_UP to t + 60)) {
            val m = MotionEvent.obtain(t, quando, acao, px, py, 0)
            m.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
            w.dispatchTouchEvent(m); m.recycle()
        }
    }

    override fun onPause() {   // saiu para outro app: a música para junto
        web?.evaluateJavascript("window.karaokeTecla && karaokeTecla('fundo')", null)
        super.onPause()
    }
    override fun onResume() { super.onResume(); atualizador.voltou() }
    override fun onStop() { web?.onPause(); super.onStop() }
    override fun onStart() { super.onStart(); web?.onResume() }
    override fun onDestroy() {
        relogio.removeCallbacksAndMessages(null)
        web?.let { raiz.removeView(it); it.destroy() }; web = null
        super.onDestroy()
    }
}
