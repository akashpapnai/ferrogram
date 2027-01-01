package com.ferrogram.ferrogram

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Zero-UI trampoline target for the accent-themed launcher `<activity-alias>`
 * entries. Forwarding every launcher icon tap to `MainActivity` directly keeps
 * Android's `singleTask` matching locked to one component, preventing a second
 * `FlutterEngine` / TDLib client from spawning in the same process when the
 * launcher alias changes after a theme switch.
 */
class LauncherActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val targetIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
            intent?.extras?.let { putExtras(it) }
        }
        startActivity(targetIntent)
        finish()
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
