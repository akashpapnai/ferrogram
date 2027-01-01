package com.ferrogram.ferrogram

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable

/**
 * Zero-UI trampoline for incoming `ACTION_SEND` / `ACTION_SEND_MULTIPLE` share
 * intents.
 *
 * Some apps (including Telegram, WhatsApp, and browsers) launch share targets
 * inside their own task or with `FLAG_ACTIVITY_NEW_DOCUMENT` /
 * `FLAG_ACTIVITY_MULTIPLE_TASK`, which can bypass `singleTask` and spawn a
 * second `MainActivity` / `FlutterEngine` inside the same process—causing
 * TDLib to abort with `SIGABRT` (`Receive must not be called simultaneously
 * from two different threads`).
 *
 * Absorbing those flags here and forwarding directly to `MainActivity` keeps
 * FerroGram strictly single-instance while preserving URI read permissions.
 */
class ShareReceiverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val incoming = intent
        if (incoming != null) {
            val forwarded = Intent(this, MainActivity::class.java).apply {
                action = incoming.action
                setDataAndType(incoming.data, incoming.type)
                incoming.extras?.let { putExtras(it) }
                // Explicit flags drop FLAG_ACTIVITY_MULTIPLE_TASK and
                // FLAG_ACTIVITY_NEW_DOCUMENT while preserving URI read access.
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_GRANT_READ_URI_PERMISSION

                val clip = incoming.clipData ?: buildClipDataFromExtras(incoming)
                if (clip != null) {
                    clipData = clip
                }
            }
            startActivity(forwarded)
        }
        finish()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_OPEN, 0, 0)
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }

    private fun buildClipDataFromExtras(intent: Intent): ClipData? {
        val uris = mutableListOf<Uri>()
        try {
            when (intent.action) {
                Intent.ACTION_SEND -> {
                    intent.parcelableExtraCompat<Uri>(Intent.EXTRA_STREAM)
                        ?.let(uris::add)
                }
                Intent.ACTION_SEND_MULTIPLE -> {
                    intent.parcelableArrayListExtraCompat<Uri>(Intent.EXTRA_STREAM)
                        ?.let(uris::addAll)
                }
            }
        } catch (_: Throwable) {
            return null
        }
        if (uris.isEmpty()) return null
        val mime = intent.type ?: "*/*"
        val clip = ClipData.newUri(contentResolver, "shared_file", uris.first())
        for (i in 1 until uris.size) {
            clip.addItem(ClipData.Item(uris[i]))
        }
        // Keep MIME hint consistent for single/multiple streams.
        if (clip.description.mimeTypeCount == 0) {
            return ClipData(
                incomingLabel(mime),
                arrayOf(mime),
                ClipData.Item(uris.first()),
            ).apply {
                for (i in 1 until uris.size) {
                    addItem(ClipData.Item(uris[i]))
                }
            }
        }
        return clip
    }

    private fun incomingLabel(mime: String): String =
        if (mime.startsWith("audio/")) "shared_audio" else "shared_file"

    private inline fun <reified T : Parcelable> Intent.parcelableExtraCompat(
        key: String,
    ): T? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelableExtra(key, T::class.java)
    } else {
        @Suppress("DEPRECATION")
        getParcelableExtra(key) as? T
    }

    private inline fun <reified T : Parcelable> Intent.parcelableArrayListExtraCompat(
        key: String,
    ): ArrayList<T>? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelableArrayListExtra(key, T::class.java)
    } else {
        @Suppress("DEPRECATION")
        getParcelableArrayListExtra(key)
    }
}
