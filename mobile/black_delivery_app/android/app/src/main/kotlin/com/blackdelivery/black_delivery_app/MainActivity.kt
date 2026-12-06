package com.blackdelivery.black_delivery_app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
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
        setIntent(intent)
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
                            RuvoRingService.stop(this)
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
