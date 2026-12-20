package io.github.simomagnus.universitynotes

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Notifica multimediale delle registrazioni riascoltate, come quelle di
 * Spotify e YouTube (canale `io.github.simomagnus.universitynotes/riproduzione`,
 * vedi lib/core/services/system_media.dart).
 *
 * - Sessione multimediale del sistema ([MediaSession]): titolo, corso,
 *   durata, posizione e stato. Da Android 13 la notifica e il lettore delle
 *   impostazioni rapide si disegnano da qui: play/pausa, −15 e +15 al posto
 *   di brano precedente e successivo, −30 e +30 negli altri due posti, barra
 *   della posizione trascinabile. Anche i tasti delle cuffie arrivano qui.
 * - Fino ad Android 12, notifica in stile multimediale con gli stessi
 *   cinque pulsanti (−15, play/pausa, +15 anche nella vista compressa).
 * - Servizio in primo piano «riproduzione» ([PlaybackService], tipo
 *   `mediaPlayback`): con lo schermo spento Android non chiude l'app mentre
 *   suona. In pausa resta in primo piano per [DETACH_AFTER_MS], poi la
 *   notifica si può togliere (e togliendola la riproduzione si chiude).
 *
 * Metodi: `update {title, subtitle, durationMs, positionMs, playing, rate,
 * labels}` e `clear`; verso Flutter `command {action, seconds?,
 * positionMs?}` con `play`, `pause`, `toggle`, `seekBy`, `seekTo`, `close`.
 */
object PlaybackControls {
    const val CHANNEL = "io.github.simomagnus.universitynotes/riproduzione"

    /** Canale delle notifiche: importanza bassa (nessun suono), come i
     *  lettori musicali; la notifica multimediale si vede comunque in alto. */
    const val NOTIFICATION_CHANNEL = "riproduzione_lezione"
    const val NOTIFICATION_ID = 7201

    private const val ACTION = "io.github.simomagnus.universitynotes.RIPRODUZIONE"
    const val EXTRA_COMMAND = "comando"

    /** Pausa più lunga di così: la notifica non è più fissa. */
    private const val DETACH_AFTER_MS = 10 * 60_000L

    // codici delle PendingIntent (diversi da quelli della registrazione e
    // dei widget)
    private const val REQ_OPEN = 7210
    private const val REQ_DELETE = 7211
    private const val REQ_BUTTON = 7220

    /** Pulsanti: id del comando, icona, chiave della scritta, salto. */
    private class Button(val id: String, val icon: Int, val label: String, val seconds: Int)

    private val BACK30 = Button("indietro30", R.drawable.ic_media_indietro30, "back30", -30)
    private val BACK15 = Button("indietro15", R.drawable.ic_media_indietro15, "back15", -15)
    private val FORWARD15 = Button("avanti15", R.drawable.ic_media_avanti15, "forward15", 15)
    private val FORWARD30 = Button("avanti30", R.drawable.ic_media_avanti30, "forward30", 30)
    private val JUMPS = listOf(BACK30, BACK15, FORWARD15, FORWARD30)

    /** Comandi verso Flutter (null se l'app non ha un motore attivo). */
    var onCommand: ((Map<String, Any?>) -> Unit)? = null

    class State(
        val title: String,
        val subtitle: String,
        val durationMs: Long,
        val positionMs: Long,
        val playing: Boolean,
        val rate: Float,
        val labels: Map<String, String>,
    )

    @Volatile
    var state: State? = null
        private set

