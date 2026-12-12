package br.com.nervia.midia

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Guarda do app (app da TV 1.12; Linum Gávea, TCL Google TV, Android 14, 25/11/2026): desligar pelo controle e ligar de novo
 * deixava a TV na tela inicial; o app só voltava 3 min depois (alarme do onStop), porque o Google TV encerrava o processo
 * e o aviso de "tela acesa" (SCREEN_ON) nunca chegava. Este serviço em primeiro plano mantém o processo vivo e:
 *  - ao acender a tela, reabre o app em 2 s;
 *  - a cada 15 s, se a tela está acesa e o app não está na frente há mais de 3 min (ou desde antes da tela acender), reabre.
 * Os 3 min deixam o técnico mexer nas configurações sem o app voltando por cima. Precisa de "Sobrepor a outros apps",
 * como o resto da reabertura (Relancar).
 */
class Guarda : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private var telaAcesaEm = 0L

    private val telaAcesa = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_ON) {
                telaAcesaEm = SystemClock.elapsedRealtime()
                if (!Estado.emFrente && Relancar.podeAbrirSozinho(ctx)) runCatching { Relancar.agendar(ctx, 2_000) }
            }
        }
    }

    private val vigiar = object : Runnable {
        override fun run() {
            runCatching { conferir() }.onFailure { Log.w(TAG, "conferir: ${it.message}") }
            handler.postDelayed(this, INTERVALO_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        runCatching { primeiroPlano() }.onFailure { Log.w(TAG, "primeiro plano: ${it.message}") }
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(telaAcesa, IntentFilter(Intent.ACTION_SCREEN_ON), RECEIVER_NOT_EXPORTED)
        else @Suppress("UnspecifiedRegisterReceiverFlag") registerReceiver(telaAcesa, IntentFilter(Intent.ACTION_SCREEN_ON))
        handler.postDelayed(vigiar, INTERVALO_MS)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        runCatching { unregisterReceiver(telaAcesa) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun conferir() {
        // 1.16: com a tela de instalação aberta, não volta por cima dela (antes voltava em 3 min e escondia o "Instalar")
        if (Estado.instalando(SystemClock.elapsedRealtime())) return
        val ligada = (getSystemService(POWER_SERVICE) as PowerManager).isInteractive
        if (precisaVoltar(ligada, Estado.emFrente, Estado.saiuEm, telaAcesaEm, SystemClock.elapsedRealtime()) && Relancar.podeAbrirSozinho(this)) {
            Relancar.agendar(this, 500)
        }
    }

    private fun primeiroPlano() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CANAL, "Mídia Indoor ativo", NotificationManager.IMPORTANCE_MIN))
        }
        val n: Notification = NotificationCompat.Builder(this, CANAL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Mídia Indoor ativo")
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .build()
        val tipo = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
        ServiceCompat.startForeground(this, ID, n, tipo)
    }

    companion object {
        private const val TAG = "MidiaIndoor"
        private const val CANAL = "guarda"
        private const val ID = 7
        const val INTERVALO_MS = 15_000L
        const val ESPERA_MS = 3 * 60_000L

        /**
         * Reabrir? Só com a tela acesa e o app fora da frente; e então quando ele saiu antes de a tela acender (TV ligada de
         * novo) ou há mais de 3 min (alguém saiu do app e esqueceu). [saiuEm] = 0 = nunca abriu desde que o processo subiu.
         */
        fun precisaVoltar(telaLigada: Boolean, emFrente: Boolean, saiuEm: Long, telaAcesaEm: Long, agora: Long): Boolean {
            if (!telaLigada || emFrente) return false
            if (saiuEm == 0L) return true
            if (telaAcesaEm > saiuEm) return true
            return agora - saiuEm >= ESPERA_MS
        }

        /** Liga o guarda (abertura do app, boot). Se o Android recusar (início em segundo plano), tenta de novo na próxima. */
        fun ligar(ctx: Context) {
            runCatching { ContextCompat.startForegroundService(ctx, Intent(ctx, Guarda::class.java)) }
                .onFailure { Log.w(TAG, "guarda: ${it.message}") }
        }
    }
}

/** O que a tela do app está fazendo (lido pelo Guarda). */
object Estado {
    @Volatile var emFrente = false
    @Volatile var saiuEm = 0L     // SystemClock.elapsedRealtime() da última saída da frente
    /** até quando a tela de instalação da atualização tem a frente (elapsedRealtime; 1.16) */
    @Volatile var instalandoAte = 0L
    const val INSTALANDO_MS = 10 * 60_000L
    fun instalando(agora: Long) = agora < instalandoAte
}
