package com.fireplace.app

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.os.Build
import android.os.PersistableBundle
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * The two things the recovery-words screen needs from the system and Flutter
 * cannot do itself. Kept deliberately thin: all decisions (the warning dialog,
 * the 60 s clipboard wipe, what the picture shows) live in Dart.
 *
 * Channel `fireplace/sensitive`:
 *  - `saveImage({bytes, name})` → Boolean. Stores a PNG in the gallery
 *    (`Pictures/Umbra`) through MediaStore, with no storage permission, on
 *    Android 10+. Older Android would need a broad storage permission the app
 *    does not hold, so it answers false instead of asking for one.
 *  - `canSaveImage()` → Boolean. True on Android 10+ only; the words screen
 *    hides "save as picture" when it is false.
 *  - `copySensitive({text})` → null. Plain-text clip carrying the extra
 *    `"android.content.extra.IS_SENSITIVE"` = true on every API level (the
 *    literal is what Android's clipboard guidance gives apps below API 33;
 *    `ClipDescription.setExtras` exists since API 24, our minSdk). From API 33
 *    the system honours it by hiding the clip in its preview; older versions
 *    ignore an extra they do not know. It does not remove the words from
 *    clipboard history of a keyboard that ignores the flag.
 *  - `clearClipboard()` → Boolean. Asks the system to empty the clipboard
 *    WITHOUT reading it. False only when the call threw; true does NOT mean
 *    the clipboard is empty (MIUI drops a background write silently).
 *  - `scheduleClipboardWipe({delayMs})` / `cancelClipboardWipe()` → null. The
 *    one-shot alarm backstop of the same wipe (`RecoveryClipboardWipeReceiver`).
 */
class SensitiveExport(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val io = Executors.newSingleThreadExecutor()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "saveImage" -> {
                val bytes = call.argument<ByteArray>("bytes")
                val name = call.argument<String>("name")
                if (bytes == null || name == null) {
                    result.error("bad_args", "bytes and name are required", null)
                } else {
                    saveImage(bytes, name, result)
                }
            }
            "canSaveImage" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            "copySensitive" -> {
                val text = call.argument<String>("text")
                if (text == null) {
                    result.error("bad_args", "text is required", null)
                } else {
                    copySensitive(text, result)
                }
            }
            "clearClipboard" -> result.success(RecoveryClipboardWipeReceiver.clear(activity))
            "scheduleClipboardWipe" -> {
                val delayMs = call.argument<Number>("delayMs")
                if (delayMs == null) {
                    result.error("bad_args", "delayMs is required", null)
                } else {
                    RecoveryClipboardWipeReceiver.schedule(activity, delayMs.toLong())
                    result.success(null)
                }
            }
            "cancelClipboardWipe" -> {
                RecoveryClipboardWipeReceiver.cancel(activity)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun saveImage(bytes: ByteArray, name: String, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(false)
            return
        }
        io.execute {
            val saved = try {
                store(bytes, name)
            } catch (e: Exception) {
                false
            }
            activity.runOnUiThread { result.success(saved) }
        }
    }

    private fun store(bytes: ByteArray, name: String): Boolean {
        val resolver = activity.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Umbra")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: return false
        try {
            resolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("no stream")
            val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
            // A row that stays pending is hidden from the gallery: the picture
            // was NOT saved, so say so and remove the row.
            if (resolver.update(uri, done, null, null) != 1) {
                throw IllegalStateException("could not publish the picture")
            }
            return true
        } catch (e: Exception) {
            // A half-written row must not stay in the gallery.
            resolver.delete(uri, null, null)
            return false
        }
    }

    private fun copySensitive(text: String, result: MethodChannel.Result) {
        val clipboard = activity.getSystemService(Activity.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("", text)
        clip.description.extras = PersistableBundle().apply {
            putBoolean(SENSITIVE_EXTRA, true)
        }
        clipboard.setPrimaryClip(clip)
        result.success(null)
    }

    private companion object {
        // ClipDescription.EXTRA_IS_SENSITIVE is API 33; the string is the same
        // value and is inlined here so one code path serves every API level.
        const val SENSITIVE_EXTRA = "android.content.extra.IS_SENSITIVE"
    }
}