    private var session: MediaSession? = null
    private var artwork: Bitmap? = null
    private val main = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private val detach = Runnable { PlaybackService.current?.detach() }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> result.success(
                try {
                    val labels = (call.argument<Map<String, Any?>>("labels") ?: emptyMap())
                        .mapValues { it.value?.toString() ?: "" }
                    update(
                        context.applicationContext,
                        State(
                            title = call.argument<String>("title") ?: "",
                            subtitle = call.argument<String>("subtitle") ?: "",
                            // Number: un int di Dart arriva come Int o Long
                            durationMs = call.argument<Number>("durationMs")?.toLong() ?: 0L,
                            positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L,
                            playing = call.argument<Boolean>("playing") ?: false,
                            rate = call.argument<Number>("rate")?.toFloat() ?: 1f,
                            labels = labels,
                        ),
                    )
                    true
                } catch (e: Exception) {
                    false
                },
            )
            "clear" -> {
                clear(context.applicationContext)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun send(action: String, extra: Map<String, Any?> = emptyMap()) {
        val forward = onCommand ?: return
        main.post { forward(mapOf("action" to action) + extra) }
    }

    /** Comando dai pulsanti della notifica (fino ad Android 12). */
    fun command(id: String) {
        when (id) {
            "toggle" -> send("toggle")
            "chiudi" -> send("close")
            else -> JUMPS.firstOrNull { it.id == id }?.let { send("seekBy", mapOf("seconds" to it.seconds)) }
        }
    }

    private fun label(s: State, key: String) = s.labels[key] ?: key

    private fun session(context: Context): MediaSession {
        session?.let { return it }
        val s = MediaSession(context, "UniNotes")
        s.setCallback(object : MediaSession.Callback() {
            override fun onPlay() = send("play")
            override fun onPause() = send("pause")
            override fun onStop() = send("pause")
            override fun onSeekTo(pos: Long) = send("seekTo", mapOf("positionMs" to pos))
            override fun onFastForward() = send("seekBy", mapOf("seconds" to 15))
            override fun onRewind() = send("seekBy", mapOf("seconds" to -15))
            override fun onCustomAction(action: String, extras: android.os.Bundle?) = command(action)
        }, main)
        s.setSessionActivity(openApp(context))
        session = s
        return s
    }

    fun update(context: Context, s: State) {
        appContext = context
        state = s
        val ses = session(context)
        ses.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, s.title)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, s.title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, s.subtitle)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, s.subtitle)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, s.durationMs)
                .apply { artwork(context)?.let { putBitmap(MediaMetadata.METADATA_KEY_ART, it) } }
                .build(),
        )
        val builder = PlaybackState.Builder()
            .setState(
                if (s.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                s.positionMs,
                if (s.playing) s.rate else 0f,
                SystemClock.elapsedRealtime(),
            )
            .setActions(
                PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
                    PlaybackState.ACTION_FAST_FORWARD or PlaybackState.ACTION_REWIND or
                    PlaybackState.ACTION_STOP,
            )
        // Android 13+: senza «precedente» e «successivo» i primi due vanno
        // ai lati del play, gli altri due negli ultimi posti
        for (b in listOf(BACK15, FORWARD15, BACK30, FORWARD30)) {
            builder.addCustomAction(
                PlaybackState.CustomAction.Builder(b.id, label(s, b.label), b.icon).build(),
            )
        }
        ses.setPlaybackState(builder.build())
        ses.isActive = true
        main.removeCallbacks(detach)
        if (!s.playing) main.postDelayed(detach, DETACH_AFTER_MS)
        PlaybackService.show(context, s.playing)
    }

    fun clear(context: Context) {
        main.removeCallbacks(detach)
        state = null
        PlaybackService.hide(context)
        session?.let {
            it.isActive = false
            it.release()
        }
        session = null
    }

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(NOTIFICATION_CHANNEL) != null) return
        val ch = NotificationChannel(
            NOTIFICATION_CHANNEL,
            context.getString(R.string.canale_riproduzione_nome),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = context.getString(R.string.canale_riproduzione_descrizione)
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        nm.createNotificationChannel(ch)
    }

    private fun openApp(context: Context): PendingIntent {
        // l'app torna davanti com'era (nessuna schermata scelta)
        val intent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            context,
            REQ_OPEN,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun broadcast(context: Context, command: String, requestCode: Int): PendingIntent {
        val intent = Intent(context, PlaybackCommandReceiver::class.java).apply {
            action = ACTION
            putExtra(EXTRA_COMMAND, command)
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** Icona dell'app come copertina (sfondo del lettore da Android 13). */
    private fun artwork(context: Context): Bitmap? {
        artwork?.let { return it }
        return try {
            val d = context.packageManager.getApplicationIcon(context.packageName)
            val size = 256
            val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)
            d.setBounds(0, 0, size, size)
            d.draw(canvas)
            artwork = bmp
            bmp
        } catch (e: Exception) {
            null
        }
    }

    /** Notifica con lo stato corrente (null se non c'è nulla da mostrare). */
    fun build(context: Context, ongoing: Boolean): Notification? {
        val s = state ?: return null
        val ses = session ?: return null
        ensureChannel(context)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, NOTIFICATION_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
        }
        fun action(b: Button, index: Int) = Notification.Action.Builder(
            Icon.createWithResource(context, b.icon),
            label(s, b.label),
            broadcast(context, b.id, REQ_BUTTON + index),
        ).build()
        val toggle = Notification.Action.Builder(
            Icon.createWithResource(
                context,
                if (s.playing) R.drawable.ic_media_pausa else R.drawable.ic_media_play,
            ),
            label(s, if (s.playing) "pause" else "play"),
            broadcast(context, "toggle", REQ_BUTTON + 9),
        ).build()
        builder
            .setSmallIcon(R.drawable.ic_stat_uninotes)
            .setColor(Color.rgb(0x0F, 0x72, 0xF2))
            .setContentTitle(s.title)
            .setContentText(s.subtitle)
            .setLargeIcon(artwork(context))
            .setContentIntent(openApp(context))
            .setDeleteIntent(broadcast(context, "chiudi", REQ_DELETE))
            .setOngoing(ongoing)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(action(BACK30, 0))
            .addAction(action(BACK15, 1))
            .addAction(toggle)
            .addAction(action(FORWARD15, 3))
            .addAction(action(FORWARD30, 4))
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(ses.sessionToken)
                    .setShowActionsInCompactView(1, 2, 3),
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }
}

