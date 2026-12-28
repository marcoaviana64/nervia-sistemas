package app.iptv.player

import android.app.AlertDialog
import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.addCallback
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.recyclerview.widget.GridLayoutManager
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * NVPlayer Lite — a tela de TOQUE para celular (pedido do Marco em 27/11/2026: "faça um app lite para celular", a partir
 * do Smarters Player Lite). Reaproveita todo o motor do NVPlayer da TV ([Repositorio], [Xtream], [M3u], [Rede],
 * [Licenca], [Telemetria], [Estilo], [Logos]) e troca a navegação por controle da TV por uma navegação por toque, com
 * tela inicial de blocos (TV ao vivo / Filmes / Séries), listas roláveis e player em tela cheia.
 *
 * Fase 1: login (Xtream / M3U), início, TV ao vivo (categorias + favoritos + busca), Filmes e Séries (grade de pôster,
 * ficha da série com temporadas), busca geral, Ajustes (tema, controle dos pais, trocar lista, licença, rede) e player.
 * Mantém a licença e o resumo de uso (nv_sinal) do app da TV: aparece no painel e respeita a cobrança igual.
 */
@UnstableApi
class CelularActivity : ComponentActivity() {

    private val repo by lazy { Repositorio(this) }
    private val io = Executors.newSingleThreadExecutor()
    private val h = Handler(Looper.getMainLooper())
    private val telemetria by lazy { Telemetria(this, Telemetria.destino ?: BuildConfig.SUPABASE_URL, BuildConfig.SUPABASE_CHAVE) }
    private val prefsLic by lazy { getSharedPreferences("licenca", Context.MODE_PRIVATE) }

    private lateinit var raiz: FrameLayout
    private lateinit var conteudo: FrameLayout
    private lateinit var player: ExoPlayer
    private lateinit var videoFundo: FrameLayout
    private lateinit var videoBox: AspectRatioFrameLayout
    private lateinit var videoSurface: SurfaceView
    private lateinit var diag: TextView
    private var playerAberto = false

    private var cat: Catalogo? = null
    private val porTipo = HashMap<Tipo, List<Item>>()
    private var atual: Item? = null
    private var inicioAtual = 0L

    /** Controle dos pais: os canais/filmes adultos ficam escondidos até o usuário liberar (com a senha) na sessão. */
    private var liberado = false

    private val backstack = ArrayList<() -> Unit>()
    private var renderAtual: (() -> Unit)? = null
    private var txtCarregando: TextView? = null

    // ---------------------------------------------------------------- ciclo de vida

