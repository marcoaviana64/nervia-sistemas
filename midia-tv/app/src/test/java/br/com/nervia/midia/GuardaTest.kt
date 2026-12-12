package br.com.nervia.midia

import org.junit.Assert.assertEquals
import org.junit.Test

class GuardaTest {
    private val m = 60_000L
    @Test fun quandoReabrir() {
        // tela apagada ou app na frente: nunca
        assertEquals(false, Guarda.precisaVoltar(false, false, 1, 0, 100 * m))
        assertEquals(false, Guarda.precisaVoltar(true, true, 1, 0, 100 * m))
        // processo novo, app nunca abriu: abre
        assertEquals(true, Guarda.precisaVoltar(true, false, 0, 0, 5))
        // TV desligada pelo controle e ligada de novo (tela acendeu depois que o app saiu): volta já
        assertEquals(true, Guarda.precisaVoltar(true, false, 10 * m, 10 * m + 5_000, 10 * m + 7_000))
        // técnico saiu do app com a tela ligada: espera 3 min
        assertEquals(false, Guarda.precisaVoltar(true, false, 10 * m, 1 * m, 12 * m))
        assertEquals(true, Guarda.precisaVoltar(true, false, 10 * m, 1 * m, 13 * m))
    }

    @Test fun naoVoltaPorCimaDaInstalacao() {
        Estado.instalandoAte = 0
        assertEquals(false, Estado.instalando(5 * m))
        Estado.instalandoAte = 5 * m + Estado.INSTALANDO_MS
        assertEquals(true, Estado.instalando(14 * m))       // 9 min depois de abrir: ainda espera o "Instalar"
        assertEquals(false, Estado.instalando(15 * m))      // 10 min: o app pode voltar
        Estado.instalandoAte = 0
    }
}
