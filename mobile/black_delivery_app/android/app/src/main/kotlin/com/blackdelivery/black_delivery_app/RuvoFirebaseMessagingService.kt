package com.blackdelivery.black_delivery_app

import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

class RuvoFirebaseMessagingService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        val data = remoteMessage.data
        val type = data["type"] ?: ""
        val status = data["status"] ?: ""
        val orderId = data["order_id"] ?: ""
        val title = remoteMessage.notification?.title ?: data["title"] ?: "RUVO"
        val body = remoteMessage.notification?.body ?: data["body"] ?: ""

        val ringRole = when {
            type == "new_order" -> "driver"
            type == "order_status" && (status == "picked_up" || status == "delivered" || status == "arrived") -> "customer"
            else -> null
        }

        if (ringRole != null) {
            val dedupKey = if (orderId.isNotEmpty()) "${ringRole}_${orderId}_$status" else null
            if (RuvoRingEngine.isEnabled(applicationContext, ringRole)) {
                if (RuvoRingEngine.shouldTrigger(dedupKey)) {
                    val style = RuvoRingEngine.getStyle(applicationContext, ringRole)
                    val durationMs = RuvoRingEngine.getDurationMs(applicationContext, ringRole)
                    RuvoRingService.start(
                        applicationContext,
                        title = title,
                        body = if (body.isNotEmpty()) body else "Tap to open RUVO.",
                        style = style,
                        durationMs = durationMs
                    )
                }
            } else if (body.isNotEmpty()) {
                val notifId = orderId.toIntOrNull() ?: (System.currentTimeMillis() % 100000).toInt()
                RuvoRingEngine.showNotification(applicationContext, notifId, title, body)
            }
        } else if (remoteMessage.notification == null && body.isNotEmpty()) {
            // Data-only non-ring alert fallback
            val notifId = orderId.toIntOrNull() ?: (System.currentTimeMillis() % 100000).toInt()
            RuvoRingEngine.showNotification(applicationContext, notifId, title, body)
        }

        super.onMessageReceived(remoteMessage)
    }
}
