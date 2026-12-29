package com.ferrogram.ferrogram

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class MediaControlReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != "com.ferrogram.ferrogram.MEDIA_CONTROL") return
        MainActivity.dispatchMediaControl(
            intent.getStringExtra("command"),
            intent.getLongExtra("positionMs", -1L).takeIf { it >= 0L }
        )
    }
}
