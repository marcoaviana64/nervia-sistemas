package br.com.nervia.karaoke

import android.app.AlertDialog
import android.view.KeyEvent
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import org.robolectric.shadows.ShadowLooper

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w960dp-h540dp-xhdpi")
class TelaTest {
    private fun MainActivity.aperta(c: Int) { dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, c)); dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, c)) }

    @Test fun abreAPaginaEMandaAsTeclas() {
        val a = Robolectric.buildActivity(MainActivity::class.java).setup().get()
        val w = a.web!!
        assertEquals(MainActivity.PAGINA + "&v=" + a.atualizador.nomeAtual(), shadowOf(w).lastLoadedUrl)
        assertFalse(w.settings.mediaPlaybackRequiresUserGesture); assertTrue(w.settings.domStorageEnabled)
        a.aperta(KeyEvent.KEYCODE_DPAD_DOWN)
        assertTrue(shadowOf(w).lastEvaluatedJavascript.contains("karaokeTecla('baixo')"))
        shadowOf(w).lastEvaluatedJavascriptCallback.onReceiveValue("\"ponteiro\"")
        assertTrue(a.comPonteiro)
        a.aperta(KeyEvent.KEYCODE_DPAD_LEFT); a.aperta(KeyEvent.KEYCODE_DPAD_CENTER)
        assertTrue("com o ponteiro a página não recebe as setas", shadowOf(w).lastEvaluatedJavascript.contains("baixo"))
        a.aperta(KeyEvent.KEYCODE_BACK); assertFalse(a.comPonteiro); assertFalse(a.isFinishing)
    }
    @Test fun avisaVersaoNova() {
        val json = java.io.File("../../site/nvkaraoke.json").readText()
        val pub = Atualizador.lerVersao(json)!!
        val a = Robolectric.buildActivity(MainActivity::class.java).setup().get(); val u = a.atualizador
        val i = a.packageManager.getPackageInfo(a.packageName, 0)
        assertEquals("o arquivo do site e o app têm de andar juntos", Atualizador.codigo(i) to u.nomeAtual(), pub.codigo to pub.nome)
        assertNull(Atualizador.lerVersao("""{"codigo":9,"apk":"https://outro.com/x.apk"}"""))
        u.responder(pub, true); assertNull("já está na mais nova", ShadowAlertDialog.getLatestAlertDialog())
        val nova = pub.copy(codigo = pub.codigo + 1, nome = "9.9", novidades = "teste")
        u.responder(nova, true)
        val d = ShadowAlertDialog.getLatestAlertDialog()
        assertTrue(shadowOf(d).title.contains("9.9")); assertTrue(shadowOf(d).message.contains("Quer atualizar?"))
        d.getButton(AlertDialog.BUTTON_NEGATIVE).performClick(); ShadowLooper.idleMainLooper(); ShadowAlertDialog.reset()
        u.responder(nova, true); assertNull("Depois = 1 dia sem perguntar", ShadowAlertDialog.getLatestAlertDialog())
        u.responder(nova, false); assertNotNull("pelo botão pergunta de novo", ShadowAlertDialog.getLatestAlertDialog())
        assertTrue(Atualizador.deveOferecer(nova, pub.codigo, true, Atualizador.DIA + 1, Atualizador.DIA))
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
