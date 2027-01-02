package com.ferrogram.ferrogram

import android.app.KeyguardManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.drawable.Icon
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.Log
import android.util.Rational
import android.view.DragEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import android.support.v4.media.session.MediaSessionCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.PlaybackStateCompat
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.HashMap
import java.util.LinkedHashSet
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG = "FerroGramDrop"
        private const val DROP_CHANNEL = "com.ferrogram.ferrogram/android_drop"
        private const val BIOMETRIC_CHANNEL = "com.ferrogram.ferrogram/biometrics"
        private const val MEDIA_CHANNEL = "com.ferrogram.ferrogram/media_session"
        private const val NOTIF_CHANNEL = "com.ferrogram.ferrogram/transfer_notification"
        private const val APP_RETAIN_CHANNEL = "com.ferrogram.ferrogram/app_retain"
        private const val APP_ICON_CHANNEL = "com.ferrogram.ferrogram/app_icon"
        private const val MEDIA_THUMB_CHANNEL = "com.ferrogram.ferrogram/media_thumbnail"
        private const val SCREEN_LOCK_CHANNEL = "com.ferrogram.ferrogram/screen_lock"
        private const val SHORTCUT_CHANNEL = "com.ferrogram.ferrogram/launcher_shortcuts"
        private const val CLIPBOARD_IMAGE_CHANNEL = "com.ferrogram.ferrogram/clipboard_image"
        private const val PIP_CHANNEL = "com.ferrogram.ferrogram/pip"
        private val ACCENT_NAMES = listOf(
            "amber",
            "ocean",
            "emerald",
            "violet",
            "rose",
            "teal"
        )
        private const val TRANSFER_CHANNEL_ID = "ferrogram_transfers"
        private const val TRANSFER_NOTIFICATION_ID = 4102
        private const val TRANSFER_COMPLETE_CHANNEL_ID = "ferrogram_transfer_complete"
        private const val TRANSFER_COMPLETE_NOTIFICATION_ID = 4104
        private const val MEDIA_CHANNEL_ID = "ferrogram_media"
        private const val MEDIA_NOTIFICATION_ID = 4103

        @Volatile
        private var mediaControlHandler: ((String, Long?) -> Unit)? = null

        fun dispatchMediaControl(command: String?, positionMs: Long?) {
            if (command != null) mediaControlHandler?.invoke(command, positionMs)
        }
    }

    private var dropChannel: MethodChannel? = null
    private var dropHandlerReady = false
    private var mediaSession: MediaSessionCompat? = null
    private var mediaChannel: MethodChannel? = null
    private var screenLockChannel: MethodChannel? = null
    private var pipChannel: MethodChannel? = null
    private var shortcutChannel: MethodChannel? = null
    private var shortcutChannelReady = false
    private var pendingShortcut: Map<String, String>? = null
    private var pendingAccentIcon: String? = null
    private val thumbnailExecutor = Executors.newFixedThreadPool(2)
    private var screenLockedSinceClear = false
    private var screenOffReceiverRegistered = false
    private val screenOffReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SCREEN_OFF) {
                screenLockedSinceClear = true
                runOnUiThread { screenLockChannel?.invokeMethod("onScreenLocked", null) }
            }
        }
    }
    private val pendingDroppedPaths = mutableListOf<String>()
    private val activeDragViews = mutableSetOf<Int>()
    private val activeEnteredViews = mutableSetOf<Int>()
    private var handledDropForCurrentDrag = false

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val shortcut = shortcutFromIntent(intent) ?: return
        if (shortcutChannelReady) {
            runOnUiThread { shortcutChannel?.invokeMethod("openShortcut", shortcut) }
        } else {
            pendingShortcut = shortcut
        }
    }

    private fun shortcutFromIntent(intent: Intent): Map<String, String>? {
        val action = intent.getStringExtra("ferrogram_shortcut_action") ?: return null
        return when (action) {
            "upload" -> mapOf("action" to "upload")
            "open_transfers" -> mapOf("action" to "open_transfers")
            "open_folder" -> intent.getStringExtra("ferrogram_folder_id")
                ?.takeIf { it.isNotBlank() }
                ?.let { mapOf("action" to "open_folder", "folderId" to it) }
            else -> null
        }
    }

    private val dropListener = View.OnDragListener { view, event ->
        val viewId = System.identityHashCode(view)
        when (event.action) {
            DragEvent.ACTION_DRAG_STARTED -> {
                val desc = event.clipDescription
                val accept = event.localState == null ||
                    desc == null ||
                    desc.mimeTypeCount > 0 ||
                    desc.hasMimeType(ClipDescription.MIMETYPE_TEXT_URILIST)
                if (accept) {
                    if (activeDragViews.isEmpty()) {
                        handledDropForCurrentDrag = false
                    }
                    activeDragViews.add(viewId)
                }
                accept
            }

            DragEvent.ACTION_DRAG_ENTERED -> {
                val wasEmpty = activeEnteredViews.isEmpty()
                activeEnteredViews.add(viewId)
                if (wasEmpty) {
                    runOnUiThread { dropChannel?.invokeMethod("onDragEntered", null) }
                }
                true
            }

            DragEvent.ACTION_DRAG_LOCATION -> true

            DragEvent.ACTION_DRAG_EXITED -> {
                activeEnteredViews.remove(viewId)
                if (activeEnteredViews.isEmpty()) {
                    runOnUiThread { dropChannel?.invokeMethod("onDragExited", null) }
                }
                true
            }

            DragEvent.ACTION_DRAG_ENDED -> {
                activeDragViews.remove(viewId)
                val hadEntered = activeEnteredViews.isNotEmpty()
                activeEnteredViews.remove(viewId)
                if (hadEntered && activeEnteredViews.isEmpty()) {
                    runOnUiThread { dropChannel?.invokeMethod("onDragExited", null) }
                }
                if (activeDragViews.isEmpty()) {
                    handledDropForCurrentDrag = false
                }
                true
            }

            DragEvent.ACTION_DROP -> {
                val hadEntered = activeEnteredViews.isNotEmpty()
                activeEnteredViews.clear()
                if (hadEntered) {
                    runOnUiThread { dropChannel?.invokeMethod("onDragExited", null) }
                }
                if (handledDropForCurrentDrag) {
                    return@OnDragListener true
                }
                handledDropForCurrentDrag = true

                val clipData = event.clipData
                if (clipData == null || clipData.itemCount == 0) {
                    Log.w(TAG, "ACTION_DROP received with empty clipData")
                    notifyDropError("No file data was included in the drop.")
                    return@OnDragListener false
                }

                val uris = extractDroppedUris(clipData)
                if (uris.isEmpty()) {
                    Log.w(
                        TAG,
                        "ACTION_DROP received ${clipData.itemCount} item(s) but no readable URIs"
                    )
                    notifyDropError("Could not read a file link from the dropped item.")
                    return@OnDragListener false
                }

                // Must be called synchronously on the UI thread during ACTION_DROP.
                val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    try {
                        requestDragAndDropPermissions(event)
                    } catch (e: Exception) {
                        Log.w(TAG, "requestDragAndDropPermissions failed", e)
                        null
                    }
                } else {
                    null
                }

                runOnUiThread {
                    dropChannel?.invokeMethod(
                        "onDropCopying",
                        mapOf("count" to uris.size)
                    )
                }

                Thread {
                    val copiedPaths = mutableListOf<String>()
                    var failedCount = 0
                    try {
                        val dropDir = File(cacheDir, "ferrogram_drops")
                        if (!dropDir.exists() && !dropDir.mkdirs()) {
                            Log.w(TAG, "Failed to create drop cache dir: ${dropDir.absolutePath}")
                            notifyDropError("Could not prepare temporary storage for dropped files.")
                            return@Thread
                        }

                        for (uri in uris) {
                            val copied = copyUriToCache(uri, dropDir)
                            if (copied != null) {
                                copiedPaths.add(copied)
                            } else {
                                failedCount++
                            }
                        }
                    } finally {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                            try {
                                permissions?.release()
                            } catch (_: Exception) {
                            }
                        }
                    }

                    if (copiedPaths.isNotEmpty()) {
                        deliverDroppedPaths(copiedPaths)
                    }
                    if (failedCount > 0) {
                        val msg = if (copiedPaths.isEmpty()) {
                            "Could not read the dropped ${if (failedCount == 1) "file" else "files"}. Try sharing instead."
                        } else {
                            "Skipped $failedCount dropped ${if (failedCount == 1) "file" else "files"} that could not be read."
                        }
                        notifyDropError(msg)
                    }
                }.start()
                true
            }

            else -> true
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BIOMETRIC_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> result.success(isBiometricAvailable())
                    "authenticate" -> {
                        val reason = call.argument<String>("reason") ?: "Unlock FerroGram"
                        authenticateBiometric(reason, result)
                    }
                    else -> result.notImplemented()
                }
            }

        mediaChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_CHANNEL
        ).also { channel ->
            configureMediaSession(channel)
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> updateMediaSession(call, result)
                    "clear" -> {
                        clearMediaSession()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_RETAIN_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "moveToBackground" -> {
                        moveTaskToBack(true)
                        result.success(null)
                    }
                    "shareFile" -> {
                        val filePath = call.argument<String>("path")
                        val mimeType = call.argument<String>("mimeType") ?: "*/*"
                        val title = call.argument<String>("title") ?: "Share file"
                        if (filePath.isNullOrBlank()) {
                            result.error("BAD_ARGS", "Missing file path", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val file = File(filePath)
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = mimeType
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(intent, title))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("SHARE_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        shortcutChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHORTCUT_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPendingShortcut" -> {
                        shortcutChannelReady = true
                        val shortcut = pendingShortcut ?: shortcutFromIntent(intent)
                        pendingShortcut = null
                        intent.removeExtra("ferrogram_shortcut_action")
                        intent.removeExtra("ferrogram_folder_id")
                        result.success(shortcut)
                    }
                    "updateShortcuts" -> updateLauncherShortcuts(call, result)
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_ICON_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setAccentIcon" -> {
                        val accent = call.argument<String>("accent")
                        if (accent == null || accent !in ACCENT_NAMES) {
                            result.error("BAD_ACCENT", "Unknown accent theme", null)
                            return@setMethodCallHandler
                        }
                        if (isAccentIconAlreadyActive(accent)) {
                            pendingAccentIcon = null
                        } else {
                            // Defer activity-alias toggling until onStop() so disabling
                            // the active launcher alias never kills the foreground app.
                            pendingAccentIcon = accent
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_THUMB_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "captureVideoThumbnail" -> {
                        val source = call.argument<String>("source")
                        val outputPath = call.argument<String>("outputPath")
                        val maxSize = (call.argument<Int>("maxSize") ?: 320).coerceIn(64, 1024)
                        val maxBytes = (call.argument<Int>("maxBytes") ?: (190 * 1024))
                            .coerceAtLeast(16 * 1024)
                        if (source.isNullOrBlank() || outputPath.isNullOrBlank()) {
                            result.error("BAD_ARGS", "Missing source or outputPath", null)
                            return@setMethodCallHandler
                        }
                        thumbnailExecutor.execute {
                            val dims = extractVideoThumbnailToFile(
                                source = source,
                                outputPath = outputPath,
                                maxSize = maxSize,
                                maxBytes = maxBytes
                            )
                            runOnUiThread {
                                if (dims != null) {
                                    result.success(
                                        mapOf(
                                            "width" to dims.first,
                                            "height" to dims.second
                                        )
                                    )
                                } else {
                                    result.success(null)
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIF_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateProgress" -> {
                        val title = call.argument<String>("title") ?: "FerroGram Transfer"
                        val text = call.argument<String>("text") ?: ""
                        val progress = (call.argument<Int>("progress") ?: 0).coerceIn(0, 100)
                        val indeterminate = call.argument<Boolean>("indeterminate") ?: false
                        showProgressNotification(title, text, progress, indeterminate)
                        result.success(null)
                    }
                    "notifyCompleted" -> {
                        val title = call.argument<String>("title") ?: "Transfer complete"
                        val text = call.argument<String>("text") ?: ""
                        try {
                            showCompletionNotification(title, text)
                            result.success(null)
                        } catch (e: SecurityException) {
                            Log.w(TAG, "Unable to show transfer completion notification", e)
                            result.error("NOTIFICATION_DENIED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DROP_CHANNEL)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "drainPendingDrops" -> {
                    dropHandlerReady = true
                    val drained = synchronized(pendingDroppedPaths) {
                        val copy = ArrayList(pendingDroppedPaths)
                        pendingDroppedPaths.clear()
                        copy
                    }
                    result.success(drained)
                }
                "detach" -> {
                    dropHandlerReady = false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        dropChannel = channel

        screenLockChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SCREEN_LOCK_CHANNEL
        ).also { lockChannel ->
            lockChannel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeScreenLocked" -> {
                        val keyguardManager =
                            getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                        val locked = screenLockedSinceClear ||
                            keyguardManager?.isKeyguardLocked == true
                        screenLockedSinceClear = false
                        result.success(locked)
                    }
                    "clearPending" -> {
                        screenLockedSinceClear = false
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        registerScreenOffReceiver()

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CLIPBOARD_IMAGE_CHANNEL
        ).setMethodCallHandler { call, result ->
            if (call.method == "readImage") {
                result.success(readClipboardImage())
            } else {
                result.notImplemented()
            }
        }

        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PIP_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPip" -> {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                            !packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                        ) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        try {
                            val num = (call.argument<Int>("numerator") ?: 16).coerceAtLeast(1)
                            val den = (call.argument<Int>("denominator") ?: 9).coerceAtLeast(1)
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(num, den))
                                .build()
                            result.success(enterPictureInPictureMode(params))
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun readClipboardImage(): Map<String, Any>? {
        return try {
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                ?: return null
            val clip = clipboard.primaryClip ?: return null
            if (clip.itemCount <= 0) return null
            val uri = clip.getItemAt(0).uri ?: return null
            val mime = contentResolver.getType(uri) ?: return null
            if (!mime.startsWith("image/")) return null
            contentResolver.openInputStream(uri)?.use { stream ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = stream.read(buf)
                    if (read <= 0) break
                    total += read
                    if (total > 20 * 1024 * 1024) return null
                    out.write(buf, 0, read)
                }
                val bytes = out.toByteArray()
                if (bytes.isEmpty()) null else mapOf("bytes" to bytes, "mimeType" to mime)
            }
        } catch (_: Exception) {
            null
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        runOnUiThread {
            pipChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
        }
    }

    private fun updateLauncherShortcuts(call: MethodCall, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N_MR1) {
            result.success(false)
            return
        }

        try {
            val shortcutManager = getSystemService(ShortcutManager::class.java)
            val shortcuts = mutableListOf<ShortcutInfo>()
            shortcuts += ShortcutInfo.Builder(this, "ferrogram-upload")
                .setShortLabel("Upload")
                .setLongLabel("Upload a file")
                .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                .setIntent(
                    Intent(this, MainActivity::class.java).apply {
                        action = "$packageName.SHORTCUT_UPLOAD"
                        putExtra("ferrogram_shortcut_action", "upload")
                    }
                )
                .build()

            val folders = call.argument<List<Map<String, String>>>("folders")
                .orEmpty()
                .take(3)
            for (folder in folders) {
                val id = folder["id"]?.takeIf { it.isNotBlank() } ?: continue
                val title = folder["title"]?.takeIf { it.isNotBlank() } ?: "Folder"
                shortcuts += ShortcutInfo.Builder(this, "ferrogram-folder-$id")
                    .setShortLabel(title.take(10))
                    .setLongLabel(title)
                    .setIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                    .setIntent(
                        Intent(this, MainActivity::class.java).apply {
                            action = "$packageName.SHORTCUT_FOLDER"
                            putExtra("ferrogram_shortcut_action", "open_folder")
                            putExtra("ferrogram_folder_id", id)
                        }
                    )
                    .build()
            }

            shortcutManager.setDynamicShortcuts(shortcuts)
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "Could not update launcher shortcuts", e)
            result.error("SHORTCUT_UPDATE_FAILED", e.message, null)
        }
    }

    private fun registerScreenOffReceiver() {
        if (screenOffReceiverRegistered) return
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(screenOffReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(screenOffReceiver, filter)
        }
        screenOffReceiverRegistered = true
    }

    private fun unregisterScreenOffReceiver() {
        if (!screenOffReceiverRegistered) return
        try {
            unregisterReceiver(screenOffReceiver)
        } catch (_: Exception) {
        }
        screenOffReceiverRegistered = false
    }

    private fun configureMediaSession(channel: MethodChannel) {
        mediaSession?.release()
        mediaSession = MediaSessionCompat(this, "FerroGramMedia").apply {
            setCallback(object : MediaSessionCompat.Callback() {
                override fun onPlay() = sendMediaCommand("play")
                override fun onPause() = sendMediaCommand("pause")
                override fun onSkipToNext() = sendMediaCommand("next")
                override fun onSkipToPrevious() = sendMediaCommand("previous")
                override fun onSeekTo(position: Long) =
                    sendMediaCommand("seekTo", position)
            })
        }
        mediaControlHandler = { command, position ->
            sendMediaCommand(command, position)
        }
        createMediaNotificationChannel()
    }

    private fun sendMediaCommand(command: String, positionMs: Long? = null) {
        val args = positionMs?.let { mapOf("positionMs" to it) }
        runOnUiThread { mediaChannel?.invokeMethod(command, args) }
    }

    private fun updateMediaSession(call: MethodCall, result: MethodChannel.Result) {
        val title = call.argument<String>("title")
        if (title.isNullOrBlank()) {
            result.error("BAD_ARGS", "Missing media title", null)
            return
        }
        val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L)
            .coerceAtLeast(0L)
        val durationMs = (call.argument<Number>("durationMs")?.toLong() ?: 0L)
            .coerceAtLeast(0L)
        val isPlaying = call.argument<Boolean>("playing") ?: false
        val hasPrevious = call.argument<Boolean>("hasPrevious") ?: false
        val hasNext = call.argument<Boolean>("hasNext") ?: false
        val session = mediaSession
        if (session == null) {
            result.error("NO_MEDIA_SESSION", "Media session is unavailable", null)
            return
        }

        session.setMetadata(
            MediaMetadataCompat.Builder()
                .putString(MediaMetadataCompat.METADATA_KEY_TITLE, title)
                .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, "FerroGram")
                .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, durationMs)
                .build()
        )
        var actions = PlaybackStateCompat.ACTION_PLAY or
            PlaybackStateCompat.ACTION_PAUSE or
            PlaybackStateCompat.ACTION_PLAY_PAUSE or
            PlaybackStateCompat.ACTION_SEEK_TO
        if (hasPrevious) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS
        if (hasNext) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_NEXT
        session.setPlaybackState(
            PlaybackStateCompat.Builder()
                .setActions(actions)
                .setState(
                    if (isPlaying) PlaybackStateCompat.STATE_PLAYING
                    else PlaybackStateCompat.STATE_PAUSED,
                    positionMs,
                    if (isPlaying) 1f else 0f,
                    SystemClock.elapsedRealtime()
                )
                .build()
        )
        session.isActive = true
        try {
            showMediaNotification(title, isPlaying, hasPrevious, hasNext)
            result.success(null)
        } catch (e: SecurityException) {
            Log.w(TAG, "Unable to show media notification", e)
            result.error("NOTIFICATION_DENIED", e.message, null)
        }
    }

    private fun createMediaNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        manager.createNotificationChannel(
            android.app.NotificationChannel(
                MEDIA_CHANNEL_ID,
                "Media playback",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Currently playing media"
                setShowBadge(false)
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            }
        )
    }

    private fun showMediaNotification(
        title: String,
        isPlaying: Boolean,
        hasPrevious: Boolean,
        hasNext: Boolean
    ) {
        val session = mediaSession ?: return
        val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val actions = mutableListOf<NotificationCompat.Action>()
        if (hasPrevious) {
            actions.add(
                NotificationCompat.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "Previous",
                    mediaActionIntent("previous", 2, pendingIntentFlags)
                ).build()
            )
        }
        actions.add(
            NotificationCompat.Action.Builder(
                if (isPlaying) android.R.drawable.ic_media_pause
                else android.R.drawable.ic_media_play,
                if (isPlaying) "Pause" else "Play",
                mediaActionIntent(if (isPlaying) "pause" else "play", 3, pendingIntentFlags)
            ).build()
        )
        if (hasNext) {
            actions.add(
                NotificationCompat.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "Next",
                    mediaActionIntent("next", 4, pendingIntentFlags)
                ).build()
            )
        }
        val builder = NotificationCompat.Builder(this, MEDIA_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText("FerroGram")
            .setContentIntent(
                PendingIntent.getActivity(this, 1, launchIntent, pendingIntentFlags)
            )
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setOnlyAlertOnce(true)
            .setOngoing(isPlaying)
            .setSilent(true)
        actions.forEach { builder.addAction(it) }
        val compactActions = IntArray(actions.size.coerceAtMost(3)) { it }
        val notification = builder
            .setStyle(
                androidx.media.app.NotificationCompat.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(*compactActions)
            )
            .build()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        manager.notify(MEDIA_NOTIFICATION_ID, notification)
    }

    private fun mediaActionIntent(command: String, requestCode: Int, flags: Int): PendingIntent {
        val intent = Intent(this, MediaControlReceiver::class.java)
            .setAction("com.ferrogram.ferrogram.MEDIA_CONTROL")
            .putExtra("command", command)
        return PendingIntent.getBroadcast(this, requestCode, intent, flags)
    }

    private fun clearMediaSession() {
        mediaSession?.apply {
            isActive = false
            setMetadata(null)
            setPlaybackState(null)
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        manager?.cancel(MEDIA_NOTIFICATION_ID)
    }

    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) {
            applyPendingAccentIcon()
        }
    }

    override fun onDestroy() {
        if (!isChangingConfigurations) {
            applyPendingAccentIcon()
        }
        thumbnailExecutor.shutdown()
        unregisterScreenOffReceiver()
        screenLockChannel = null
        clearMediaSession()
        mediaSession?.release()
        mediaSession = null
        mediaChannel = null
        mediaControlHandler = null
        super.onDestroy()
    }

    private fun accentAliasComponent(name: String): ComponentName =
        ComponentName(
            this,
            "$packageName.MainActivity${name.replaceFirstChar { it.uppercase() }}"
        )

    private fun isAliasEnabled(name: String): Boolean {
        return try {
            val state = packageManager.getComponentEnabledSetting(accentAliasComponent(name))
            state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (state == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT && name == "amber")
        } catch (_: Throwable) {
            false
        }
    }

    private fun isAccentIconAlreadyActive(targetAccent: String): Boolean {
        return ACCENT_NAMES.all { name ->
            if (name == targetAccent) isAliasEnabled(name) else !isAliasEnabled(name)
        }
    }

    private fun applyPendingAccentIcon() {
        val targetAccent = pendingAccentIcon ?: return
        pendingAccentIcon = null
        if (isAccentIconAlreadyActive(targetAccent)) return
        try {
            // Enable the new alias FIRST so the app always has an active launcher component.
            val targetAlias = accentAliasComponent(targetAccent)
            val targetState = packageManager.getComponentEnabledSetting(targetAlias)
            if (targetState != PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                packageManager.setComponentEnabledSetting(
                    targetAlias,
                    PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                    PackageManager.DONT_KILL_APP
                )
            }
            for (name in ACCENT_NAMES) {
                if (name == targetAccent) continue
                val alias = accentAliasComponent(name)
                val state = packageManager.getComponentEnabledSetting(alias)
                if (state != PackageManager.COMPONENT_ENABLED_STATE_DISABLED) {
                    packageManager.setComponentEnabledSetting(
                        alias,
                        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                        PackageManager.DONT_KILL_APP
                    )
                }
            }
        } catch (e: Throwable) {
            Log.e(TAG, "Could not update launcher icon for accent $targetAccent", e)
        }
    }

    private fun extractVideoThumbnailToFile(
        source: String,
        outputPath: String,
        maxSize: Int,
        maxBytes: Int
    ): Pair<Int, Int>? {
        val retriever = MediaMetadataRetriever()
        var bitmap: Bitmap? = null
        var tempFile: File? = null
        return try {
            when {
                source.startsWith("http://", ignoreCase = true) ||
                    source.startsWith("https://", ignoreCase = true) -> {
                    retriever.setDataSource(source, HashMap<String, String>())
                }
                source.startsWith("content://", ignoreCase = true) -> {
                    retriever.setDataSource(this, Uri.parse(source))
                }
                source.startsWith("file://", ignoreCase = true) -> {
                    val filePath = Uri.parse(source).path ?: return null
                    retriever.setDataSource(filePath)
                }
                else -> {
                    retriever.setDataSource(source)
                }
            }

            // Try ~1s first to skip black intro frames, then fall back to any sync frame.
            val candidateTimesUs = longArrayOf(1_000_000L, -1L)
            for (timeUs in candidateTimesUs) {
                bitmap = try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                        retriever.getScaledFrameAtTime(
                            timeUs,
                            MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                            maxSize,
                            maxSize
                        )
                    } else {
                        retriever.getFrameAtTime(
                            timeUs,
                            MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                        )
                    }
                } catch (_: Throwable) {
                    null
                }
                if (bitmap != null) break
            }

            val raw = bitmap ?: return null
            val longest = maxOf(raw.width, raw.height)
            val scaled = if (longest > maxSize && longest > 0) {
                val scale = maxSize.toFloat() / longest.toFloat()
                val targetW = maxOf(1, (raw.width * scale).toInt())
                val targetH = maxOf(1, (raw.height * scale).toInt())
                Bitmap.createScaledBitmap(raw, targetW, targetH, true).also {
                    if (it !== raw) raw.recycle()
                }
            } else {
                raw
            }
            bitmap = scaled

            val outFile = File(outputPath)
            outFile.parentFile?.mkdirs()
            val qualities = intArrayOf(80, 62, 45, 30)
            var jpegBytes: ByteArray? = null
            for (quality in qualities) {
                val baos = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, quality, baos)
                val candidate = baos.toByteArray()
                if (candidate.isNotEmpty() && candidate.size <= maxBytes) {
                    jpegBytes = candidate
                    break
                }
                if (quality == qualities.last() && candidate.isNotEmpty()) {
                    jpegBytes = candidate
                }
            }
            val finalBytes = jpegBytes ?: return null
            tempFile = File(outFile.parentFile, "${outFile.name}.tmp")
            FileOutputStream(tempFile).use { it.write(finalBytes) }
            if (!tempFile.renameTo(outFile)) {
                tempFile.copyTo(outFile, overwrite = true)
                tempFile.delete()
            }
            tempFile = null
            Pair(scaled.width, scaled.height)
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to capture video thumbnail for $source", e)
            try {
                tempFile?.delete()
            } catch (_: Throwable) {
            }
            null
        } finally {
            try {
                bitmap?.recycle()
            } catch (_: Throwable) {
            }
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
        }
    }

    override fun onPostCreate(savedInstanceState: Bundle?) {
        super.onPostCreate(savedInstanceState)
        // Re-apply after plugin onAttachedToActivity hooks (e.g. desktop_drop)
        // so our Android drop handler owns drag events cleanly.
        window.decorView.post { attachDropListener() }
    }

    override fun onResume() {
        super.onResume()
        window.decorView.post { attachDropListener() }
    }

    private fun attachDropListener() {
        val decor = window?.decorView ?: return
        decor.setOnDragListener(dropListener)
        val content = decor.findViewById<View>(android.R.id.content)
        if (content != null) {
            content.setOnDragListener(dropListener)
            attachDropListenerToFlutterViews(content)
        }
    }

    private fun attachDropListenerToFlutterViews(root: View) {
        val className = root.javaClass.name
        if (className.contains("FlutterView") ||
            className.contains("FlutterSurfaceView") ||
            className.contains("FlutterTextureView")
        ) {
            root.setOnDragListener(dropListener)
        }
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                attachDropListenerToFlutterViews(root.getChildAt(i))
            }
        }
    }

    private fun deliverDroppedPaths(paths: List<String>) {
        runOnUiThread {
            if (dropHandlerReady && dropChannel != null) {
                dropChannel?.invokeMethod("onFilesDropped", paths)
            } else {
                synchronized(pendingDroppedPaths) {
                    pendingDroppedPaths.addAll(paths)
                }
            }
        }
    }

    private fun notifyDropError(message: String) {
        runOnUiThread {
            if (dropHandlerReady && dropChannel != null) {
                dropChannel?.invokeMethod("onDropError", message)
            }
        }
    }

    private fun extractDroppedUris(clipData: ClipData): List<Uri> {
        val unique = LinkedHashSet<Uri>()
        for (i in 0 until clipData.itemCount) {
            val item = clipData.getItemAt(i)
            item.uri?.let { unique.add(it) }

            val intent = item.intent
            if (intent != null) {
                intent.data?.let { unique.add(it) }
                val nestedClip = intent.clipData
                if (nestedClip != null) {
                    for (j in 0 until nestedClip.itemCount) {
                        nestedClip.getItemAt(j).uri?.let { unique.add(it) }
                    }
                }
            }

            if (item.uri == null && item.intent?.data == null) {
                val rawText = item.text?.toString()?.trim()
                if (!rawText.isNullOrEmpty() &&
                    (rawText.startsWith("content://") || rawText.startsWith("file://"))
                ) {
                    try {
                        unique.add(Uri.parse(rawText))
                    } catch (_: Exception) {
                    }
                }
            }
        }
        return unique.toList()
    }

    private fun isBiometricAvailable(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bm = getSystemService(BiometricManager::class.java) ?: return false
                bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) ==
                    BiometricManager.BIOMETRIC_SUCCESS
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val bm = getSystemService(BiometricManager::class.java) ?: return false
                @Suppress("DEPRECATION")
                bm.canAuthenticate() == BiometricManager.BIOMETRIC_SUCCESS
            } else {
                packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun authenticateBiometric(reason: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P || !isBiometricAvailable()) {
            result.success(false)
            return
        }
        val replied = AtomicBoolean(false)
        fun reply(ok: Boolean) {
            if (replied.compareAndSet(false, true)) {
                runOnUiThread { result.success(ok) }
            }
        }
        try {
            val prompt = BiometricPrompt.Builder(this)
                .setTitle("Unlock FerroGram")
                .setSubtitle(reason)
                .setNegativeButton("Use PIN", mainExecutor) { _, _ -> reply(false) }
                .build()
            prompt.authenticate(
                CancellationSignal(),
                mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(
                        authResult: BiometricPrompt.AuthenticationResult?
                    ) {
                        reply(true)
                    }

                    override fun onAuthenticationFailed() {
                        // Allow retry until user cancels or succeeds.
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        reply(false)
                    }
                }
            )
        } catch (e: Exception) {
            Log.w(TAG, "BiometricPrompt failed", e)
            reply(false)
        }
    }

    private fun showProgressNotification(
        title: String,
        text: String,
        progress: Int,
        indeterminate: Boolean
    ) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            val launchIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(
                this,
                0,
                launchIntent,
                pendingIntentFlags
            )

            val notification = NotificationCompat.Builder(this, TRANSFER_CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(text)
                .setOnlyAlertOnce(true)
                .setOngoing(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setContentIntent(pendingIntent)
                .setProgress(100, if (indeterminate) 0 else progress, indeterminate)
                .build()
            nm.notify(TRANSFER_NOTIFICATION_ID, notification)
        } catch (_: Exception) {
        }
    }

    private fun showCompletionNotification(title: String, text: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                android.app.NotificationChannel(
                    TRANSFER_COMPLETE_CHANNEL_ID,
                    "Transfer completion",
                    NotificationManager.IMPORTANCE_DEFAULT
                ).apply {
                    description = "Completed upload and download notifications"
                }
            )
        }

        val pendingIntentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val openTransfersIntent = Intent(this, MainActivity::class.java).apply {
            action = "$packageName.OPEN_TRANSFERS"
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("ferrogram_shortcut_action", "open_transfers")
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            TRANSFER_COMPLETE_NOTIFICATION_ID,
            openTransfersIntent,
            pendingIntentFlags
        )
        val dismissIntent = Intent(this, TransferNotificationReceiver::class.java).apply {
            action = TransferNotificationReceiver.ACTION_DISMISS
        }
        val dismissPendingIntent = PendingIntent.getBroadcast(
            this,
            TRANSFER_COMPLETE_NOTIFICATION_ID,
            dismissIntent,
            pendingIntentFlags
        )

        val notification = NotificationCompat.Builder(this, TRANSFER_COMPLETE_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setAutoCancel(true)
            .setContentIntent(contentIntent)
            .addAction(
                NotificationCompat.Action.Builder(
                    android.R.drawable.ic_menu_view,
                    "Open transfers",
                    contentIntent
                ).build()
            )
            .addAction(
                NotificationCompat.Action.Builder(
                    android.R.drawable.ic_menu_close_clear_cancel,
                    "Dismiss",
                    dismissPendingIntent
                ).build()
            )
            .build()
        manager.notify(TRANSFER_COMPLETE_NOTIFICATION_ID, notification)
    }

    private fun copyUriToCache(uri: Uri, dropDir: File): String? {
        var target: File? = null
        return try {
            val rawName = resolveDisplayName(uri)
            val safeName = rawName.replace(Regex("""[\\/:*?"<>|]"""), "_").trim()
                .ifEmpty { "dropped_${System.currentTimeMillis()}" }
            val outFile = uniqueTargetFile(dropDir, safeName)
            target = outFile

            if (uri.scheme == "file" && uri.path != null) {
                File(uri.path!!).inputStream().use { src ->
                    FileOutputStream(outFile).use { dst ->
                        src.copyTo(dst)
                    }
                }
                return outFile.absolutePath
            }

            val directStream = try {
                contentResolver.openInputStream(uri)
            } catch (e: Exception) {
                Log.w(TAG, "openInputStream failed for $uri, trying typed asset fd", e)
                null
            }

            if (directStream != null) {
                directStream.use { src ->
                    FileOutputStream(outFile).use { dst ->
                        src.copyTo(dst)
                    }
                }
                return outFile.absolutePath
            }

            // Fallback for virtual documents (e.g. cloud providers).
            val streamTypes = try {
                contentResolver.getStreamTypes(uri, "*/*")
            } catch (e: Exception) {
                Log.w(TAG, "getStreamTypes failed for $uri", e)
                null
            }
            val streamType = streamTypes?.firstOrNull()
            if (streamType == null) {
                Log.w(TAG, "No readable stream available for dropped URI: $uri")
                outFile.delete()
                return null
            }

            val afd = contentResolver.openTypedAssetFileDescriptor(uri, streamType, null)
            if (afd == null) {
                Log.w(TAG, "openTypedAssetFileDescriptor returned null for $uri ($streamType)")
                outFile.delete()
                return null
            }

            afd.use { descriptor ->
                descriptor.createInputStream().use { src ->
                    FileOutputStream(outFile).use { dst ->
                        src.copyTo(dst)
                    }
                }
            }
            outFile.absolutePath
        } catch (e: Exception) {
            Log.w(TAG, "Failed to copy dropped URI: $uri", e)
            try {
                target?.delete()
            } catch (_: Exception) {
            }
            null
        }
    }

    private fun safeMimeType(uri: Uri): String? {
        return try {
            contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveDisplayName(uri: Uri): String {
        if (uri.scheme == "content") {
            try {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) {
                            val name = cursor.getString(idx)
                            if (!name.isNullOrBlank()) return name
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }

        val lastSegment = uri.lastPathSegment?.substringAfterLast('/')
        if (!lastSegment.isNullOrBlank()) {
            return if (lastSegment.contains('.')) {
                lastSegment
            } else {
                val ext = MimeTypeMap.getSingleton()
                    .getExtensionFromMimeType(safeMimeType(uri))
                if (!ext.isNullOrBlank()) "$lastSegment.$ext" else lastSegment
            }
        }

        val ext = MimeTypeMap.getSingleton()
            .getExtensionFromMimeType(safeMimeType(uri))
        return if (!ext.isNullOrBlank()) {
            "dropped_${System.currentTimeMillis()}.$ext"
        } else {
            "dropped_${System.currentTimeMillis()}"
        }
    }

    private fun uniqueTargetFile(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate

        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var counter = 1
        while (candidate.exists()) {
            candidate = File(dir, "$stem ($counter)$ext")
            counter++
        }
        return candidate
    }
}
