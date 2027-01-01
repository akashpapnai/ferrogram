package com.ferrogram.ferrogram

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.NotificationManager

class TransferNotificationReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_DISMISS = "com.ferrogram.ferrogram.DISMISS_TRANSFER_NOTIFICATION"
        private const val NOTIFICATION_ID = 4104
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_DISMISS) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE)
            as? NotificationManager ?: return
        manager.cancel(NOTIFICATION_ID)
    }
}
