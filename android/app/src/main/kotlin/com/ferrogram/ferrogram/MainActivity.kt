package com.ferrogram.ferrogram

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipDescription
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.view.DragEvent
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val DROP_CHANNEL = "com.ferrogram.ferrogram/android_drop"
        private const val NOTIF_CHANNEL = "com.ferrogram.ferrogram/transfer_notification"
        private const val APP_RETAIN_CHANNEL = "com.ferrogram.ferrogram/app_retain"
        private const val TRANSFER_CHANNEL_ID = "ferrogram_transfers"
        private const val TRANSFER_NOTIFICATION_ID = 4102
    }

    private var dropChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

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
                    else -> result.notImplemented()
                }
            }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DROP_CHANNEL)
        dropChannel = channel

        window.decorView.setOnDragListener { _, event ->
            when (event.action) {
                DragEvent.ACTION_DRAG_STARTED -> {
                    val desc = event.clipDescription
                    // Accept any drag that could carry files/images/videos/URIs.
                    desc == null ||
                        desc.mimeTypeCount > 0 ||
                        desc.hasMimeType(ClipDescription.MIMETYPE_TEXT_URILIST)
                }

                DragEvent.ACTION_DRAG_ENTERED -> {
                    runOnUiThread { dropChannel?.invokeMethod("onDragEntered", null) }
                    true
                }

                DragEvent.ACTION_DRAG_EXITED,
                DragEvent.ACTION_DRAG_ENDED -> {
                    runOnUiThread { dropChannel?.invokeMethod("onDragExited", null) }
                    true
                }

                DragEvent.ACTION_DROP -> {
                    runOnUiThread { dropChannel?.invokeMethod("onDragExited", null) }
                    val clipData = event.clipData ?: return@setOnDragListener false
                    val uris = mutableListOf<Uri>()
                    for (i in 0 until clipData.itemCount) {
                        clipData.getItemAt(i).uri?.let { uris.add(it) }
                    }
                    if (uris.isEmpty()) return@setOnDragListener false

                    val permissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        requestDragAndDropPermissions(event)
                    } else {
                        null
                    }

                    Thread {
                        val copiedPaths = mutableListOf<String>()
                        try {
                            val dropDir = File(cacheDir, "ferrogram_drops")
                            if (!dropDir.exists()) dropDir.mkdirs()

                            for (uri in uris) {
                                copyUriToCache(uri, dropDir)?.let { copiedPaths.add(it) }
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
                            runOnUiThread {
                                dropChannel?.invokeMethod("onFilesDropped", copiedPaths)
                            }
                        }
                    }.start()
                    true
                }

                else -> true
            }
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
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(this, 0, launchIntent, flags)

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

    private fun copyUriToCache(uri: Uri, dropDir: File): String? {
        return try {
            val rawName = resolveDisplayName(uri)
            val safeName = rawName.replace(Regex("""[\\/:*?"<>|]"""), "_")
            val target = uniqueTargetFile(dropDir, safeName)

            val input = if (uri.scheme == "file" && uri.path != null) {
                File(uri.path!!).inputStream()
            } else {
                contentResolver.openInputStream(uri) ?: return null
            }

            input.use { src ->
                FileOutputStream(target).use { dst ->
                    src.copyTo(dst)
                }
            }
            target.absolutePath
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
                    .getExtensionFromMimeType(contentResolver.getType(uri))
                if (!ext.isNullOrBlank()) "$lastSegment.$ext" else lastSegment
            }
        }

        val ext = MimeTypeMap.getSingleton()
            .getExtensionFromMimeType(contentResolver.getType(uri))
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