/**
 * Servizio in primo piano della riproduzione (tipo `mediaPlayback`): tiene
 * viva l'app mentre suona con lo schermo spento, con la notifica di
 * [PlaybackControls]. Parte al primo play, resta in pausa (per
 * [PlaybackControls] fino a 10 minuti) e si ferma quando la pagina della
 * registrazione si chiude o la notifica viene tolta.
 */
class PlaybackService : Service() {
    companion object {
        @Volatile
        var current: PlaybackService? = null
            private set

        /** Mostra o aggiorna la notifica; avvia il servizio al primo play. */
        fun show(context: Context, playing: Boolean) {
            val svc = current
            if (svc != null) {
                svc.refresh(playing)
                return
            }
            if (!playing) {
                // in pausa senza servizio (notifica tolta e riaperta): solo
                // la notifica, che si può togliere
                notifyOnly(context, ongoing = false)
                return
            }
            try {
                val intent = Intent(context, PlaybackService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (e: Exception) {
                // il sistema non permette di avviarlo adesso (app in
                // background): notifica normale, la riproduzione continua
                notifyOnly(context, ongoing = true)
            }
        }

        fun hide(context: Context) {
            val svc = current
            if (svc != null) {
                svc.stopSelfAndNotification()
            } else {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(PlaybackControls.NOTIFICATION_ID)
            }
        }

        private fun notifyOnly(context: Context, ongoing: Boolean) {
            val n = PlaybackControls.build(context, ongoing) ?: return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            try {
                nm.notify(PlaybackControls.NOTIFICATION_ID, n)
            } catch (e: Exception) {
            }
        }
    }

    /** In primo piano adesso (dopo una pausa lunga non più). */
    private var foreground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        current = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // dopo startForegroundService il primo piano va chiesto sempre, anche
        // se intanto la riproduzione si è chiusa (altrimenti Android chiude
        // l'app): in quel caso con una notifica vuota, tolta subito
        promote(placeholderIfNone = true)
        if (PlaybackControls.state == null) stopSelfAndNotification()
        return START_NOT_STICKY
    }

    private fun placeholder(): Notification {
        PlaybackControls.ensureChannel(this)
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, PlaybackControls.NOTIFICATION_CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return b.setSmallIcon(R.drawable.ic_stat_uninotes).build()
    }

    /** Primo piano con la notifica corrente; false se non si può. */
    private fun promote(placeholderIfNone: Boolean = false): Boolean {
        val n = PlaybackControls.build(this, ongoing = true)
            ?: (if (placeholderIfNone) placeholder() else return false)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    PlaybackControls.NOTIFICATION_ID,
                    n,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(PlaybackControls.NOTIFICATION_ID, n)
            }
            foreground = true
            true
        } catch (e: Exception) {
            // Android 12+ con l'app in background: notifica normale
            notifyOnly(this, ongoing = true)
            false
        }
    }

    fun refresh(playing: Boolean) {
        if (playing && !foreground) {
            promote()
            return
        }
        notifyOnly(this, ongoing = foreground)
    }

    /** Pausa lunga: la notifica resta ma si può togliere. */
    fun detach() {
        if (!foreground) return
        foreground = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_DETACH)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(false)
        }
        notifyOnly(this, ongoing = false)
    }

    fun stopSelfAndNotification() {
        foreground = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(PlaybackControls.NOTIFICATION_ID)
        stopSelf()
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }
}

/**
 * Pulsanti e chiusura della notifica della riproduzione. Non esportato: lo
 * raggiungono solo le PendingIntent immutabili dell'app.
 */
class PlaybackCommandReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val command = try {
            intent.getStringExtra(PlaybackControls.EXTRA_COMMAND)
        } catch (e: Exception) {
            null
        } ?: return
        if (PlaybackControls.onCommand == null) {
            // l'app non c'è più: via la notifica
            PlaybackControls.clear(context.applicationContext)
            return
        }
        PlaybackControls.command(command)
    }
}
