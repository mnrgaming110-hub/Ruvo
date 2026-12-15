package com.blackdelivery.black_delivery_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.RingtoneManager
import android.os.Build
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.PI
import kotlin.math.asin
import kotlin.math.sin

object RuvoRingEngine {
    const val ORDERS_CHANNEL_ID = "ruvo_orders_high"
    const val RING_CHANNEL_ID = "ruvo_ring_alert_v2"
    const val RING_NOTIFICATION_ID = 94001
    private const val PREFS_NAME = "ruvo_ring_prefs"

    private val ringLock = Any()
    private val ringGeneration = AtomicInteger(0)
    private var activeTrack: AudioTrack? = null
    private val recentDedup = ConcurrentHashMap<String, Long>()

    fun savePrefs(context: Context, role: String, enabled: Boolean, style: String, durationSec: Int) {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putBoolean("enabled_$role", enabled)
            .putString("style_$role", style)
            .putInt("dur_$role", durationSec.coerceIn(5, 30))
            .apply()
    }

    fun isEnabled(context: Context, role: String): Boolean {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getBoolean("enabled_$role", true)
    }

    fun getStyle(context: Context, role: String): String {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val fallback = if (role == "driver") "classic_ring" else "door_chime"
        return prefs.getString("style_$role", fallback) ?: fallback
    }

    fun getDurationMs(context: Context, role: String): Int {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val fallback = if (role == "driver") 15 else 10
        return prefs.getInt("dur_$role", fallback).coerceIn(5, 30) * 1000
    }

