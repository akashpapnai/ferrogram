package com.kasem.receive_sharing_intent

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.media.MediaMetadataRetriever.METADATA_KEY_DURATION
import android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Parcelable
import android.os.Build
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry.NewIntentListener
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.URLConnection
import java.util.LinkedHashSet
import java.util.concurrent.Executors

private const val MESSAGES_CHANNEL = "receive_sharing_intent/messages"
private const val EVENTS_CHANNEL_MEDIA = "receive_sharing_intent/events-media"
private const val EVENTS_CHANNEL_TEXT = "receive_sharing_intent/events-text"

class ReceiveSharingIntentPlugin : FlutterPlugin, ActivityAware, MethodCallHandler,
        EventChannel.StreamHandler, NewIntentListener {

    @Volatile
    private var initialMedia: JSONArray? = null
    @Volatile
    private var latestMedia: JSONArray? = null

    private var eventSinkMedia: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val shareExecutor = Executors.newSingleThreadExecutor()

    private var binding: ActivityPluginBinding? = null
    private lateinit var applicationContext: Context

    private fun setupCallbackChannels(binaryMessenger: BinaryMessenger) {
        val mChannel = MethodChannel(binaryMessenger, MESSAGES_CHANNEL)
        mChannel.setMethodCallHandler(this)

        val eChannelMedia = EventChannel(binaryMessenger, EVENTS_CHANNEL_MEDIA)
        eChannelMedia.setStreamHandler(this)

        val eChannelText = EventChannel(binaryMessenger, EVENTS_CHANNEL_TEXT)
        eChannelText.setStreamHandler(this)
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        applicationContext = binding.applicationContext
        setupCallbackChannels(binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        eventSinkMedia = null
        shareExecutor.shutdown()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSinkMedia = events
    }

    override fun onCancel(arguments: Any?) {
        eventSinkMedia = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "getInitialMedia" -> result.success(initialMedia?.toString())
            "reset" -> {
                initialMedia = null
                latestMedia = null
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun isShareIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        return intent.action == Intent.ACTION_SEND ||
            intent.action == Intent.ACTION_SEND_MULTIPLE ||
            intent.action == Intent.ACTION_VIEW
    }

    private fun handleIntent(intent: Intent?, initial: Boolean): Boolean {
        if (intent == null || !isShareIntent(intent)) return false
        val effectiveType = intent.type
            ?: intent.clipData?.description?.let { desc ->
                if (desc.mimeTypeCount > 0) desc.getMimeType(0) else null
            }

        // Snapshot URIs/extras on the UI thread while temporary URI permissions
        // granted by the sending app are guaranteed to be attached to this intent.
        val isMediaShare = effectiveType != null && (
            intent.action == Intent.ACTION_VIEW ||
                intent.action == Intent.ACTION_SEND ||
                intent.action == Intent.ACTION_SEND_MULTIPLE
            )
        val isUrlView = !isMediaShare &&
            intent.action == Intent.ACTION_VIEW &&
            !intent.dataString.isNullOrBlank()

        if (!isMediaShare && !isUrlView) {
            return false
        }

        if (isUrlView) {
            val value = JSONArray(
                listOf(
                    JSONObject()
                        .put("path", intent.dataString)
                        .put("type", MediaType.URL.value)
                )
            )
            deliverMedia(value, initial)
            return true
        }

        val itemsToRead = extractShareItems(intent, effectiveType)
        if (itemsToRead.isEmpty()) {
            val empty = JSONArray()
            deliverMedia(empty, initial)
            return true
        }

        // Copy content URIs and read metadata off the main thread to avoid ANRs
        // and foreground crashes when sharing into an already-open app.
        shareExecutor.execute {
            val resultArray = JSONArray()
            try {
                for (entry in itemsToRead) {
                    try {
                        toJsonObject(entry.uri, entry.text, entry.mimeType)?.let {
                            resultArray.put(it)
                        }
                    } catch (throwable: Throwable) {
                        Log.e("ReceiveSharingIntent", "Skipping unreadable shared item", throwable)
                    }
                }
            } catch (throwable: Throwable) {
                Log.e("ReceiveSharingIntent", "Could not process incoming share intent", throwable)
            }
            deliverMedia(resultArray, initial)
        }
        return true
    }

    private fun deliverMedia(value: JSONArray, initial: Boolean) {
        mainHandler.post {
            val sink = eventSinkMedia
            if (initial || sink == null) initialMedia = value
            latestMedia = value
            try {
                sink?.success(value.toString())
            } catch (throwable: Throwable) {
                Log.e("ReceiveSharingIntent", "Could not dispatch shared media to Flutter", throwable)
            }
        }
    }

    private data class ShareEntry(
        val uri: Uri?,
        val text: String?,
        val mimeType: String?
    )

    private fun extractShareItems(intent: Intent, defaultMimeType: String?): List<ShareEntry> {
        val entries = mutableListOf<ShareEntry>()
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                val uri = intent.data
                if (uri != null) {
                    entries.add(ShareEntry(uri = uri, text = null, mimeType = defaultMimeType))
                }
            }

            Intent.ACTION_SEND -> {
                val uri = try {
                    intent.parcelable<Uri>(Intent.EXTRA_STREAM)
                } catch (_: Throwable) {
                    null
                }
                val text = try {
                    intent.getStringExtra(Intent.EXTRA_TEXT)
                } catch (_: Throwable) {
                    null
                }
                if (uri != null || text != null) {
                    entries.add(ShareEntry(uri = uri, text = text, mimeType = defaultMimeType))
                } else {
                    extractClipDataUris(intent).forEach { clipUri ->
                        entries.add(ShareEntry(uri = clipUri, text = null, mimeType = defaultMimeType))
                    }
                }
            }

            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = try {
                    intent.parcelableArrayList<Uri>(Intent.EXTRA_STREAM)
                } catch (_: Throwable) {
                    null
                }
                val mimeTypes = try {
                    intent.getStringArrayExtra(Intent.EXTRA_MIME_TYPES)
                } catch (_: Throwable) {
                    null
                }
                if (!uris.isNullOrEmpty()) {
                    uris.forEachIndexed { index, uri ->
                        entries.add(
                            ShareEntry(
                                uri = uri,
                                text = null,
                                mimeType = mimeTypes?.getOrNull(index) ?: defaultMimeType
                            )
                        )
                    }
                } else {
                    extractClipDataUris(intent).forEach { clipUri ->
                        entries.add(
                            ShareEntry(uri = clipUri, text = null, mimeType = defaultMimeType)
                        )
                    }
                }
            }
        }
        return entries
    }

    private fun extractClipDataUris(intent: Intent): List<Uri> {
        val clip = intent.clipData ?: return emptyList()
        val unique = LinkedHashSet<Uri>()
        for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.let { unique.add(it) }
        }
        return unique.toList()
    }

    // content can only be uri or string
    private fun toJsonObject(uri: Uri?, text: String?, mimeType: String?): JSONObject? {
        val path = uri?.let { FileDirectory.getAbsolutePath(applicationContext, it) }
        if ((uri != null && path == null) || (path == null && text == null)) return null
        val mType = mimeType ?: path?.let { URLConnection.guessContentTypeFromName(path) }
        val type = MediaType.fromMimeType(mType)
        val (thumbnail, duration) = if (path != null && type == MediaType.VIDEO) {
            try {
                getThumbnailAndDuration(path, type)
            } catch (throwable: Throwable) {
                Log.w("ReceiveSharingIntent", "Could not read shared video metadata", throwable)
                Pair(null, null)
            }
        } else {
            Pair(null, null)
        }
        return JSONObject()
                .put("path", path ?: text)
                .put("type", type.value)
                .put("mimeType", mType)
                .put("thumbnail", thumbnail)
                .put("duration", duration)
    }

    // Get video thumbnail and duration.
    private fun getThumbnailAndDuration(path: String, type: MediaType): Pair<String?, Long?> {
        if (type != MediaType.VIDEO) return Pair(null, null) // get thumbnail and duration for video only
        val retriever = MediaMetadataRetriever()
        var duration: Long? = null
        var bitmap: Bitmap? = null
        try {
            retriever.setDataSource(path)
            duration = retriever.extractMetadata(METADATA_KEY_DURATION)?.toLongOrNull()
            bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                retriever.getScaledFrameAtTime(-1, OPTION_CLOSEST_SYNC, 360, 360)
            } else {
                retriever.getFrameAtTime(-1, OPTION_CLOSEST_SYNC)
            }
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
        }
        if (bitmap == null) return Pair(null, duration)
        return try {
            val targetFile = File(applicationContext.cacheDir, "${File(path).name}_share_thumb.jpg")
            FileOutputStream(targetFile).use { out ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
            }
            Pair(targetFile.path, duration)
        } finally {
            try {
                bitmap.recycle()
            } catch (_: Throwable) {
            }
        }
    }

    enum class MediaType(val value: String) {
        IMAGE("image"), VIDEO("video"), TEXT("text"), FILE("file"), URL("url");

        companion object {
            fun fromMimeType(mimeType: String?): MediaType {
                return when {
                    mimeType?.startsWith("image") == true -> IMAGE
                    mimeType?.startsWith("video") == true -> VIDEO
                    mimeType?.startsWith("text") == true -> TEXT
                    else -> FILE
                }
            }
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addOnNewIntentListener(this)
        handleIntent(binding.activity.intent, true)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeOnNewIntentListener(this)
        binding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addOnNewIntentListener(this)
    }

    override fun onDetachedFromActivity() {
        binding?.removeOnNewIntentListener(this)
        binding = null
    }

    override fun onNewIntent(intent: Intent): Boolean {
        return handleIntent(intent, false)
    }

    inline fun <reified T : Parcelable> Intent.parcelable(key: String): T? = when {
        Build.VERSION.SDK_INT >= 33 -> getParcelableExtra(key, T::class.java)
        else -> @Suppress("DEPRECATION") getParcelableExtra(key) as? T
    }

    inline fun <reified T : Parcelable> Intent.parcelableArrayList(key: String): ArrayList<T>? = when {
        Build.VERSION.SDK_INT >= 33 -> getParcelableArrayListExtra(key, T::class.java)
        else -> @Suppress("DEPRECATION") getParcelableArrayListExtra(key)
    }
}
