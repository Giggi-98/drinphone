package it.econnet.drinphone

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Servizio in primo piano dedicato alle chiamate VoIP attive o in arrivo.
 * Impedisce ad Android di sospendere rete e microfono quando lo schermo si
 * spegne o l'app passa in background; esportato=false per impedire intent da
 * app terze.
 */
class CallForegroundService : Service() {

    companion object {
        private const val NOTIFICATION_ID = 4100
        private const val CHANNEL_ACTIVE = "drinphone_call_active"
        private const val CHANNEL_INCOMING = "drinphone_call_incoming"

        private const val ACTION_SYNC = "it.econnet.drinphone.action.CALL_SYNC"
        const val ACTION_ANSWER = "it.econnet.drinphone.action.CALL_ANSWER"
        private const val ACTION_DECLINE = "it.econnet.drinphone.action.CALL_DECLINE"
        private const val ACTION_HANGUP = "it.econnet.drinphone.action.CALL_HANGUP"

        const val EXTRA_CALL_ID = "call_id"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_SUBTITLE = "subtitle"
        private const val EXTRA_INCOMING = "incoming"
        private const val EXTRA_ALLOW_MIC = "allow_mic"

        interface CallActionListener {
            fun onNotificationAnswer(callId: Long)
            fun onNotificationDecline(callId: Long)
            fun onNotificationHangup(callId: Long)
        }

        @Volatile
        var actionListener: CallActionListener? = null

        fun startOrUpdate(
            context: Context,
            callId: Long,
            title: String,
            subtitle: String,
            incoming: Boolean,
        ) {
            val allowMic = !incoming && ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED
            val intent = Intent(context, CallForegroundService::class.java).apply {
                action = ACTION_SYNC
                putExtra(EXTRA_CALL_ID, callId)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SUBTITLE, subtitle)
                putExtra(EXTRA_INCOMING, incoming)
                putExtra(EXTRA_ALLOW_MIC, allowMic)
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallForegroundService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DECLINE -> {
                val id = intent.getLongExtra(EXTRA_CALL_ID, 0L)
                actionListener?.onNotificationDecline(id)
                return START_NOT_STICKY
            }
            ACTION_HANGUP -> {
                val id = intent.getLongExtra(EXTRA_CALL_ID, 0L)
                actionListener?.onNotificationHangup(id)
                return START_NOT_STICKY
            }
            ACTION_SYNC -> {
                val callId = intent.getLongExtra(EXTRA_CALL_ID, 0L)
                val title = intent.getStringExtra(EXTRA_TITLE) ?: "DrinPhone"
                val subtitle = intent.getStringExtra(EXTRA_SUBTITLE) ?: ""
                val incoming = intent.getBooleanExtra(EXTRA_INCOMING, false)
                val allowMic = intent.getBooleanExtra(EXTRA_ALLOW_MIC, false)
                promoteForeground(callId, title, subtitle, incoming, allowMic)
                return START_NOT_STICKY
            }
        }
        return START_NOT_STICKY
    }

    private fun promoteForeground(
        callId: Long,
        title: String,
        subtitle: String,
        incoming: Boolean,
        allowMic: Boolean,
    ) {
        ensureChannels()
        val notification = buildNotification(callId, title, subtitle, incoming)
        val serviceType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            var t = ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
            if (allowMic) {
                t = t or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            t
        } else {
            0
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, serviceType)
        } catch (e: SecurityException) {
            // Android 14: il tipo "microphone" si chiede solo con l'app in
            // primo piano. Senza, il servizio resta in vita come "phoneCall";
            // al prossimo aggiornamento in primo piano si riprova.
            if (!allowMic || Build.VERSION.SDK_INT < Build.VERSION_CODES.R) throw e
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL,
            )
        }
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ACTIVE) == null) {
            val active = NotificationChannel(
                CHANNEL_ACTIVE,
                "Chiamate in corso",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Notifica persistente durante una chiamata attiva"
                setShowBadge(false)
            }
            nm.createNotificationChannel(active)
        }
        if (nm.getNotificationChannel(CHANNEL_INCOMING) == null) {
            val incoming = NotificationChannel(
                CHANNEL_INCOMING,
                "Chiamate in arrivo",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Avvisi per chiamate SIP in arrivo"
                setShowBadge(false)
            }
            nm.createNotificationChannel(incoming)
        }
    }

    private fun buildNotification(
        callId: Long,
        title: String,
        subtitle: String,
        incoming: Boolean,
    ): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val openPi = PendingIntent.getActivity(this, 0, openIntent, piFlags)

        val builder = NotificationCompat.Builder(
            this,
            if (incoming) CHANNEL_INCOMING else CHANNEL_ACTIVE,
        )
            .setSmallIcon(R.drawable.ic_call_notification)
            .setContentTitle(title)
            .setContentText(subtitle)
            .setOngoing(true)
            .setOnlyAlertOnce(!incoming)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            // Sulla schermata di blocco solo "DrinPhone · Chiamata …": nome e
            // numero di chi chiama si vedono dopo lo sblocco.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(
                    this,
                    if (incoming) CHANNEL_INCOMING else CHANNEL_ACTIVE,
                )
                    .setSmallIcon(R.drawable.ic_call_notification)
                    .setContentTitle("DrinPhone")
                    .setContentText(if (incoming) "Chiamata in arrivo" else "Chiamata in corso")
                    .build(),
            )
            .setPriority(
                if (incoming) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_LOW,
            )
            .setContentIntent(openPi)

        if (incoming) {
            val declinePi = serviceActionPi(ACTION_DECLINE, callId, 1, piFlags)
            // Rispondi apre l'app (niente trampolino dal servizio): così il
            // permesso del microfono e il tipo "microphone" sono concessi.
            val answerPi = PendingIntent.getActivity(
                this,
                2,
                Intent(this, MainActivity::class.java).apply {
                    action = ACTION_ANSWER
                    putExtra(EXTRA_CALL_ID, callId)
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                },
                piFlags,
            )
            builder
                .addAction(0, "Rifiuta", declinePi)
                .addAction(0, "Rispondi", answerPi)
        } else {
            val hangupPi = serviceActionPi(ACTION_HANGUP, callId, 3, piFlags)
            builder.addAction(0, "Riaggancia", hangupPi)
        }
        return builder.build()
    }

    private fun serviceActionPi(
        action: String,
        callId: Long,
        requestCode: Int,
        flags: Int,
    ): PendingIntent {
        val intent = Intent(this, CallForegroundService::class.java).apply {
            this.action = action
            putExtra(EXTRA_CALL_ID, callId)
        }
        return PendingIntent.getService(this, requestCode, intent, flags)
    }

    override fun onDestroy() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
