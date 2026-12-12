package br.com.nervia.midia

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/** Rodapé por cima de uma "imagem" de teste, deitado e em pé; grava app/build/faixa-*.png para olhar antes de instalar. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "xhdpi")
class FaixaTest {
    private fun desenhar(w: Int, h: Int, nome: String, cfg: RodapeCfg, fundo: Int = Color.rgb(200, 120, 160), comQr: Boolean = false): Faixa {
        val ctx = ApplicationProvider.getApplicationContext<android.content.Context>()
        val palco = FrameLayout(ctx).apply { setBackgroundColor(fundo) }
        val f = Faixa(ctx, Handler(Looper.getMainLooper()))
        palco.addView(f.view)
        f.arrumar(w, h); f.aplicar(cfg); if (comQr) f.mostrarQr(true)
        palco.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY))
        palco.layout(0, 0, w, h)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        palco.draw(Canvas(bmp))
        File("build").mkdirs()
        File("build/$nome.png").outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        return f
    }

    @Test fun deitada() {
        val f = desenhar(1920, 1080, "faixa-deitada", RodapeCfg(true, "Linum Ipanema · Roupas de Linho", true))
        assertEquals(View.VISIBLE, f.view.visibility)
        assertEquals(1080, f.view.bottom)                                   // no pé da tela
        assertEquals((1080 * Faixa.ALTURA).toInt(), f.barra.height)         // fina
        assertTrue(f.textos()[0].matches(Regex("\\d{2}:\\d{2}")))
        assertEquals("Linum Ipanema · Roupas de Linho", f.textos()[2])
        assertTrue(f.marcaVisivel)
        assertFalse(f.qrNaTela)                                             // o QR só aparece de vez em quando
    }

    @Test fun deitadaComQr() {
        val f = desenhar(1920, 1080, "faixa-deitada-qr", RodapeCfg(true, "Linum Ipanema · Roupas de Linho", true), comQr = true)
        assertTrue(f.qrNaTela)
    }

    @Test fun emPeSemMarca() {
        val f = desenhar(1080, 1920, "faixa-em-pe", RodapeCfg(true, "Multicenter Itaipu", false))
        assertEquals(1920, f.view.bottom)
        assertEquals((1080 * Faixa.ALTURA).toInt(), f.barra.height)         // mesma altura deitada ou em pé
        assertFalse(f.marcaVisivel)
    }

    @Test fun emPeComQr() {
        val f = desenhar(1080, 1920, "faixa-em-pe-qr", RodapeCfg(true, "LINUM - ROUPAS DE LINHO", true), comQr = true)
        assertTrue(f.marcaVisivel)
    }

    @Test fun semMarcaNaoMostraQr() {
        val f = desenhar(1920, 1080, "faixa-sem-marca-qr", RodapeCfg(true, "x", false), comQr = true)
        assertFalse(f.qrNaTela)
    }

    @Test fun tvPequena() { desenhar(1280, 720, "faixa-720", RodapeCfg(true, "LINUM - ROUPAS DE LINHO", true), comQr = true) }

    /** Só a faixa, com fundo transparente: para montar a prévia sobre uma foto de verdade. */
    @Test fun transparente() {
        desenhar(1080, 1920, "faixa-transparente-em-pe", RodapeCfg(true, "Linum Ipanema · Roupas de Linho", true), Color.TRANSPARENT)
    }

    @Test fun desligada() {
        val f = desenhar(1920, 1080, "faixa-desligada", RodapeCfg(false, "x", true))
        assertEquals(View.GONE, f.view.visibility)
    }
}
