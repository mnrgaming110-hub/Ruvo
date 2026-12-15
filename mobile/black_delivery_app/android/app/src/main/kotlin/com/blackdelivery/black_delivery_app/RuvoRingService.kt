package com.blackdelivery.black_delivery_app

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat

class RuvoRingService : Service() {
    companion object {
        const val EXTRA_TITLE = "title"
        const val EXTRA_BODY = "body"
        const val EXTRA_STYLE = "style"
        const val EXTRA_DURATION_MS = "duration_ms"
        const val ACTION_STOP = "com.blackdelivery.black_delivery_app.ACTION_STOP_RING_SERVICE"

        fun start(context: Context, title: String, body: String, style: String, durationMs: Int) {
            val intent = Intent(context.applicationContext, RuvoRingService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_BODY, body)
                putExtra(EXTRA_STYLE, style)
                putExtra(EXTRA_DURATION_MS, durationMs)
            }
            try {
                ContextCompat.startForegroundService(context.applicationContext, intent)
            } catch (_: Exception) {
                // Fallback if OS temporarily restricts FGS launch: still show alert + play with WakeLock
                RuvoRingEngine.showNotification(
                    context.applicationContext,
                    RuvoRingEngine.RING_NOTIFICATION_ID,
                    title,
                    body
                )
                RuvoRingEngine.play(context.applicationContext, style, durationMs)
            }
        }

        fun stop(context: Context) {
            RuvoRingEngine.stop()
            try {
                context.applicationContext.stopService(
                    Intent(context.applicationContext, RuvoRingService::class.java)
                )
            } catch (_: Exception) {}
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            RuvoRingEngine.stop()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "RUVO Order Alert"
        val body = intent?.getStringExtra(EXTRA_BODY) ?: "Tap to open RUVO"
        val style = intent?.getStringExtra(EXTRA_STYLE) ?: "classic_ring"
        val durationMs = intent?.getIntExtra(EXTRA_DURATION_MS, 15000) ?: 15000

        val notification = RuvoRingEngine.buildAlertNotification(
            this,
            RuvoRingEngine.RING_NOTIFICATION_ID,
            title,
            body,
            channelId = RuvoRingEngine.RING_CHANNEL_ID,
            withStopRingAction = true,
        )
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    RuvoRingEngine.RING_NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(RuvoRingEngine.RING_NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // Android 14+ background FGS restriction fallback: post OS-audible alert channel
            RuvoRingEngine.showNotification(this, RuvoRingEngine.RING_NOTIFICATION_ID, title, body)
        }

        RuvoRingEngine.play(this, style, durationMs) {
            // Keep a normal non-ongoing notification in the tray after the ring ends so the user still sees the order
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
                RuvoRingEngine.showNotification(this, RuvoRingEngine.RING_NOTIFICATION_ID + 1, title, body)
            } catch (_: Exception) {}
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        RuvoRingEngine.stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
