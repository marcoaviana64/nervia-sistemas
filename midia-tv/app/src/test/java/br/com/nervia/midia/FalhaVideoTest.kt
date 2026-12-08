package br.com.nervia.midia

import androidx.media3.common.PlaybackException
import org.junit.Assert.assertEquals
import org.junit.Test

class FalhaVideoTest {
    @Test fun travamentoDoAparelhoNaoCulpaOArquivo() {
        assertEquals(false, FalhaVideo.ehDoArquivo(PlaybackException.ERROR_CODE_TIMEOUT))
        assertEquals(false, FalhaVideo.ehDoArquivo(PlaybackException.ERROR_CODE_DECODER_INIT_FAILED))
        assertEquals(false, FalhaVideo.ehDoArquivo(PlaybackException.ERROR_CODE_UNSPECIFIED))
        assertEquals(true, FalhaVideo.ehDoArquivo(PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED))
        assertEquals(true, FalhaVideo.ehDoArquivo(PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED))
    }
    @Test fun esperaCresceEFalhaEEsquecida() {
        assertEquals(3_000L, FalhaVideo.espera(1))
        assertEquals(15_000L, FalhaVideo.espera(2))
        assertEquals(60_000L, FalhaVideo.espera(4))
        assertEquals(300_000L, FalhaVideo.espera(9))
        assertEquals(false, FalhaVideo.pular(null, 1000))
        assertEquals(true, FalhaVideo.pular(0, 29 * 60_000L))
        assertEquals(false, FalhaVideo.pular(0, 31 * 60_000L))
    }
}
