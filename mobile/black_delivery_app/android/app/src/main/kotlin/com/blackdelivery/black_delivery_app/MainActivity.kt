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
import android.net.Uri
import android.os.Build
import android.os.Bundle
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.PI
import kotlin.math.sin
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        const val ORDERS_CHANNEL_ID = "ruvo_orders_high"
    }

    private val ringLock = Any()
    private val ringGeneration = AtomicInteger(0)
    private var activeTrack: AudioTrack? = null

    private fun stopActiveRing() {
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
        val buf = ShortArray(cycleSamples)
        fun addTone(freqHz: Double, startSec: Double, durSec: Double, wave: String, amp: Double) {
            val s0 = (startSec * sampleRate).toInt().coerceIn(0, cycleSamples)
            val s1 = ((startSec + durSec) * sampleRate).toInt().coerceIn(s0, cycleSamples)
            val len = (s1 - s0).coerceAtLeast(1)
            for (i in s0 until s1) {
                val t = (i - s0).toDouble() / sampleRate
                val env = when {
                    i - s0 < 220 -> (i - s0) / 220.0
                    s1 - i < 440 -> (s1 - i) / 440.0
                    else -> 1.0
                }
                val phase = 2.0 * PI * freqHz * t
                val raw = when (wave) {
                    "square" -> if (sin(phase) >= 0.0) 1.0 else -1.0
                    "triangle" -> (2.0 / PI) * kotlin.math.asin(sin(phase))
                    else -> sin(phase)
                }
                val sample = (buf[i] + (raw * env * amp * 30000.0)).toInt().coerceIn(-32767, 32767)
                buf[i] = sample.toShort()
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
                    addTone(960.0, 0.02 + i * 0.28, 0.13, "square", 0.65)
                    addTone(720.0, 0.16 + i * 0.28, 0.12, "square", 0.65)
                }
            }
            "door_chime", "notification" -> {
                addTone(587.3, 0.02, 0.28, "sine", 0.80)
                addTone(784.0, 0.24, 0.28, "sine", 0.85)
                addTone(1046.5, 0.46, 0.48, "sine", 0.90)
            }
            else -> { // classic_ring / ringtone
                for (i in 0 until 4) {
                    addTone(880.0, 0.02 + i * 0.19, 0.14, "triangle", 0.90)
                    addTone(1174.7, 0.09 + i * 0.19, 0.12, "triangle", 0.82)
                }
            }
        }
        return buf
    }

    private fun playCustomRing(style: String, durationMs: Int) {
        stopActiveRing()
        if (style == "silent") return
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val mode = audioManager?.mode ?: AudioManager.MODE_NORMAL
        if (mode == AudioManager.MODE_IN_CALL || mode == AudioManager.MODE_IN_COMMUNICATION) {
            return
        }
        val myGen = ringGeneration.incrementAndGet()
        val safeMs = durationMs.coerceIn(1500, 30000)
        val thread = Thread {
            val sampleRate = 22050
            val pcm = buildRingPatternPcm(style, sampleRate)
            if (ringGeneration.get() != myGen) return@Thread
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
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
                            AudioManager.STREAM_ALARM,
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
                    if (ringGeneration.get() != myGen) {
                        return@Thread
                    }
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
                    if (activeTrack === track) {
                        activeTrack = null
                    }
                }
                try {
                    track?.pause()
                    track?.flush()
                    track?.stop()
                } catch (_: Exception) {}
                try {
                    track?.release()
                } catch (_: Exception) {}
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
            }
        }
        thread.isDaemon = true
        thread.start()
    }

    override fun onDestroy() {
        RuvoRingService.stop(this)
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        RuvoRingEngine.ensureChannels(this)
        if (intent?.getBooleanExtra("ruvo_stop_ring", false) == true) {
            RuvoRingService.stop(this)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra("ruvo_stop_ring", false)) {
            RuvoRingService.stop(this)
        }
    }

    override fun onResume() {
        super.onResume()
        // If a lock-screen/background ring was playing and user opened the app, silence it immediately
        if (intent?.getBooleanExtra("ruvo_stop_ring", false) == true) {
            intent?.removeExtra("ruvo_stop_ring")
            RuvoRingService.stop(this)
        }
    }

    private fun ensureRuvoNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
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
        }
    }

    private fun showLocalAlert(id: Int, title: String, body: String) {
        ensureRuvoNotificationChannel()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingIntent = if (launchIntent != null) {
            PendingIntent.getActivity(
                this,
                id,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        } else null
        val builder = NotificationCompat.Builder(this, ORDERS_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_ruvo)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
        if (pendingIntent != null) {
            builder.setContentIntent(pendingIntent)
        }
        try {
            manager.notify(id, builder.build())
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not yet granted on Android 13+
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ruvo/notify")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> {
                        val title = call.argument<String>("title") ?: "RUVO"
                        val body = call.argument<String>("body") ?: ""
                        val id = call.argument<Int>("id") ?: (System.currentTimeMillis() % 100000).toInt()
                        RuvoRingEngine.showNotification(this, id, title, body)
                        result.success(null)
                    }
                    "playRing" -> {
                        val style = call.argument<String>("style") ?: "classic_ring"
                        val durationMs = call.argument<Int>("durationMs") ?: 10000
                        val dedupKey = call.argument<String>("dedupKey")
                        if (RuvoRingEngine.shouldTrigger(dedupKey)) {
                            RuvoRingEngine.play(this, style, durationMs)
                        }
                        result.success(null)
                    }
                    "stopRing" -> {
                        RuvoRingService.stop(this)
                        result.success(null)
                    }
                    "syncRingPrefs" -> {
                        val role = call.argument<String>("role") ?: "driver"
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        val style = call.argument<String>("style") ?: "classic_ring"
                        val durationSec = call.argument<Int>("durationSec") ?: 15
                        RuvoRingEngine.savePrefs(this, role, enabled, style, durationSec)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ruvo/directions")
            .setMethodCallHandler { call, result ->
                if (call.method == "openRoute") {
                    val rawStops = call.argument<List<Map<String, Any>>>("stops")
                    if (rawStops.isNullOrEmpty()) {
                        result.error("invalid_route", "No stops provided.", null)
                        return@setMethodCallHandler
                    }
                    val coords = mutableListOf<String>()
                    for (stop in rawStops) {
                        val lat = (stop["latitude"] as? Number)?.toDouble()
                        val lng = (stop["longitude"] as? Number)?.toDouble()
                        if (lat != null && lat in -90.0..90.0 && lng != null && lng in -180.0..180.0) {
                            coords.add("$lat,$lng")
                        }
                    }
                    if (coords.isEmpty()) {
                        result.error("invalid_route", "No valid delivery pins.", null)
                        return@setMethodCallHandler
                    }
                    // Google Maps mobile URL supports at most 9 waypoints + 1 destination (10 stops total)
                    val capped = if (coords.size > 10) coords.take(10) else coords
                    val builder = Uri.parse("https://www.google.com/maps/dir/")
                        .buildUpon()
                        .appendQueryParameter("api", "1")
                        .appendQueryParameter("destination", capped.last())
                        .appendQueryParameter("travelmode", "driving")
                        .appendQueryParameter("dir_action", "navigate")
                    if (capped.size > 1) {
                        builder.appendQueryParameter(
                            "waypoints",
                            capped.dropLast(1).joinToString("|")
                        )
                    }
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, builder.build()))
                        result.success(null)
                    } catch (error: android.content.ActivityNotFoundException) {
                        result.error("maps_unavailable", "No app could open directions.", null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "open" && call.method != "showPin") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val latitude = call.argument<Number>("latitude")?.toDouble()
                val longitude = call.argument<Number>("longitude")?.toDouble()
                if (latitude == null || latitude !in -90.0..90.0 ||
                    longitude == null || longitude !in -180.0..180.0
                ) {
                    result.error("invalid_pin", "The delivery pin is invalid.", null)
                    return@setMethodCallHandler
                }
                val url = if (call.method == "showPin") {
                    Uri.parse("https://www.google.com/maps/search/")
                        .buildUpon()
                        .appendQueryParameter("api", "1")
                        .appendQueryParameter("query", "$latitude,$longitude")
                        .build()
                } else Uri.parse("https://www.google.com/maps/dir/")
                    .buildUpon()
                    .appendQueryParameter("api", "1")
                    .appendQueryParameter("destination", "$latitude,$longitude")
                    .appendQueryParameter("travelmode", "driving")
                    .appendQueryParameter("dir_action", "navigate")
                    .build()
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, url))
                    result.success(null)
                } catch (error: android.content.ActivityNotFoundException) {
                    result.error("maps_unavailable", "No app could open directions.", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ruvo/contact")
            .setMethodCallHandler { call, result ->
                var rawPhone = (call.argument<String>("phone") ?: "")
                    .replace(Regex("[\\s\\-()]"), "")
                    .removePrefix("+")
                if (rawPhone.startsWith("0")) {
                    rawPhone = "94" + rawPhone.substring(1)
                } else if (rawPhone.length == 9 && rawPhone.startsWith("7")) {
                    rawPhone = "94$rawPhone"
                }
                if (!rawPhone.matches(Regex("^947[0-9]{8}$"))) {
                    result.error("invalid_phone", "Invalid phone number.", null)
                    return@setMethodCallHandler
                }
                val rawText = call.argument<String>("text")?.trim().orEmpty()
                val intent = when (call.method) {
                    "call" -> Intent(Intent.ACTION_DIAL, Uri.parse("tel:+$rawPhone"))
                    "whatsapp" -> {
                        val waUrl = if (rawText.isNotEmpty()) {
                            "https://wa.me/$rawPhone?text=${Uri.encode(rawText)}"
                        } else {
                            "https://wa.me/$rawPhone"
                        }
                        Intent(Intent.ACTION_VIEW, Uri.parse(waUrl))
                    }
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                try {
                    startActivity(intent)
                    result.success(null)
                } catch (error: android.content.ActivityNotFoundException) {
                    result.error("contact_unavailable", "No app available for this action.", null)
                }
            }
    }
}
