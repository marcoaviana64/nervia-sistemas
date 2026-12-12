package br.com.nervia.midia

import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.drawable.BitmapDrawable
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
 * 2.14 (app 1.17, pedido do Marco): a marca virou "Mídia Indoor" + nervia.com.br/midia + um QR code que leva para a página
 * do produto (HTTPS://NERVIA.COM.BR/M → /midia/?o=tv, contada nos Acessos do site), para quem olha a TV saber que pode contratar. O QR cabe dentro da
 * faixa (o Marco achou grande o de 1,5× a altura, que subia acima dela); some junto com a marca quando a Nervia a retira.
 * Discreta (Marco: "o rodapé não pode atrapalhar; somos contratados para mostrar o vídeo do cliente"): faixa mais fina
 * (5,5% da menor dimensão), fundo mais transparente e o QR só aparece de vez em quando (QR_MOSTRA a cada QR_CICLO);
 * no resto do tempo fica só o texto pequeno "Mídia Indoor · nervia.com.br/midia".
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
    private val nome = texto(Color.WHITE, negrito = true).apply { text = "Mídia Indoor" }
    private val site = texto(Color.rgb(140, 214, 232)).apply { text = "nervia.com.br/midia" }
    private val marca = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.END or Gravity.CENTER_VERTICAL; addView(nome); addView(site) }
    private val qr = ImageView(ctx).apply {
        // um pixel por módulo no PNG: amplia sem suavizar para os quadrados ficarem nítidos
        setImageDrawable(BitmapDrawable(ctx.resources, BitmapFactory.decodeResource(ctx.resources, R.drawable.rodape_qr)).apply { setFilterBitmap(false); setAntiAlias(false) })
        scaleType = ImageView.ScaleType.FIT_CENTER; setBackgroundColor(Color.WHITE)
    }
    private val blocoHora = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; addView(hora); addView(data) }
    /** a faixa escura */
    val barra = LinearLayout(ctx).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        setBackgroundColor(FUNDO)
        addView(blocoHora, LinearLayout.LayoutParams(-2, -2))
        addView(local, LinearLayout.LayoutParams(0, -2, 1f))
        addView(marca, LinearLayout.LayoutParams(-2, -2))
    }
    /** o que vai no palco: a faixa no pé e o QR por cima dela, à direita */
    val view = FrameLayout(ctx).apply { visibility = View.GONE; clipChildren = false; addView(barra); addView(qr) }
    var cfg = RodapeCfg(); private set

    /** O QR aparece QR_MOSTRA ms a cada QR_CICLO ms (o primeiro, QR_PRIMEIRO depois de ligar). */
    var qrNaTela = false; private set
    private val alternarQr = object : Runnable {
        override fun run() {
            mostrarQr(!qrNaTela)
            handler.postDelayed(this, if (qrNaTela) QR_MOSTRA else QR_CICLO - QR_MOSTRA)
        }
    }
    fun mostrarQr(sim: Boolean) {
        qrNaTela = sim && cfg.marca
        qr.visibility = if (qrNaTela) View.VISIBLE else View.GONE
        if (largura0 > 0) arrumar(largura0, altura0)
    }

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
        val q = maxOf((h * QR).toInt(), QR_MIN)   // pelo menos 2 px por módulo: lê mesmo em TV 720p
        val pad = (h * 0.45f).toInt()
        view.layoutParams = FrameLayout.LayoutParams(-1, maxOf(h, q + 4), Gravity.BOTTOM)
        barra.layoutParams = FrameLayout.LayoutParams(-1, h, Gravity.BOTTOM)
        qr.layoutParams = FrameLayout.LayoutParams(q, q, Gravity.BOTTOM or Gravity.END).apply { rightMargin = pad / 2; bottomMargin = maxOf((h - q) / 2, 2) }
        barra.setPadding(pad, 0, if (qrNaTela) q + pad else pad, 0)
        hora.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.48f)
        data.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.30f)
        (data.layoutParams as? LinearLayout.LayoutParams)?.leftMargin = (h * 0.25f).toInt()
        local.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.40f)
        local.setPadding(pad, 0, pad, 0)
        nome.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.34f)
        site.setTextSize(TypedValue.COMPLEX_UNIT_PX, h * 0.23f)
        (site.layoutParams as? LinearLayout.LayoutParams)?.topMargin = (h * 0.04f).toInt()
        largura0 = largura; altura0 = altura
        view.requestLayout()
    }

    private var largura0 = 0; private var altura0 = 0

    fun aplicar(c: RodapeCfg) {
        cfg = c
        local.text = c.texto
        marca.visibility = if (c.marca) View.VISIBLE else View.GONE
        handler.removeCallbacks(relogio); handler.removeCallbacks(alternarQr)
        mostrarQr(false)   // o QR volta só no ciclo
        if (c.ligado) {
            view.visibility = View.VISIBLE; relogio.run()
            if (c.marca) handler.postDelayed(alternarQr, QR_PRIMEIRO)
        } else view.visibility = View.GONE
    }

    /** Textos na tela (para os testes). */
    fun textos(): List<String> = listOf(hora.text.toString(), data.text.toString(), local.text.toString())
    val marcaVisivel get() = marca.visibility == View.VISIBLE

    companion object {
        const val ALTURA = 0.055f                       // da menor dimensão da tela (fina: o vídeo do cliente é o principal)
        const val QR = 0.86f                            // lado do QR code, em alturas da faixa (cabe dentro dela)
        const val QR_MIN = 48                           // px: 23 módulos × 2 px + margem
        const val QR_PRIMEIRO = 60_000L                 // 1º QR 1 min depois de ligar
        const val QR_MOSTRA = 15_000L                   // QR na tela por 15 s…
        const val QR_CICLO = 180_000L                   // …a cada 3 min
        val FUNDO = Color.argb(140, 6, 14, 17)          // escuro, ~55% opaco
        private val BRASILIA = TimeZone.getTimeZone("America/Sao_Paulo")
        private val HORA = SimpleDateFormat("HH:mm", Locale.US).apply { timeZone = BRASILIA }
        private val DATA = SimpleDateFormat("EEE dd/MM", Locale("pt", "BR")).apply { timeZone = BRASILIA }
    }
}