    override fun onCreate(estado: Bundle?) {
        super.onCreate(estado)
        Estilo.aplicar(repo.tema)
        Licenca.carregar(prefsLic)

        raiz = FrameLayout(this).apply { background = Estilo.fundoTela() }
        conteudo = FrameLayout(this)
        raiz.addView(conteudo, mp())

        // setEnableDecoderFallback: se o 1º decodificador de vídeo falha ao iniciar, o ExoPlayer tenta outro
        // (em vez de ficar só no áudio). Causa comum de "som sem imagem" em alguns celulares.
        val renderers = DefaultRenderersFactory(this).setEnableDecoderFallback(true)
        player = ExoPlayer.Builder(this, renderers).build().apply { addListener(ouvinte) }
        // 1.5: superfície de vídeo gerenciada À MÃO (SurfaceView + holder → player.setVideoSurface), em vez de deixar
        // o PlayerView cuidar disso. No Galaxy do Marco o PlayerView (SurfaceView e TextureView) tocava o áudio mas
        // nunca entregava a superfície ao decodificador (vídeo H.264 suportado, sem tamanho nem 1º quadro = tela preta).
        videoFundo = FrameLayout(this).apply { setBackgroundColor(Color.BLACK); visibility = View.GONE }
        videoBox = AspectRatioFrameLayout(this).apply { setResizeMode(AspectRatioFrameLayout.RESIZE_MODE_FIT) }
        videoSurface = SurfaceView(this)
        videoSurface.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(h: SurfaceHolder) { player.setVideoSurface(h.surface) }
            override fun surfaceChanged(h: SurfaceHolder, f: Int, w: Int, ht: Int) {}
            override fun surfaceDestroyed(h: SurfaceHolder) { player.setVideoSurface(null) }
        })
        videoBox.addView(videoSurface, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        videoFundo.addView(videoBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER))
        videoFundo.setOnClickListener { player.playWhenReady = !player.playWhenReady }  // tocar/pausar no toque
        raiz.addView(videoFundo, mp())
        diag = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 11f; setPadding(dp(8), dp(6), dp(8), dp(6))
            setBackgroundColor(Color.argb(170, 0, 0, 0)); visibility = View.GONE
        }
        raiz.addView(diag, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.TOP or Gravity.START; topMargin = dp(8); leftMargin = dp(8)
        })
        setContentView(raiz)

        onBackPressedDispatcher.addCallback(this) {
            when {
                playerAberto -> fecharPlayer()
                backstack.isNotEmpty() -> { renderAtual = backstack.removeAt(backstack.size - 1); renderAtual?.invoke() }
                else -> finish()
            }
        }

        if (repo.configurado()) { mostrar({ telaCarregando("Abrindo a lista…") }, raiz = true); carregar(baixar = repo.copiaVelha()) }
        else { io.execute { repo.atualizarDoSite() }; mostrar(::telaLogin, raiz = true) }
    }

    override fun onStart() { super.onStart(); if (cat != null) enviarUso(); h.post(tick) }
    override fun onStop() { super.onStop(); h.removeCallbacks(tick); salvarPosicaoAtual(); telemetria.guardar(); val i = infoUso(); io.execute { telemetria.enviar(i) } }
    override fun onDestroy() { super.onDestroy(); player.release() }

    /** A cada 2 s: soma o tempo assistido e, de tempos em tempos, manda o resumo (igual ao app da TV). */
    private val tick = object : Runnable {
        override fun run() {
            val c = atual
            if (c != null && playerAberto && player.isPlaying) telemetria.tocando(c.tipo, c.nome, c.grupo, 2)
            if (player.isPlaying && atual?.tipo != Tipo.AO_VIVO) salvarPosicaoAtual()
            if (cat != null && telemetria.hora(forcar = false)) enviarUso()
            h.postDelayed(this, 2000)
        }
    }

    private fun enviarUso() { val i = infoUso(); io.execute { telemetria.enviar(i); h.post { atualizarAvisoLicenca() } } }

    // ---------------------------------------------------------------- carregar a lista

    private fun carregar(baixar: Boolean) {
        io.execute {
            try {
                val c = repo.carregar(baixar) { p -> h.post { txtCarregando?.text = p } }
                h.post { aplicar(c); mostrar(::telaInicio, raiz = true) }
            } catch (e: Exception) {
                h.post { telaErro(e.message ?: "Erro ao carregar") }
            }
        }
    }

    private fun aplicar(c: Catalogo) {
        cat = c
        porTipo[Tipo.AO_VIVO] = c.itens.filter { it.tipo == Tipo.AO_VIVO }
        porTipo[Tipo.FILME] = c.itens.filter { it.tipo == Tipo.FILME }
        porTipo[Tipo.SERIE] = c.itens.filter { it.tipo == Tipo.SERIE }
    }

    /** Itens de um tipo já com o controle dos pais aplicado. */
    private fun visiveis(t: Tipo): List<Item> {
        val l = porTipo[t].orEmpty()
        return if (liberado || repo.pin == null) l else l.filter { !it.adulto && !RX_ADULTO.containsMatchIn(it.grupo) }
    }

    // ---------------------------------------------------------------- navegação entre telas

    private fun mostrar(render: () -> Unit, raiz: Boolean = false) {
        if (raiz) backstack.clear() else renderAtual?.let { backstack.add(it) }
        renderAtual = render
        render()
    }

    /** Igual a mostrar(render), mas com lambda — para `abrir { ... }`. */
    private fun abrir(render: () -> Unit) = mostrar(render)

    private fun por(v: View) { conteudo.removeAllViews(); conteudo.addView(v, mp()) }

    // ---------------------------------------------------------------- telas

    private fun telaCarregando(msg: String) {
        val t = TextView(this).apply { text = msg; setTextColor(Estilo.TEXTO); textSize = 16f; gravity = Gravity.CENTER }
        txtCarregando = t
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; addView(t) }
        por(box)
    }

    private fun telaErro(msg: String) {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; setPadding(dp(28), dp(28), dp(28), dp(28))
            addView(TextView(this@CelularActivity).apply { text = "Não foi possível abrir"; setTextColor(Estilo.TEXTO); textSize = 19f; typeface = Estilo.MEDIO })
            addView(TextView(this@CelularActivity).apply { text = msg; setTextColor(Estilo.TEXTO_2); textSize = 14f; gravity = Gravity.CENTER; setPadding(0, dp(10), 0, dp(20)) })
            addView(botao("Tentar de novo") { mostrar({ telaCarregando("Abrindo a lista…") }); carregar(true) })
            if (cat != null) addView(botao("Voltar") { mostrar(::telaInicio, raiz = true) }.also { (it.layoutParams as? LinearLayout.LayoutParams)?.topMargin = dp(10) })
            addView(botao("Trocar lista") { mostrar(::telaLogin, raiz = true) }.also { (it.layoutParams as? LinearLayout.LayoutParams)?.topMargin = dp(10) })
        }
        por(box)
    }

    // ---- login ----
    private fun telaLogin() {
        val raizSV = ScrollView(this)
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(40), dp(24), dp(40))
            gravity = Gravity.CENTER_HORIZONTAL
        }
        raizSV.addView(col, mp())

        col.addView(TextView(this).apply { text = "NVPlayer Lite"; setTextColor(Estilo.AZUL_CLARO); textSize = 30f; typeface = Estilo.NEGRITO })
        col.addView(TextView(this).apply { text = "Entre com o seu provedor de IPTV"; setTextColor(Estilo.TEXTO_2); textSize = 14f; setPadding(0, dp(6), 0, dp(22)) })

        var modo = if (repo.tipoFonte == "m3u") "m3u" else "xtream"
        val abaX = TextView(this); val abaM = TextView(this)
        val formX = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val formM = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        fun pintarAbas() {
            Estilo.pintarAba(abaX, false, modo == "xtream"); Estilo.pintarAba(abaM, false, modo == "m3u")
            abaX.text = "Login (Xtream)"; abaM.text = "Link M3U"
            formX.visibility = if (modo == "xtream") View.VISIBLE else View.GONE
            formM.visibility = if (modo == "m3u") View.VISIBLE else View.GONE
        }
        val abas = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(abaX.apply { textSize = 14f; setPadding(dp(16), dp(10), dp(16), dp(10)); setOnClickListener { modo = "xtream"; pintarAbas() } })
            addView(View(this@CelularActivity), LinearLayout.LayoutParams(dp(10), 1))
            addView(abaM.apply { textSize = 14f; setPadding(dp(16), dp(10), dp(16), dp(10)); setOnClickListener { modo = "m3u"; pintarAbas() } })
        }
        col.addView(abas, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })

        val servidor = campo("Servidor (ex.: http://servidor:porta)", repo.servidor ?: repo.servidorPadrao, InputType.TYPE_TEXT_VARIATION_URI)
        val usuario = campo("Usuário", repo.usuario ?: "", InputType.TYPE_CLASS_TEXT)
        val senha = campo("Senha", repo.senha ?: "", InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD)
        formX.addView(servidor); formX.addView(usuario); formX.addView(senha)

        val m3u = campo("Link da lista M3U (http://…)", repo.urlLista ?: "", InputType.TYPE_TEXT_VARIATION_URI)
        val epg = campo("Link do guia (EPG, opcional)", repo.epgUrl ?: "", InputType.TYPE_TEXT_VARIATION_URI)
        formM.addView(m3u); formM.addView(epg)

        col.addView(formX); col.addView(formM)
        pintarAbas()

        col.addView(botao("Entrar") {
            if (modo == "xtream") {
                val s = servidor.text.toString().trim(); val u = usuario.text.toString().trim(); val p = senha.text.toString().trim()
                // Link "get.php?username=…": também serve como login Xtream.
                val link = Xtream.deLink(s)
                if (link != null) repo.salvarXtream(link.first, link.second, link.third)
                else if (s.isBlank() || u.isBlank() || p.isBlank()) { aviso("Preencha servidor, usuário e senha."); return@botao }
                else repo.salvarXtream(s, u, p)
            } else {
                val l = m3u.text.toString().trim()
                if (l.isBlank()) { aviso("Informe o link da lista M3U."); return@botao }
                Xtream.deLink(l)?.let { repo.salvarXtream(it.first, it.second, it.third) } ?: repo.salvarM3u(l, epg.text.toString())
            }
            mostrar({ telaCarregando("Entrando…") }, raiz = true); carregar(true)
        }.also { (it.layoutParams as? LinearLayout.LayoutParams)?.topMargin = dp(22) })

        por(raizSV)
    }

    // ---- início (blocos) ----
    private fun telaInicio() {
        val sv = ScrollView(this)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(18), dp(22), dp(18), dp(28)) }
        sv.addView(col, mp())

        // topo: marca + relógio
        val topo = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        topo.addView(TextView(this).apply { text = "NVPlayer"; setTextColor(Estilo.AZUL_CLARO); textSize = 24f; typeface = Estilo.NEGRITO })
        topo.addView(TextView(this).apply { text = "Lite"; setTextColor(Estilo.TEXTO_2); textSize = 14f; setPadding(dp(6), dp(8), 0, 0) })
        topo.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
        topo.addView(TextView(this).apply { text = relogio(); setTextColor(Estilo.TEXTO_2); textSize = 13f; gravity = Gravity.END })
        col.addView(topo, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(18) })

        // três blocos LIVE / FILMES / SÉRIES
        val linha = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        linha.addView(bloco("TV ao vivo", "▶", Color.rgb(0x2E, 0xB8, 0x72), Color.rgb(0x2F, 0x7C, 0xF6), visiveis(Tipo.AO_VIVO).size, "canais") { mostrar(::telaVivo) })
        linha.addView(espaco())
        linha.addView(bloco("Filmes", "🎬", Color.rgb(0xF5, 0x4E, 0x4E), Color.rgb(0xF5, 0x9E, 0x0B), visiveis(Tipo.FILME).size, "filmes") { abrir { telaGrade(Tipo.FILME) } })
        linha.addView(espaco())
        linha.addView(bloco("Séries", "📺", Color.rgb(0x8B, 0x5C, 0xF6), Color.rgb(0x2F, 0x7C, 0xF6), visiveis(Tipo.SERIE).size, "séries") { abrir { telaGrade(Tipo.SERIE) } })
        col.addView(linha, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(150)))

        // continuar assistindo
        val recentes = recentesItens()
        if (recentes.isNotEmpty()) {
            col.addView(titulo("Continuar assistindo"))
            col.addView(faixa(recentes))
        }

        // ações: buscar / ajustes
        val acoes = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(22), 0, 0) }
        acoes.addView(botaoLargo("🔍  Buscar") { mostrar(::telaBusca) })
        acoes.addView(espaco())
        acoes.addView(botaoLargo("⚙  Ajustes") { mostrar(::telaAjustes) })
        col.addView(acoes, lp())

        // rodapé: validade e usuário
        val c = cat?.conta
        val rod = StringBuilder()
        c?.validade?.let { rod.append("Validade: ${dataBr(it)}") }
        repo.usuario?.let { if (rod.isNotEmpty()) rod.append("    ·    "); rod.append("Lista: $it") }
        if (rod.isNotEmpty()) col.addView(TextView(this).apply { text = rod.toString(); setTextColor(Estilo.TEXTO_3); textSize = 12f; setPadding(0, dp(24), 0, 0) })

        por(sv)
        atualizarAvisoLicenca()
    }

    // ---- TV ao vivo ----
    private fun telaVivo() {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(barraTopo("TV ao vivo"))

        val itens = visiveis(Tipo.AO_VIVO)
        val favoritos = { itens.filter { repo.chave(it) in repo.favoritos } }
        val grupos = itens.map { it.grupo }.distinct().sorted()
        data class Cat(val nome: String, val n: Int, val filtro: () -> List<Item>)
        val cats = ArrayList<Cat>()
        cats += Cat("TODOS", itens.size) { itens }
        cats += Cat("FAVORITOS", favoritos().size) { favoritos() }
        grupos.forEach { g -> cats += Cat(g, itens.count { it.grupo == g }) { itens.filter { it.grupo == g } } }

        val busca = EditText(this).apply {
            hint = "Buscar canal"; setHintTextColor(Estilo.TEXTO_3); setTextColor(Estilo.TEXTO); textSize = 15f
            setSingleLine(); inputType = InputType.TYPE_CLASS_TEXT; Estilo.campo(this)
        }

        val listaCanais = RecyclerView(this).apply { layoutManager = LinearLayoutManager(this@CelularActivity) }
        val adCanais = AdCanais()
        listaCanais.adapter = adCanais
        var filtroAtual: () -> List<Item> = cats.first().filtro

        fun aplicarCanais() {
            val termo = semAcento(busca.text.toString())
            adCanais.dados = filtroAtual().let { if (termo.isBlank()) it else it.filter { i -> termo in i.chave } }
            adCanais.notifyDataSetChanged()
        }
        busca.addTextChangedListener(simples { aplicarCanais() })

        val listaCats = RecyclerView(this).apply { layoutManager = LinearLayoutManager(this@CelularActivity) }
        var selCat = 0
        val adCats = object : RecyclerView.Adapter<VH>() {
            override fun onCreateViewHolder(parent: ViewGroup, t: Int): VH {
                val tv = TextView(parent.context).apply {
                    textSize = 14f; setPadding(dp(14), dp(13), dp(12), dp(13)); maxLines = 2
                    layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                }
                return VH(tv)
            }
            override fun getItemCount() = cats.size
            override fun onBindViewHolder(vh: VH, pos: Int) {
                val c = cats[pos]; val tv = vh.itemView as TextView
                tv.text = "${c.nome}   ${c.n}"
                tv.setTextColor(if (pos == selCat) Color.WHITE else Estilo.TEXTO_2)
                Estilo.pintar(tv, false, pos == selCat, 10f)
                tv.setOnClickListener { val a = selCat; selCat = pos; notifyItemChanged(a); notifyItemChanged(pos); filtroAtual = c.filtro; aplicarCanais() }
            }
        }
        listaCats.adapter = adCats
        aplicarCanais()

        // layout: coluna de categorias (esquerda) + canais (direita). Cabe em pé e deitado.
        val corpo = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        corpo.addView(listaCats, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 0.36f))
        val dir = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(10), 0, 0, 0) }
        dir.addView(busca, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(8); topMargin = dp(4) })
        dir.addView(listaCanais, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        corpo.addView(dir, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 0.64f))
        col.addView(corpo, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        (corpo.layoutParams as LinearLayout.LayoutParams).let { it.leftMargin = dp(12); it.rightMargin = dp(12); it.bottomMargin = dp(12) }

        por(col)
    }

    private inner class AdCanais : RecyclerView.Adapter<VH>() {
        var dados: List<Item> = emptyList()
        override fun onCreateViewHolder(parent: ViewGroup, t: Int): VH {
            val row = LinearLayout(parent.context).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), dp(8), dp(8), dp(8))
                layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(6) }
            }
            val logo = ImageView(parent.context).apply { scaleType = ImageView.ScaleType.FIT_CENTER }
            row.addView(logo, LinearLayout.LayoutParams(dp(46), dp(46)))
            val nome = TextView(parent.context).apply { setTextColor(Estilo.TEXTO); textSize = 15f; typeface = Estilo.MEDIO; maxLines = 2 }
            row.addView(nome, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(12); rightMargin = dp(8) })
            val fav = ImageView(parent.context).apply { setColorFilter(Estilo.VERMELHO) }
            row.addView(fav, LinearLayout.LayoutParams(dp(30), dp(30)))
            return VH(row)
        }
        override fun getItemCount() = dados.size
        override fun onBindViewHolder(vh: VH, pos: Int) {
            val i = dados[pos]; val row = vh.itemView as LinearLayout
            val logo = row.getChildAt(0) as ImageView; val nome = row.getChildAt(1) as TextView; val fav = row.getChildAt(2) as ImageView
            Logos.mostrar(logo, i.logo, 96)
            nome.text = i.nome
            val favoritado = repo.chave(i) in repo.favoritos
            fav.setImageResource(if (favoritado) android.R.drawable.btn_star_big_on else android.R.drawable.btn_star_big_off)
            fav.setColorFilter(if (favoritado) Estilo.VERMELHO else Estilo.TEXTO_3)
            Estilo.pintar(row, false, false, 12f)
            row.setOnClickListener { tocar(i) }
            fav.setOnClickListener { repo.alternarFavorito(i); notifyItemChanged(pos) }
        }
    }

    // ---- Filmes / Séries (grade de pôster) ----
    private fun telaGrade(tipo: Tipo) {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(barraTopo(if (tipo == Tipo.FILME) "Filmes" else "Séries"))

        val todos = visiveis(tipo)
        val grupos = listOf("Todos") + todos.map { it.grupo }.distinct().sorted()
        var grupo = "Todos"

        val busca = EditText(this).apply {
            hint = if (tipo == Tipo.FILME) "Buscar filme" else "Buscar série"; setHintTextColor(Estilo.TEXTO_3)
            setTextColor(Estilo.TEXTO); textSize = 15f; setSingleLine(); inputType = InputType.TYPE_CLASS_TEXT; Estilo.campo(this)
        }

        val span = (larguraDp() / 110).coerceIn(3, 6)
        val grade = RecyclerView(this).apply { layoutManager = GridLayoutManager(this@CelularActivity, span) }
        val adGrade = AdGrade(tipo, span)
        grade.adapter = adGrade
        fun aplicar() {
            val termo = semAcento(busca.text.toString())
            adGrade.dados = todos.filter { (grupo == "Todos" || it.grupo == grupo) && (termo.isBlank() || termo in it.chave) }
            adGrade.notifyDataSetChanged()
        }
        busca.addTextChangedListener(simples { aplicar() })

        // pílulas de grupo (roláveis)
        val pills = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        grupos.take(40).forEach { g ->
            val p = TextView(this).apply { text = g; textSize = 13f; setPadding(dp(14), dp(8), dp(14), dp(8)) }
            Estilo.pintarAba(p, false, g == grupo)
            p.setOnClickListener { grupo = g; pills.children().forEach { c -> (c as? TextView)?.let { Estilo.pintarAba(it, false, it.text.toString() == grupo) } }; aplicar() }
            pills.addView(p, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
        }
        val pillsSV = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(pills) }

        col.addView(busca, lp().apply { leftMargin = dp(12); rightMargin = dp(12); topMargin = dp(4); bottomMargin = dp(8) })
        col.addView(pillsSV, lp().apply { leftMargin = dp(12); rightMargin = dp(12); bottomMargin = dp(8) })
        col.addView(grade, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { leftMargin = dp(8); rightMargin = dp(8) })
        aplicar()
        por(col)
    }

    private inner class AdGrade(val tipo: Tipo, val span: Int) : RecyclerView.Adapter<VH>() {
        var dados: List<Item> = emptyList()
        private val cell = (larguraPx() - dp(16)) / span
        override fun onCreateViewHolder(parent: ViewGroup, t: Int): VH {
            val card = LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(4), dp(4), dp(4), dp(4))
                layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            }
            val img = ImageView(parent.context).apply { scaleType = ImageView.ScaleType.CENTER_CROP; setBackgroundColor(Estilo.CARTAO); Estilo.arredondar(this, 12f) }
            card.addView(img, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, (cell * 1.45f).toInt()))
            val nome = TextView(parent.context).apply { setTextColor(Estilo.TEXTO); textSize = 12f; maxLines = 2; setPadding(dp(2), dp(6), dp(2), 0); typeface = Estilo.MEDIO }
            card.addView(nome)
            val sub = TextView(parent.context).apply { setTextColor(Estilo.TEXTO_3); textSize = 11f; setPadding(dp(2), 0, dp(2), dp(4)) }
            card.addView(sub)
            return VH(card)
        }
        override fun getItemCount() = dados.size
        override fun onBindViewHolder(vh: VH, pos: Int) {
            val i = dados[pos]; val card = vh.itemView as LinearLayout
            Logos.mostrar(card.getChildAt(0) as ImageView, i.logo, cell)
            (card.getChildAt(1) as TextView).text = i.nome
            (card.getChildAt(2) as TextView).text = listOfNotNull(i.ano, i.nota?.let { "★ $it" }).joinToString("  ")
            card.setOnClickListener { if (tipo == Tipo.SERIE) abrirSerie(i) else tocar(i, repo.posicao(i.url)?.first ?: 0) }
        }
    }

    // ---- ficha da série ----
    private fun abrirSerie(serie: Item) {
        abrir {
            val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            col.addView(barraTopo(serie.nome))
            val carregando = TextView(this).apply { text = "Carregando temporadas…"; setTextColor(Estilo.TEXTO_2); textSize = 15f; setPadding(dp(16), dp(20), dp(16), dp(16)) }
            col.addView(carregando)
            por(col)
            val id = serie.id ?: return@abrir
            io.execute {
                val ficha = try { repo.xtream?.serie(id) } catch (_: Exception) { null }
                h.post { if (ficha == null) { carregando.text = "Não foi possível carregar os episódios." } else montarSerie(serie, ficha) }
            }
        }
    }

    private fun montarSerie(serie: Item, ficha: FichaSerie) {
        val sv = ScrollView(this)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(14), 0, dp(14), dp(20)) }
        sv.addView(col, mp())

        val capa = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER_CROP; Estilo.arredondar(this, 12f); setBackgroundColor(Estilo.CARTAO) }
        Logos.mostrar(capa, ficha.capa ?: serie.logo, 400)
        col.addView(capa, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(170)).apply { topMargin = dp(8) })
        col.addView(TextView(this).apply { text = serie.nome; setTextColor(Estilo.TEXTO); textSize = 20f; typeface = Estilo.NEGRITO; setPadding(0, dp(10), 0, 0) })
        col.addView(TextView(this).apply {
            text = listOfNotNull(ficha.ano, ficha.nota?.let { "★ $it" }, ficha.genero).joinToString("  ·  ")
            setTextColor(Estilo.TEXTO_2); textSize = 13f
        })
        ficha.sinopse?.let { col.addView(TextView(this).apply { text = it; setTextColor(Estilo.TEXTO_2); textSize = 13f; setPadding(0, dp(8), 0, dp(8)) }) }

        val temporadas = ficha.episodios.keys.sorted()
        if (temporadas.isEmpty()) { col.addView(TextView(this).apply { text = "Sem episódios."; setTextColor(Estilo.TEXTO_3); textSize = 14f }); por(sv); return }
        var tempAtual = temporadas.first()

        val eps = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        fun montarEps() {
            eps.removeAllViews()
            ficha.episodios[tempAtual].orEmpty().forEach { ep ->
                val row = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(10), dp(11), dp(10), dp(11))
                }
                Estilo.pintar(row, false, false, 10f)
                row.addView(TextView(this@CelularActivity).apply { text = ep.numero.toString(); setTextColor(Estilo.AZUL_CLARO); textSize = 15f; typeface = Estilo.NEGRITO; width = dp(34) })
                row.addView(TextView(this@CelularActivity).apply { text = ep.titulo; setTextColor(Estilo.TEXTO); textSize = 14f; maxLines = 2 }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                row.setOnClickListener {
                    repo.marcarSerie(serie.id ?: "", tempAtual, ep.url)
                    val novo = Item(Tipo.SERIE, "${serie.nome} — T${tempAtual} E${ep.numero}", ep.url, serie.grupo, id = ep.id, pai = serie.id)
                    tocar(novo, repo.posicao(ep.url)?.first ?: 0)
                }
                eps.addView(row, lp().apply { bottomMargin = dp(6) })
            }
        }
        if (temporadas.size > 1) {
            val pills = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            temporadas.forEach { t ->
                val p = TextView(this).apply { text = "T$t"; textSize = 13f; setPadding(dp(14), dp(8), dp(14), dp(8)) }
                Estilo.pintarAba(p, false, t == tempAtual)
                p.setOnClickListener { tempAtual = t; pills.children().forEach { c -> (c as? TextView)?.let { Estilo.pintarAba(it, false, it.text.toString() == "T$tempAtual") } }; montarEps() }
                pills.addView(p, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
            }
            col.addView(HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(pills) }, lp().apply { topMargin = dp(6); bottomMargin = dp(8) })
        }
        col.addView(eps, lp())
        montarEps()
        por(sv)
    }

    // ---- busca geral ----
    private fun telaBusca() {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        col.addView(barraTopo("Buscar"))
        val busca = EditText(this).apply {
            hint = "Buscar em canais, filmes e séries"; setHintTextColor(Estilo.TEXTO_3); setTextColor(Estilo.TEXTO); textSize = 16f
            setSingleLine(); inputType = InputType.TYPE_CLASS_TEXT; Estilo.campo(this)
        }
        col.addView(busca, lp().apply { leftMargin = dp(12); rightMargin = dp(12); topMargin = dp(4); bottomMargin = dp(8) })

        val lista = RecyclerView(this).apply { layoutManager = LinearLayoutManager(this@CelularActivity) }
        val ad = AdResultados()
        lista.adapter = ad
        val tudo = visiveis(Tipo.AO_VIVO) + visiveis(Tipo.FILME) + visiveis(Tipo.SERIE)
        busca.addTextChangedListener(simples {
            val termo = semAcento(busca.text.toString())
            ad.dados = if (termo.length < 2) emptyList() else tudo.filter { termo in it.chave }.take(300)
            ad.notifyDataSetChanged()
        })
        col.addView(lista, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { leftMargin = dp(12); rightMargin = dp(12) })
        por(col)
        busca.requestFocus()
    }

    private inner class AdResultados : RecyclerView.Adapter<VH>() {
        var dados: List<Item> = emptyList()
        override fun onCreateViewHolder(parent: ViewGroup, t: Int): VH {
            val row = LinearLayout(parent.context).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(8), dp(9), dp(8), dp(9))
                layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(6) }
            }
            row.addView(ImageView(parent.context).apply { scaleType = ImageView.ScaleType.FIT_CENTER }, LinearLayout.LayoutParams(dp(42), dp(42)))
            val tx = LinearLayout(parent.context).apply { orientation = LinearLayout.VERTICAL }
            tx.addView(TextView(parent.context).apply { setTextColor(Estilo.TEXTO); textSize = 15f; typeface = Estilo.MEDIO; maxLines = 1 })
            tx.addView(TextView(parent.context).apply { setTextColor(Estilo.TEXTO_3); textSize = 12f; maxLines = 1 })
            row.addView(tx, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { leftMargin = dp(12) })
            return VH(row)
        }
        override fun getItemCount() = dados.size
        override fun onBindViewHolder(vh: VH, pos: Int) {
            val i = dados[pos]; val row = vh.itemView as LinearLayout
            Logos.mostrar(row.getChildAt(0) as ImageView, i.logo, 96)
            val tx = row.getChildAt(1) as LinearLayout
            (tx.getChildAt(0) as TextView).text = i.nome
            (tx.getChildAt(1) as TextView).text = when (i.tipo) { Tipo.AO_VIVO -> "Canal · ${i.grupo}"; Tipo.FILME -> "Filme · ${i.grupo}"; Tipo.SERIE -> "Série · ${i.grupo}" }
            Estilo.pintar(row, false, false, 12f)
            row.setOnClickListener { if (i.tipo == Tipo.SERIE) abrirSerie(i) else tocar(i, repo.posicao(i.url)?.first ?: 0) }
        }
    }

    // ---- Ajustes ----
    private fun telaAjustes() {
        val sv = ScrollView(this)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        sv.addView(col, mp())
        col.addView(barraTopo("Ajustes"))
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(6), dp(16), dp(24)) }
        col.addView(box, lp())

        // tema
        box.addView(secao("Aparência"))
        box.addView(linhaAjuste("🎨  Tema: " + if (repo.tema == "premium") "Premium (ciano)" else "Clássico (azul)") {
            repo.tema = if (repo.tema == "premium") "classico" else "premium"
            Estilo.aplicar(repo.tema)
            raiz.background = Estilo.fundoTela()
            recreate()
        })

        // controle dos pais
        box.addView(secao("Controle dos pais"))
        box.addView(TextView(this).apply {
            text = if (repo.pin == null) "Desligado — os canais adultos aparecem."
            else if (liberado) "Ligado — liberado nesta sessão."
            else "Ligado — os canais adultos ficam escondidos."
            setTextColor(Estilo.TEXTO_2); textSize = 13f; setPadding(dp(4), 0, 0, dp(8))
        })
        if (repo.pin != null && !liberado) box.addView(linhaAjuste("🔓  Liberar canais bloqueados (digitar senha)") { pedirPin { liberado = true; aviso("Canais liberados nesta sessão."); mostrar(::telaAjustes) } })
        if (repo.pin != null && liberado) box.addView(linhaAjuste("🔒  Esconder canais bloqueados de novo") { liberado = false; mostrar(::telaAjustes) })
        box.addView(linhaAjuste(if (repo.pin == null) "🔐  Ligar o controle dos pais" else "🔑  Trocar a senha / desligar") { configurarPin() })

        // lista
        box.addView(secao("Lista"))
        box.addView(linhaAjuste("🔄  Atualizar a lista agora") { mostrar({ telaCarregando("Atualizando…") }, raiz = true); carregar(true) })
        box.addView(linhaAjuste("➡  Trocar de lista / provedor") { mostrar(::telaLogin, raiz = true) })

        // licença e rede
        box.addView(secao("Licença e rede"))
        box.addView(TextView(this).apply { text = Licenca.resumo(); setTextColor(Estilo.TEXTO_2); textSize = 13f; setPadding(dp(4), 0, 0, dp(8)) })
        box.addView(linhaAjuste("📶  Diagnóstico de rede") { dialogoRede() })

        // sobre
        box.addView(secao("Sobre"))
        box.addView(TextView(this).apply { text = "NVPlayer Lite ${BuildConfig.VERSION_NAME}"; setTextColor(Estilo.TEXTO_3); textSize = 12f; setPadding(dp(4), 0, 0, 0) })

        por(sv)
    }

    private fun dialogoRede() {
        Diagnostico.servidorHost = (repo.xtream?.endereco ?: repo.urlLista?.substringAfter("://")?.substringBefore("/") ?: "").substringBefore(":")
        val r = Diagnostico.doServidor()
        val msg = if (r == null) "Ainda sem informação (o app descobre a rota ao conectar no servidor)."
        else "Saindo pelo DNS: ${r.resolvedor}\nEndereço do servidor: ${r.endereco}" +
            (if (r.possivelBloqueio) "\n\n⚠ A internet deste local pode estar bloqueando o IPTV (o DNS do local falhou e o app usou um alternativo)." else "\n\nSem sinal de bloqueio.")
        AlertDialog.Builder(this).setTitle("Diagnóstico de rede").setMessage(msg).setPositiveButton("OK", null).show()
    }

    // ---------------------------------------------------------------- player

    private fun tocar(c: Item, inicio: Long = 0) {
        salvarPosicaoAtual()
        atual = c; inicioAtual = System.currentTimeMillis()
        telemetria.abriu(c.tipo, c.nome, c.grupo)
        repo.ultimoCanal = repo.chave(c)
        val http = OkHttpDataSource.Factory(Rede.cliente.newBuilder().readTimeout(20, TimeUnit.SECONDS).build())
            .setUserAgent(c.userAgent ?: Http.USER_AGENT)
        c.referer?.let { http.setDefaultRequestProperties(mapOf("Referer" to it)) }
        val item = MediaItem.Builder().setUri(c.url).apply { mimeDe(c.url)?.let { setMimeType(it) } }.build()
        val fonte = DefaultMediaSourceFactory(DefaultDataSource.Factory(this, http)).createMediaSource(item)
        player.setMediaSource(fonte, if (c.tipo == Tipo.AO_VIVO) C.TIME_UNSET else inicio)
        videoFundo.visibility = View.VISIBLE
        playerAberto = true
        primeiroFrame = false
        player.prepare(); player.playWhenReady = true
        diag.text = "abrindo… v${BuildConfig.VERSION_NAME}"; diag.visibility = View.VISIBLE
        agendarDiag()   // atualiza o diagnóstico por relógio (1 s), além dos callbacks
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    // Atualiza o diag a cada 1 s enquanto o player está aberto, mesmo que nenhum callback do ExoPlayer dispare.
    private fun agendarDiag() {
        h.postDelayed({ if (playerAberto) { atualizarDiag(); agendarDiag() } }, 1000)
    }

    private fun fecharPlayer() {
        salvarPosicaoAtual()
        player.stop(); player.clearMediaItems()
        videoFundo.visibility = View.GONE
        diag.visibility = View.GONE
        playerAberto = false
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private fun salvarPosicaoAtual() {
        val c = atual ?: return
        if (c.tipo != Tipo.AO_VIVO && player.duration > 0 && player.currentPosition > 0)
            repo.salvarPosicao(c.url, player.currentPosition, player.duration)
    }

    private var primeiroFrame = false

    // Diagnóstico vivo no canto (1.3): estado + faixa de vídeo (codec, suportada, selecionada) + tamanho + 1º quadro.
    // Mostra TUDO sempre, para separar numa foto só: codec do aparelho × superfície/tela.
    private fun atualizarDiag(extra: String? = null) {
        if (!playerAberto) return
        val sb = StringBuilder("v${BuildConfig.VERSION_NAME} ")
        sb.append(when (player.playbackState) {
            Player.STATE_IDLE -> "parado"; Player.STATE_BUFFERING -> "carregando"
            Player.STATE_READY -> "tocando"; Player.STATE_ENDED -> "fim"; else -> "?"
        })
        val vg = player.currentTracks.groups.filter { it.type == C.TRACK_TYPE_VIDEO }
        if (vg.isEmpty()) sb.append(" · sem vídeo")
        else {
            val g = vg.first(); val f = g.getTrackFormat(0)
            val sup = (0 until g.length).any { g.isTrackSupported(it) }
            sb.append(" · ${f.codecs ?: f.sampleMimeType}")
            if (!sup) sb.append(" NÃO-SUP")
            if (!g.isSelected) sb.append(" não-sel")
        }
        val v = player.videoSize
        if (v.width > 0) sb.append(" ${v.width}x${v.height}")
        if (primeiroFrame) sb.append(" ✓img")
        if (extra != null) sb.append(" · $extra")
        diag.text = sb.toString(); diag.visibility = View.VISIBLE
    }

    private val ouvinte = object : Player.Listener {
        override fun onPlayerError(e: PlaybackException) {
            if (e.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) { player.seekToDefaultPosition(); player.prepare(); return }
            atualizarDiag("erro ${e.errorCodeName}")
            Toast.makeText(this@CelularActivity, "Falha ao abrir: ${Rede.explicar(e)}", Toast.LENGTH_LONG).show()
        }
        override fun onPlaybackStateChanged(state: Int) = atualizarDiag()
        override fun onTracksChanged(tracks: Tracks) = atualizarDiag()
        override fun onVideoSizeChanged(v: VideoSize) {
            if (v.height > 0) videoBox.setAspectRatio(v.width * v.pixelWidthHeightRatio / v.height)
            atualizarDiag()
        }
        override fun onRenderedFirstFrame() { primeiroFrame = true; atualizarDiag() }
    }

    // ---------------------------------------------------------------- continuar assistindo

    private fun recentesItens(): List<Item> {
        val mapa = (porTipo[Tipo.FILME].orEmpty() + porTipo[Tipo.AO_VIVO].orEmpty()).associateBy { it.url }
        return repo.recentes().mapNotNull { mapa[it] }.filter { liberado || repo.pin == null || !(it.adulto || RX_ADULTO.containsMatchIn(it.grupo)) }.take(12)
    }

    private fun faixa(itens: List<Item>): View {
        val lin = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        itens.forEach { i ->
            val card = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(4), dp(4), dp(4), dp(4)) }
            val img = ImageView(this).apply { scaleType = ImageView.ScaleType.CENTER_CROP; setBackgroundColor(Estilo.CARTAO); Estilo.arredondar(this, 10f) }
            Logos.mostrar(img, i.logo, 200)
            card.addView(img, LinearLayout.LayoutParams(dp(110), dp(150)))
            card.addView(TextView(this).apply { text = i.nome; setTextColor(Estilo.TEXTO_2); textSize = 11f; maxLines = 1; width = dp(110); setPadding(dp(2), dp(4), 0, 0) })
            card.setOnClickListener { if (i.tipo == Tipo.SERIE) abrirSerie(i) else tocar(i, repo.posicao(i.url)?.first ?: 0) }
            lin.addView(card, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
        }
        return HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; addView(lin) }
    }

    // ---------------------------------------------------------------- licença / pin

    private fun atualizarAvisoLicenca() {
        if (Licenca.avisarVencida()) Toast.makeText(this, "A licença do app venceu. Fale com a Nervia para renovar (código ${Licenca.codigo}).", Toast.LENGTH_LONG).show()
    }

    private fun pedirPin(ok: () -> Unit) {
        val campo = EditText(this).apply { inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD; hint = "Senha" }
        AlertDialog.Builder(this).setTitle("Digite a senha").setView(campo)
            .setPositiveButton("OK") { _, _ -> if (campo.text.toString() == repo.pin) ok() else aviso("Senha incorreta.") }
            .setNegativeButton("Cancelar", null).show()
    }

    private fun configurarPin() {
        val campo = EditText(this).apply { inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD; hint = "Nova senha (vazio = desligar)" }
        val d = AlertDialog.Builder(this).setTitle("Controle dos pais").setView(campo)
        fun aplicar() {
            val nova = campo.text.toString().trim()
            repo.pin = nova.ifBlank { null }
            if (repo.pin == null) liberado = false
            aviso(if (repo.pin == null) "Controle dos pais desligado." else "Senha salva.")
            mostrar(::telaAjustes)
        }
        if (repo.pin != null) d.setMessage("Confira a senha atual primeiro.").setPositiveButton("Continuar") { _, _ -> pedirPin { AlertDialog.Builder(this).setView(campo).setTitle("Nova senha").setPositiveButton("Salvar") { _, _ -> aplicar() }.setNegativeButton("Cancelar", null).show() } }
        else d.setPositiveButton("Salvar") { _, _ -> aplicar() }
        d.setNegativeButton("Cancelar", null).show()
    }

    // ---------------------------------------------------------------- resumo de uso (nv_sinal)

    private fun infoUso(): JSONObject {
        val x = repo.xtream; val k = cat?.conta
        val l = JSONObject().put("tipo", if (x != null) "xtream" else "m3u")
            .put("servidor", x?.endereco ?: repo.urlLista?.substringBefore("?")?.substringAfter("://")?.substringBefore("/") ?: "")
            .put("usuario", if (x != null) repo.usuario else "")
            .put("canais", porTipo[Tipo.AO_VIVO]?.size ?: 0).put("filmes", porTipo[Tipo.FILME]?.size ?: 0).put("series", porTipo[Tipo.SERIE]?.size ?: 0)
            .put("app", "lite")
        k?.status?.let { l.put("status", it) }
        k?.validade?.let { l.put("validade", it) }
        k?.conexoes?.let { l.put("telas", it) }
        k?.ativas?.let { l.put("telas_uso", it) }
        val o = JSONObject().put("versao", BuildConfig.VERSION_NAME).put("codigo", BuildConfig.VERSION_CODE.toLong()).put("lista", l)
        Diagnostico.servidorHost = l.getString("servidor").substringAfter("://").substringBefore("/").substringBefore(":")
        Diagnostico.doServidor()?.let { r -> o.put("rede", JSONObject().put("dns", r.resolvedor).put("bloqueio", r.possivelBloqueio).put("ip", r.endereco)) }
        val c = atual
        if (c != null && playerAberto && player.playWhenReady)
            o.put("assistindo", JSONObject().put("nome", c.nome).put("grupo", c.grupo).put("desde", inicioAtual)
                .put("tipo", when (c.tipo) { Tipo.AO_VIVO -> "vivo"; Tipo.FILME -> "filme"; Tipo.SERIE -> "serie" }))
        return o
    }

    // ---------------------------------------------------------------- blocos de UI (helpers)

    private fun barraTopo(titulo: String): View {
        val lin = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(8), dp(10), dp(12), dp(10)) }
        lin.addView(TextView(this).apply {
            text = "‹"; setTextColor(Estilo.TEXTO); textSize = 30f; setPadding(dp(12), 0, dp(14), 0)
            setOnClickListener { onBackPressedDispatcher.onBackPressed() }
        })
        lin.addView(TextView(this).apply { text = titulo; setTextColor(Estilo.TEXTO); textSize = 20f; typeface = Estilo.NEGRITO; maxLines = 1 }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        lin.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        return lin
    }

    private fun bloco(titulo: String, icone: String, corA: Int, corB: Int, n: Int, unidade: String, clique: () -> Unit): View {
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            background = GradientDrawable(GradientDrawable.Orientation.TL_BR, intArrayOf(corA, corB)).apply { cornerRadius = dp(16).toFloat() }
            setOnClickListener { clique() }
        }
        card.addView(TextView(this).apply { text = icone; textSize = 32f; setTextColor(Color.WHITE) })
        card.addView(TextView(this).apply { text = titulo; setTextColor(Color.WHITE); textSize = 17f; typeface = Estilo.NEGRITO; setPadding(0, dp(6), 0, 0) })
        card.addView(TextView(this).apply { text = "$n $unidade"; setTextColor(Color.argb(210, 255, 255, 255)); textSize = 12f })
        return card.also { it.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f) }
    }

    private fun titulo(t: String) = TextView(this).apply { text = t; setTextColor(Estilo.TEXTO); textSize = 16f; typeface = Estilo.MEDIO; setPadding(0, dp(22), 0, dp(10)) }
    private fun secao(t: String) = TextView(this).apply { text = t; setTextColor(Estilo.AZUL_CLARO); textSize = 13f; typeface = Estilo.MEDIO; setPadding(dp(4), dp(18), 0, dp(8)) }

    private fun linhaAjuste(t: String, clique: () -> Unit): View {
        val tv = TextView(this).apply { text = t; setTextColor(Estilo.TEXTO); textSize = 15f; setPadding(dp(14), dp(14), dp(14), dp(14)); setOnClickListener { clique() } }
        Estilo.pintar(tv, false, false, 12f)
        tv.layoutParams = lp().apply { bottomMargin = dp(8) }
        return tv
    }

    private fun botao(t: String, clique: () -> Unit): TextView {
        val b = TextView(this).apply { text = t; textSize = 15f; gravity = Gravity.CENTER; isClickable = true; isFocusable = true; setOnClickListener { clique() } }
        Estilo.botao(b)
        b.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        return b
    }

    private fun botaoLargo(t: String, clique: () -> Unit): TextView = botao(t, clique).also { it.layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f) }

    private fun campo(dica: String, valor: String, tipo: Int): EditText {
        val e = EditText(this).apply {
            hint = dica; setText(valor); setHintTextColor(Estilo.TEXTO_3); setTextColor(Estilo.TEXTO); textSize = 15f
            setSingleLine(); inputType = tipo; Estilo.campo(this)
        }
        e.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) }
        return e
    }

    private fun espaco() = View(this).apply { layoutParams = LinearLayout.LayoutParams(dp(12), 1) }

    // ---------------------------------------------------------------- utilidades

    private fun aviso(t: String) = Toast.makeText(this, t, Toast.LENGTH_SHORT).show()
    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
    private fun larguraPx() = resources.displayMetrics.widthPixels
    private fun larguraDp() = (resources.displayMetrics.widthPixels / resources.displayMetrics.density).toInt()
    private fun mp() = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
    private fun lp() = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)

    private fun relogio(): String {
        val f = SimpleDateFormat("HH:mm  ·  dd/MM/yyyy", Locale.US).apply { timeZone = TimeZone.getTimeZone("America/Sao_Paulo") }
        return f.format(Date())
    }

    private fun dataBr(ms: Long): String = SimpleDateFormat("dd/MM/yyyy", Locale.US).format(Date(ms))

    /** Tipo do conteúdo pela extensão do endereço (HLS/DASH); null = o ExoPlayer deduz. */
    private fun mimeDe(url: String): String? {
        val u = url.substringBefore('?').lowercase()
        return when {
            u.endsWith(".m3u8") || u.endsWith(".m3u") || url.contains("m3u8", true) -> MimeTypes.APPLICATION_M3U8
            u.endsWith(".mpd") -> MimeTypes.APPLICATION_MPD
            else -> null
        }
    }

    private fun ViewGroup.children(): List<View> = (0 until childCount).map { getChildAt(it) }

    private fun simples(acao: () -> Unit) = object : TextWatcher {
        override fun afterTextChanged(s: Editable?) = acao()
        override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
    }

    class VH(v: View) : RecyclerView.ViewHolder(v)
}
