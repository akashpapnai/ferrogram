package com.kasem.receive_sharing_intent

import android.content.ContentUris
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream
import java.util.*
import android.webkit.MimeTypeMap
import android.util.Log


object FileDirectory {

    /**
     * Get a file path from a Uri. This will get the the path for Storage Access
     * Framework Documents, as well as the _data field for the MediaStore and
     * other file-based ContentProviders.
     *
     * @param context The context.
     * @param uri The Uri to query.
     * @author paulburke
     */
    fun getAbsolutePath(context: Context, uri: Uri): String? {
        if ("content".equals(uri.scheme, ignoreCase = true)) {
            return copyContentUriToCache(context, uri)
        }

        // DocumentProvider
        if (DocumentsContract.isDocumentUri(context, uri)) {
            // ExternalStorageProvider
            if (isExternalStorageDocument(uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":".toRegex()).dropLastWhile { it.isEmpty() }.toTypedArray()
                val type = split[0]

                return if ("primary".equals(type, ignoreCase = true)) {
                    Environment.getExternalStorageDirectory().toString() + "/" + split[1]
                } else {
                    getDataColumn(context, uri, null, null)
                }
            } else if (isDownloadsDocument(uri)) {
                return try {
                    val id = DocumentsContract.getDocumentId(uri)
                    val contentUri = ContentUris.withAppendedId(
                            Uri.parse("content://downloads/public_downloads"), java.lang.Long.valueOf(id))

                    getDataColumn(context, contentUri, null, null)
                } catch (exception: Exception) {
                    getDataColumn(context, uri, null, null)
                }
            } else if (isMediaDocument(uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                val split = docId.split(":".toRegex()).dropLastWhile { it.isEmpty() }.toTypedArray()
                val type = split[0]

                var contentUri: Uri? = null
                when (type) {
                    "image" -> contentUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                    "video" -> contentUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    "audio" -> contentUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                }

                if (contentUri == null) return null

                val selection = "_id=?"
                val selectionArgs = arrayOf(split[1])
                return getDataColumn(context, contentUri, selection, selectionArgs)
            }// MediaProvider
            // DownloadsProvider
        } else if ("content".equals(uri.scheme, ignoreCase = true)) {
            return getDataColumn(context, uri, null, null)
        }

        return uri.path
    }

    private fun copyContentUriToCache(context: Context, uri: Uri): String? {
        var targetFile: File? = null
        try {
            val fileName = try {
                context.contentResolver.query(
                    uri,
                    arrayOf("_display_name"),
                    null,
                    null,
                    null
                )?.use { result ->
                    if (result.moveToFirst()) {
                        val columnIndex = result.getColumnIndex("_display_name")
                        if (columnIndex >= 0) result.getString(columnIndex) else null
                    } else {
                        null
                    }
                }
            } catch (_: Throwable) {
                null
            }
            val rawName = fileName
                ?.let { File(it).name }
                ?.replace(Regex("""[\\/:*?"<>|]"""), "_")
                ?.trim()
                ?.takeUnless { it.isBlank() || it == "." || it == ".." }
                ?: run {
                    val mime = try {
                        context.contentResolver.getType(uri)
                    } catch (_: Throwable) {
                        null
                    }
                    val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
                    if (!ext.isNullOrBlank()) "shared_${System.currentTimeMillis()}.$ext"
                    else "shared_${System.currentTimeMillis()}"
                }
            val shareDir = File(context.cacheDir, "ferrogram_shares/${UUID.randomUUID()}")
            if (!shareDir.exists() && !shareDir.mkdirs()) {
                return null
            }
            targetFile = File(shareDir, rawName)

            val directStream = try {
                context.contentResolver.openInputStream(uri)
            } catch (e: Throwable) {
                Log.w("FileDirectory", "openInputStream failed for $uri, trying typed asset fd", e)
                null
            }

            if (directStream != null) {
                directStream.use { source ->
                    FileOutputStream(targetFile).use { output -> source.copyTo(output) }
                }
                return targetFile.path
            }

            // Fallback for virtual documents (e.g. cloud storage providers).
            val streamTypes = try {
                context.contentResolver.getStreamTypes(uri, "*/*")
            } catch (_: Throwable) {
                null
            }
            val streamType = streamTypes?.firstOrNull() ?: run {
                targetFile.delete()
                shareDir.delete()
                return null
            }
            val afd = context.contentResolver.openTypedAssetFileDescriptor(uri, streamType, null)
                ?: run {
                    targetFile.delete()
                    shareDir.delete()
                    return null
                }
            afd.use { descriptor ->
                descriptor.createInputStream().use { source ->
                    FileOutputStream(targetFile).use { output -> source.copyTo(output) }
                }
            }
            return targetFile.path
        } catch (throwable: Throwable) {
            try {
                targetFile?.delete()
                targetFile?.parentFile?.delete()
            } catch (_: Throwable) {
            }
            Log.e("FileDirectory", "Could not copy shared content URI", throwable)
            return null
        }
    }

    /**
     * Get the value of the data column for this Uri. This is useful for
     * MediaStore Uris, and other file-based ContentProviders.
     *
     * @param context The context.
     * @param uri The Uri to query.
     * @param selection (Optional) Filter used in the query.
     * @param selectionArgs (Optional) Selection arguments used in the query.
     * @return The value of the _data column, which is typically a file path.
     */
    private fun getDataColumn(context: Context, uri: Uri, selection: String?,
                              selectionArgs: Array<String>?): String? {

        if (uri.authority != null) {
            var cursor: Cursor? = null
            val column = "_display_name"
            val projection = arrayOf(column)
            var targetFile: File? = null
            try {
                cursor = context.contentResolver.query(uri, projection, selection, selectionArgs, null)
                if (cursor != null && cursor.moveToFirst()) {
                    val columnIndex = cursor.getColumnIndexOrThrow(column)
                    val fileName = cursor.getString(columnIndex)
                    Log.i("FileDirectory", "File name: $fileName")
                    targetFile = File(context.cacheDir, fileName)
                }
            } finally {
                cursor?.close()
            }

            if (targetFile == null) {
                val mimeType = context.contentResolver.getType(uri)
                val prefix = with(mimeType ?: "") {
                    when {
                        startsWith("image") -> "IMG"
                        startsWith("video") -> "VID"
                        else -> "FILE"
                    }
                }
                val type = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                targetFile = File(context.cacheDir, "${prefix}_${Date().time}.$type")
            }

            context.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(targetFile).use { fileOut ->
                    input.copyTo(fileOut)
                }
            }
            return targetFile.path
        }

        var cursor: Cursor? = null
        val column = "_data"
        val projection = arrayOf(column)

        try {
            cursor = context.contentResolver.query(uri, projection, selection, selectionArgs, null)
            if (cursor != null && cursor.moveToFirst()) {
                val columnIndex = cursor.getColumnIndexOrThrow(column)
                return cursor.getString(columnIndex)
            }
        } finally {
            cursor?.close()
        }
        return null
    }


    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is ExternalStorageProvider.
     */
    fun isExternalStorageDocument(uri: Uri): Boolean {
        return "com.android.externalstorage.documents" == uri.authority
    }

    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is DownloadsProvider.
     */
    fun isDownloadsDocument(uri: Uri): Boolean {
        return "com.android.providers.downloads.documents" == uri.authority
    }

    /**
     * @param uri The Uri to check.
     * @return Whether the Uri authority is MediaProvider.
     */
    fun isMediaDocument(uri: Uri): Boolean {
        return "com.android.providers.media.documents" == uri.authority
    }
}