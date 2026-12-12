package br.com.nervia.midia

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.os.Handler
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Rodapé por cima do vídeo (2.11, pedido do Marco em 11/12/2026 a partir de um totem de outra empresa): faixa fina, escura
 * e semitransparente no pé da tela com a hora de Brasília à esquerda, o texto do local no meio e a marca da Nervia à
 * direita (a equipe Nervia pode retirar a marca). Fica no palco, então gira junto com a TV em pé. A vitrine e a tela do
 * código ficam por cima dela (são opacas), então ela só aparece com mídia passando.
 */
class Faixa(private val ctx: Context, private val handler: Handler) {
    private fun texto(cor: Int, negrito: Boolean = false) = TextView(ctx).apply {
        setTextColor(cor); maxLines = 1; isSingleLine = true; includeFontPadding = false
        if (negrito) typeface = Typeface.DEFAULT_BOLD
        setShadowLayer(3f, 0f, 1f, Color.argb(160, 0, 0, 0))
    }

    private val hora = texto(Color.WHITE, negrito = true)
    private val data = texto(Color.rgb(170, 190, 196))
    private val local = texto(Color.WHITE).apply { isSingleLine = false; setHorizontallyScrolling(false); maxLines = 1; ellipsize = TextUtils.TruncateAt.END; gravity = Gravity.CENTER }
    private val marca = ImageView(ctx).apply { setImageResource(R.drawable.vitrine_logo); adjustViewBounds = true; scaleType = ImageView.ScaleType.FIT_END }
    private val blocoHora = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; addView(hora); addView(data) }
    val view = LinearLayout(ctx).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; visibility = View.GONE
        setBackgroundColor(FUNDO)
        addView(blocoHora, LinearLayout.LayoutParams(-2, -2))
        addView(local, LinearLayout.LayoutParams(0, -2, 1f))
        addView(marca, LinearLayout.LayoutParams(-2, -2))
    }
    var cfg = RodapeCfg(); private set

    private val relogio = object : Runnable {
        override fun run() {
            val agora = System.currentTimeMillis()
            hora.text = HORA.format(Date(agora)); data.text = DATA.format(Date(agora)).replace(".", "")
            handler.postDelayed(this, 60_000 - agora % 60_000 + 200)   // na virada de cada minuto
        }
    }

    /** Tamanho proporcional ao palco (a menor dimensão: em pé ou deitada, a faixa tem a mesma altura). */
    fun arrumar(largura: Int, altura: Int) {
        val h = (minOf(largura, altura) * ALTURA).toInt().coerceAtLeast(24)
        view.layoutParams = FrameLayout.LayoutParams(-1, h, Gravity.BOTTOM)
        val pad = (h * 0.45f).toInt()
        view.setPadding(pad, 0, pad, 0)
        hora.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.48f)
        data.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.30f)
        (data.layoutParams as? LinearLayout.LayoutParams)?.leftMargin = (h * 0.25f).toInt()
        local.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.40f)
        local.setPadding(pad, 0, pad, 0)
        marca.layoutParams = LinearLayout.LayoutParams(-2, (h * 0.50f).toInt())
        view.requestLayout()
    }

    fun aplicar(c: RodapeCfg) {
        cfg = c
        local.text = c.texto
        marca.visibility = if (c.marca) View.VISIBLE else View.GONE
        handler.removeCallbacks(relogio)
        if (c.ligado) { view.visibility = View.VISIBLE; relogio.run() } else view.visibility = View.GONE
    }

    /** Textos na tela (para os testes). */
    fun textos(): List<String> = listOf(hora.text.toString(), data.text.toString(), local.text.toString())
    val marcaVisivel get() = marca.visibility == View.VISIBLE

    companion object {
        const val ALTURA = 0.075f                       // da menor dimensão da tela
        val FUNDO = Color.argb(178, 6, 14, 17)          // escuro, ~70% opaco
        private val BRASILIA = TimeZone.getTimeZone("America/Sao_Paulo")
        private val HORA = SimpleDateFormat("HH:mm", Locale.US).apply { timeZone = BRASILIA }
        private val DATA = SimpleDateFormat("EEE dd/MM", Locale("pt", "BR")).apply { timeZone = BRASILIA }
    }
}
