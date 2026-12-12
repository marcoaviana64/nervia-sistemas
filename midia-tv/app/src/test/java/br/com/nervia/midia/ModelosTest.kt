package br.com.nervia.midia

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ModelosTest {
    private val json = """{"ok":true,"situacao":"ok","tela":"Hall","playlist":"Promo","conteudo":"abc","chave_api":"K",
      "intervalo_playlist_s":300,"intervalo_sinal_s":10,"itens":[
        {"id":"F1","nome":"01_promo.MP4","tipo":"video","md5":"d41d8cd98f00b204e9800998ecf8427e","tamanho":1000,"tempo_s":null,"url":"https://x/F1?alt=media","chave_recurso":null},
        {"id":"F2","nome":"02 cardápio.jpeg","tipo":"imagem","md5":"aa","tamanho":10,"tempo_s":12,"url":"https://x/F2?alt=media","chave_recurso":"0-rk"},
        {"id":"F3","nome":"x","tipo":"outro","md5":"","tamanho":1,"tempo_s":null,"url":"u"}]}"""

    @Test fun lePlaylistDaFuncao() {
        val p = Playlist.deJson(JSONObject(json))
        assertEquals("Hall", p.tela)
        assertEquals(listOf("F1", "F2"), p.itens.map { it.id })        // tipo desconhecido fica fora
        assertNull(p.itens[0].tempoS)
        assertEquals(12, p.itens[1].tempoS)
        assertEquals("0-rk", p.itens[1].chaveRecurso)
        assertNull(p.itens[0].chaveRecurso)
        assertEquals(60, p.intervaloSinalS)                              // mínimo de 60 s
        assertEquals(0, p.rotacao)
    }

    @Test fun rotacaoEIntervaloSemConteudo() {
        val j = JSONObject(json).put("rotacao", 90).put("intervalo_playlist_s", 30)
        val p = Playlist.deJson(j)
        assertEquals(90, p.rotacao)
        assertEquals(30, p.intervaloPlaylistS)
        assertEquals(0, Playlist.deJson(JSONObject(json).put("rotacao", 45)).rotacao)   // valor estranho = normal
    }

    @Test fun rodape() {
        assertEquals(RodapeCfg(), Playlist.deJson(JSONObject(json)).rodape)          // servidor antigo: desligado, com marca
        val r = JSONObject().put("ligado", true).put("texto", "  Linum\tIpanema ").put("marca", false)
        val p = Playlist.deJson(JSONObject(json).put("rodape", r))
        assertEquals(RodapeCfg(true, "LinumIpanema", false), p.rodape)
        // guardado no aparelho e lido de volta (vale sem internet)
        assertEquals(p.rodape, RodapeCfg.deJson(JSONObject(p.rodape.json().toString())))
        assertEquals(60, RodapeCfg.deJson(JSONObject().put("texto", "x".repeat(90))).texto.length)
    }

    @Test fun nomeNoAparelhoMudaComOConteudo() {
        val i = Playlist.deJson(JSONObject(json)).itens[0]
        assertEquals("F1_d41d8cd98f00b204e9800998ecf8427e.mp4", i.arquivo)
        assertNotEquals(i.arquivo, i.copy(md5 = "outro").arquivo)
        assertEquals("F2_aa.jpeg", Playlist.deJson(JSONObject(json)).itens[1].arquivo)
    }

    @Test fun creditosDeDias() {
        val semCampos = Playlist.deJson(JSONObject(json))               // função antiga: sem pausa e sem limite
        assertEquals(false, semCampos.pausada)
        assertNull(semCampos.liberadaAte)
        val p = Playlist.deJson(JSONObject(json).put("pausada", true).put("liberada_ate", "2026-11-22"))
        assertEquals(true, p.pausada)
        assertEquals("2026-11-22", p.liberadaAte)
        assertNull(Playlist.deJson(JSONObject(json).put("liberada_ate", JSONObject.NULL)).liberadaAte)   // isenta
        assertNull(Playlist.deJson(JSONObject(json).put("liberada_ate", "lixo")).liberadaAte)
        assertEquals(false, Creditos.vencida(null, "2030-01-01"))
        assertEquals(false, Creditos.vencida("2026-11-22", "2026-11-22"))   // o último dia ainda passa
        assertEquals(true, Creditos.vencida("2026-11-22", "2026-11-23"))
        // 23/11 às 02:30 UTC ainda é 22/11 em Brasília
        assertEquals("2026-11-22", Creditos.hoje(java.util.Date(java.util.Date.UTC(126, 10, 23, 2, 30, 0))))
    }

    @Test fun atualizacaoPedidaPeloPainel() {
        assertNull(Playlist.deJson(JSONObject(json)).atualizar)                              // função antiga: nada
        val sha = "a".repeat(64)
        val p = Playlist.deJson(JSONObject(json).put("atualizar", JSONObject().put("codigo", 12).put("nome", "1.11")
            .put("sha256", sha.uppercase()).put("url", "https://nervia.com.br/tv.apk"))).atualizar!!
        assertEquals(12, p.codigo); assertEquals("1.11", p.nome); assertEquals(sha, p.sha256)
        assertNull(PedidoApp.deJson(JSONObject().put("codigo", 12).put("sha256", "x").put("url", "https://a")))   // sha inválido
        assertNull(PedidoApp.deJson(JSONObject().put("codigo", 12).put("sha256", sha).put("url", "http://a")))    // sem https
        assertEquals(true, Atualizador.precisa(12, 11)); assertEquals(false, Atualizador.precisa(11, 11))
        val f = java.io.File.createTempFile("sha", ".bin").apply { writeText("abc") }
        assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Atualizador.sha256(f))
        f.delete()
    }
}
