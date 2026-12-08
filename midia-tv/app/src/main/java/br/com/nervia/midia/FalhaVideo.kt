package br.com.nervia.midia

import androidx.media3.common.PlaybackException

/**
 * O que fazer quando o player não toca um vídeo (app da TV 1.13; Linum 444, 08/12/2026: os 9 vídeos da playlist marcados
 * "não toca (ERROR_CODE_TIMEOUT)", os mesmos que a Gávea toca. Um travamento do decodificador do aparelho marcava cada
 * vídeo como ruim, um atrás do outro, e a TV ficava na tela de espera até alguém reiniciar o app).
 *  - Erro do ARQUIVO (formato que o aparelho não decodifica, arquivo corrompido): pula o arquivo por [ESQUECER_MS].
 *  - Erro do APARELHO (tempo esgotado, decodificador travou, erro genérico): NÃO culpa o arquivo; recria o player e tenta
 *    de novo depois de uma pausa que cresce a cada falha seguida ([espera]).
 */
object FalhaVideo {
    const val ESQUECER_MS = 30 * 60_000L

    fun ehDoArquivo(codigo: Int): Boolean = when (codigo) {
        PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
        PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED,
        PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
        PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED,
        PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
        PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
        PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> true
        else -> false
    }

    /** Pausa antes de tentar de novo depois de [seguidas] falhas do aparelho seguidas (1 = a primeira). */
    fun espera(seguidas: Int): Long = when {
        seguidas <= 1 -> 3_000L
        seguidas == 2 -> 15_000L
        seguidas <= 4 -> 60_000L
        else -> 5 * 60_000L
    }

    /** O arquivo que falhou em [quando] ainda deve ser pulado [agora]? */
    fun pular(quando: Long?, agora: Long): Boolean = quando != null && agora - quando < ESQUECER_MS
}