    fun shouldTrigger(dedupKey: String?): Boolean {
        if (dedupKey.isNullOrBlank()) return true
        val now = System.currentTimeMillis()
        recentDedup.entries.removeIf { now - it.value > 90_000L }
        val prev = recentDedup.putIfAbsent(dedupKey, now)
        return prev == null
    }

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(ORDERS_CHANNEL_ID) == null) {
            val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val audioAttrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val channel = NotificationChannel(
                ORDERS_CHANNEL_ID,
                "RUVO Live Orders",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Instant new order alerts and live delivery updates"
                enableVibration(true)
                enableLights(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                setSound(soundUri, audioAttrs)
            }
            manager.createNotificationChannel(channel)
        }
        if (manager.getNotificationChannel(RING_CHANNEL_ID) == null) {
            val ringChannel = NotificationChannel(
                RING_CHANNEL_ID,
                "RUVO Loud Order Ring",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Loud repeating ring alerts for new orders and delivery arrivals"
                enableVibration(true)
                enableLights(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                // Silent channel sound so our USAGE_ALARM AudioTrack plays cleanly without clashing
                setSound(null, null)
            }
            manager.createNotificationChannel(ringChannel)
        }
    }

    fun buildAlertNotification(
        context: Context,
        id: Int,
        title: String,
        body: String,
        channelId: String = ORDERS_CHANNEL_ID,
        withStopRingAction: Boolean = false,
    ): Notification {
        ensureChannels(context)
        val launchIntent = context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
            putExtra("ruvo_stop_ring", true)
        }
        val openPending = if (launchIntent != null) {
            PendingIntent.getActivity(
                context,
                id,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        } else null

        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_stat_ruvo)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(
                if (withStopRingAction) NotificationCompat.CATEGORY_ALARM
                else NotificationCompat.CATEGORY_MESSAGE
            )
            .setAutoCancel(true)
            .setOngoing(withStopRingAction)

        if (!withStopRingAction) {
            builder.setDefaults(NotificationCompat.DEFAULT_ALL)
        }
        if (openPending != null) {
            builder.setContentIntent(openPending)
        }
        if (withStopRingAction) {
            val stopIntent = Intent(context, RuvoStopRingReceiver::class.java).apply {
                action = RuvoStopRingReceiver.ACTION_STOP_RING
            }
            val stopPending = PendingIntent.getBroadcast(
                context,
                RING_NOTIFICATION_ID,
                stopIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(0, "Stop ring", stopPending)
            builder.setDeleteIntent(stopPending)
        }
        return builder.build()
    }

    fun showNotification(context: Context, id: Int, title: String, body: String) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            manager.notify(id, buildAlertNotification(context, id, title, body))
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not yet granted on Android 13+
        }
    }

    fun stop() {
        ringGeneration.incrementAndGet()
        synchronized(ringLock) {
            try {
                activeTrack?.pause()
                activeTrack?.flush()
                activeTrack?.stop()
            } catch (_: Exception) {}
        }
    }

    private fun buildRingPatternPcm(style: String, sampleRate: Int): ShortArray {
        val cycleSamples = (sampleRate * 1.25).toInt()
        val mix = DoubleArray(cycleSamples)
        fun addTone(freqHz: Double, startSec: Double, durSec: Double, wave: String, amp: Double) {
            val s0 = (startSec * sampleRate).toInt().coerceIn(0, cycleSamples)
            val s1 = ((startSec + durSec) * sampleRate).toInt().coerceIn(s0, cycleSamples)
            val fadeIn = (sampleRate * 0.018).toInt().coerceAtLeast(1)
            val fadeOut = (sampleRate * 0.025).toInt().coerceAtLeast(1)
            for (i in s0 until s1) {
                val t = (i - s0).toDouble() / sampleRate
                val env = when {
                    i - s0 < fadeIn -> 0.5 * (1.0 - kotlin.math.cos(PI * (i - s0) / fadeIn))
                    s1 - i < fadeOut -> 0.5 * (1.0 - kotlin.math.cos(PI * (s1 - i) / fadeOut))
                    else -> 1.0
                }
                val phase = 2.0 * PI * freqHz * t
                val raw = when (wave) {
                    "soft_pulse" -> 0.72 * sin(phase) + 0.28 * sin(phase * 2.0)
                    "triangle" -> (2.0 / PI) * asin(sin(phase))
                    else -> sin(phase)
                }
                mix[i] += raw * env * amp
            }
        }
        when (style) {
            "kitchen_bell" -> {
                addTone(1046.5, 0.02, 0.22, "sine", 0.85)
                addTone(1318.5, 0.26, 0.22, "sine", 0.85)
                addTone(1568.0, 0.50, 0.36, "sine", 0.90)
            }
            "alarm_siren", "alarm" -> {
                for (i in 0 until 3) {
                    addTone(920.0, 0.02 + i * 0.28, 0.13, "soft_pulse", 0.78)
                    addTone(680.0, 0.16 + i * 0.28, 0.12, "soft_pulse", 0.78)
                }
            }
            "door_chime", "notification" -> {
                addTone(587.3, 0.02, 0.28, "sine", 0.80)
                addTone(784.0, 0.24, 0.28, "sine", 0.85)
                addTone(1046.5, 0.46, 0.48, "sine", 0.90)
            }
            else -> {
                for (i in 0 until 4) {
                    addTone(880.0, 0.02 + i * 0.19, 0.14, "triangle", 0.65)
                    addTone(1174.7, 0.09 + i * 0.19, 0.12, "triangle", 0.55)
                }
            }
        }
        // Peak-normalize to 0.85 full-scale so overlapping tones NEVER clip or crackle
        var peak = 0.0
        for (v in mix) {
            val a = kotlin.math.abs(v)
            if (a > peak) peak = a
        }
        val scale = if (peak > 0.85) (0.85 * 32767.0) / peak else 27850.0
        val buf = ShortArray(cycleSamples)
        for (i in 0 until cycleSamples) {
            buf[i] = (mix[i] * scale).toInt().coerceIn(-32767, 32767).toShort()
        }
        return buf
    }

    fun play(
        context: Context,
        style: String,
        durationMs: Int,
        onFinished: (() -> Unit)? = null,
    ) {
        stop()
        if (style == "silent") {
            onFinished?.invoke()
            return
        }
        val appCtx = context.applicationContext
        val audioManager = appCtx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val mode = audioManager?.mode ?: AudioManager.MODE_NORMAL
        if (mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION) {
            onFinished?.invoke()
            return
        }
        val myGen = ringGeneration.incrementAndGet()
        val safeMs = durationMs.coerceIn(1500, 30000)

        val thread = Thread {
            val pm = appCtx.getSystemService(Context.POWER_SERVICE) as? PowerManager
            val wakeLock = try {
                pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ruvo:RingWakeLock")?.apply {
                    setReferenceCounted(false)
                    acquire(safeMs + 2500L)
                }
            } catch (_: Exception) {
                null
            }

            val sampleRate = 22050
            val pcm = buildRingPatternPcm(style, sampleRate)
            if (ringGeneration.get() != myGen) {
                try { if (wakeLock?.isHeld == true) wakeLock.release() } catch (_: Exception) {}
                return@Thread
            }
            // Pick an audible stream: prefer Ringtone volume, fall back to Alarm or Media
            val ringVol = audioManager?.getStreamVolume(AudioManager.STREAM_RING) ?: 1
            val alarmVol = audioManager?.getStreamVolume(AudioManager.STREAM_ALARM) ?: 1
            val musicVol = audioManager?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: 0
            val (usage, legacyStream) = when {
                ringVol > 0 -> AudioAttributes.USAGE_NOTIFICATION_RINGTONE to AudioManager.STREAM_RING
                alarmVol > 0 -> AudioAttributes.USAGE_ALARM to AudioManager.STREAM_ALARM
                musicVol > 0 -> AudioAttributes.USAGE_MEDIA to AudioManager.STREAM_MUSIC
                else -> AudioAttributes.USAGE_ALARM to AudioManager.STREAM_ALARM
            }
            val attrs = AudioAttributes.Builder()
                .setUsage(usage)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val fmt = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()
            val chunkShorts = 2048
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(chunkShorts * 4)

            var track: AudioTrack? = null
            var focusReq: AudioFocusRequest? = null
            try {
                if (audioManager != null) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        focusReq = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                            .setAudioAttributes(attrs)
                            .build()
                        audioManager.requestAudioFocus(focusReq)
                    } else {
                        @Suppress("DEPRECATION")
                        audioManager.requestAudioFocus(
                            null,
                            legacyStream,
                            AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
                        )
                    }
                }
                track = AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(fmt)
                    .setBufferSizeInBytes(minBuf)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
                synchronized(ringLock) {
                    if (ringGeneration.get() != myGen) return@Thread
                    activeTrack = track
                    track.play()
                }
                val endAt = System.currentTimeMillis() + safeMs
                var offset = 0
                while (ringGeneration.get() == myGen && System.currentTimeMillis() < endAt) {
                    val count = (pcm.size - offset).coerceAtMost(chunkShorts)
                    val written = track.write(pcm, offset, count)
                    if (written <= 0) break
                    offset += count
                    if (offset >= pcm.size) offset = 0
                }
            } catch (_: Exception) {
            } finally {
                synchronized(ringLock) {
                    if (activeTrack === track) activeTrack = null
                }
                try {
                    track?.pause()
                    track?.flush()
                    track?.stop()
                } catch (_: Exception) {}
                try { track?.release() } catch (_: Exception) {}
                try {
                    if (audioManager != null) {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && focusReq != null) {
                            audioManager.abandonAudioFocusRequest(focusReq)
                        } else {
                            @Suppress("DEPRECATION")
                            audioManager.abandonAudioFocus(null)
                        }
                    }
                } catch (_: Exception) {}
                try { if (wakeLock?.isHeld == true) wakeLock.release() } catch (_: Exception) {}
                if (ringGeneration.get() == myGen) {
                    onFinished?.invoke()
                }
            }
        }
        thread.isDaemon = true
        thread.start()
    }
}
