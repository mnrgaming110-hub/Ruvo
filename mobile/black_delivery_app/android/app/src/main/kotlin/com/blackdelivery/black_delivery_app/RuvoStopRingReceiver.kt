package com.blackdelivery.black_delivery_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class RuvoStopRingReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_STOP_RING = "com.blackdelivery.black_delivery_app.ACTION_STOP_RING"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        RuvoRingService.stop(context)
    }
}
