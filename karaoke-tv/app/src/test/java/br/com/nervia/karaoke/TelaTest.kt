package br.com.nervia.karaoke

import android.view.KeyEvent
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w960dp-h540dp-xhdpi")
class TelaTest {
    private fun MainActivity.aperta(c: Int) { dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, c)); dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, c)) }

    @Test fun abreAPaginaEMandaAsTeclas() {
        val a = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        val w = a.web!!
        assertEquals(MainActivity.PAGINA, shadowOf(w).lastLoadedUrl)
        assertFalse(w.settings.mediaPlaybackRequiresUserGesture); assertTrue(w.settings.domStorageEnabled)
        a.aperta(KeyEvent.KEYCODE_DPAD_DOWN)
        assertTrue(shadowOf(w).lastEvaluatedJavascript.contains("karaokeTecla('baixo')"))
        shadowOf(w).lastEvaluatedJavascriptCallback.onReceiveValue("\"ponteiro\"")
        assertTrue(a.comPonteiro)
        a.aperta(KeyEvent.KEYCODE_DPAD_LEFT); a.aperta(KeyEvent.KEYCODE_DPAD_CENTER)
        assertTrue("com o ponteiro a página não recebe as setas", shadowOf(w).lastEvaluatedJavascript.contains("baixo"))
        a.aperta(KeyEvent.KEYCODE_BACK); assertFalse(a.comPonteiro); assertFalse(a.isFinishing)
    }
    @Test fun voltarDuasVezesSai() {
        val a = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        a.aperta(KeyEvent.KEYCODE_BACK); assertFalse(a.isFinishing)
        a.aperta(KeyEvent.KEYCODE_BACK); assertTrue(a.isFinishing)
    }
    @Test fun volumeFicaComOAparelhoELinksDeForaNaoAbrem() {
        assertNull(MainActivity.nomeDaTecla(KeyEvent.KEYCODE_VOLUME_UP))
        assertTrue(MainActivity.podeAbrir("https", "nervia.com.br", "/karaoke/"))
        assertFalse(MainActivity.podeAbrir("https", "www.youtube.com", "/watch"))
        assertFalse(MainActivity.podeAbrir("https", "nervia.com.br", "/cliente/"))
        assertFalse(MainActivity.podeAbrir("http", "nervia.com.br", "/karaoke/"))
    }
}
