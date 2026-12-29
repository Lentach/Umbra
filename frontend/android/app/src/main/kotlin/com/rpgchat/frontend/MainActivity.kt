package com.fireplace.app

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.os.Bundle
import android.provider.Settings
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    // (lxxvii) clause 4: the fp-link fragment of a VIEW intent
    // (https://fireplace.ignorelist.com/link#fp-link.…), parked until Dart
    // asks for it. One-shot: consumeLinkFragment clears it, so a resumed
    // activity never replays a stale code. The fragment never left the
    // device — Android hands us the full URI, but fragments are not part of
    // any HTTP request.
    private var pendingLinkFragment: String? = null
    private var linkChannel: MethodChannel? = null
    private val galleryPicker = GalleryPicker(this)
    private val sensitiveExport = SensitiveExport(this)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        installKeyboardInsetsFix(findViewById(FLUTTER_VIEW_ID))
        // Screen security (Signal parity): FLAG_SECURE blocks screenshots,
        // screen recording, and — critically — the recents-screen thumbnail,
        // which otherwise persists decrypted chat content in the system's
        // snapshot cache outside our sealed store.
        // Gated on debuggable, NOT BuildConfig (buildConfig generation is off
        // by default under AGP 8): debug builds keep screenshots for emulator
        // work; every shippable build (release/profile) is protected.
        val debuggable = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (!debuggable) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        // Cold start via the /link intent-filter.
        pendingLinkFragment = linkFragmentOf(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        linkChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fireplace/link",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeLinkFragment" -> {
                        val fragment = pendingLinkFragment
                        pendingLinkFragment = null
                        result.success(fragment)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fireplace/gallery",
        ).setMethodCallHandler(galleryPicker)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fireplace/sensitive",
        ).setMethodCallHandler(sensitiveExport)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fireplace/clock",
        ).setMethodCallHandler { call, result ->
            if (call.method == "starts") {
                // How often this phone was started, or null.
                result.success(
                    Settings.Global.getString(contentResolver, Settings.Global.BOOT_COUNT)
                        ?.toIntOrNull(),
                )
            } else {
                result.notImplemented()
            }
        }
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger,
            "fireplace/secure_kv",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(), // it waits for the disk
        ).setMethodCallHandler { call, result ->
            if (call.method == "flush") {
                result.success(flushSecureStorage())
            } else {
                result.notImplemented()
            }
        }
    }

    /**
     * `SecureKv.flush`: whether everything flutter_secure_storage was told so
     * far is on the disk. The plugin writes with apply(), which answers at
     * once and writes about 100 ms later; an empty commit() writes what is
     * still owed, waits for it, and says no when the file cannot be written.
     * (Android 7 only waits: a write that failed can go unreported.)
     * The first file holds the plugin's own key, which every value needs.
     *
     * While Android writes the file it keeps the old one beside it, and one it
     * finds at the next start wins over the new file. So its removal has to be
     * on the disk too: that is the folder's own fsync.
     */
    private fun flushSecureStorage(): Boolean {
        for (name in listOf("FlutterSecureKeyStorage", "FlutterSecureStorage")) {
            val file = applicationContext.getSharedPreferences(name, MODE_PRIVATE)
            if (!file.edit().commit()) return false
        }
        return try {
            val folder = Os.open(
                "${applicationInfo.dataDir}/shared_prefs", OsConstants.O_RDONLY, 0,
            )
            try {
                Os.fsync(folder)
            } catch (e: ErrnoException) {
                // A file system that cannot do this for a folder: that must
                // not cost the app its store.
                if (e.errno != OsConstants.EINVAL) throw e
            } finally {
                Os.close(folder)
            }
            true
        } catch (_: ErrnoException) {
            false
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (galleryPicker.onActivityResult(requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Warm start (launchMode singleTop): the app was already running when
        // the link was tapped. Park the fragment AND push it to Dart — a live
        // session has long passed its boot-time consumeLinkFragment call.
        val fragment = linkFragmentOf(intent) ?: return
        pendingLinkFragment = fragment
        linkChannel?.invokeMethod("linkFragment", fragment)
    }

    private fun linkFragmentOf(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_VIEW) return null
        val fragment = intent.data?.fragment ?: return null
        return if (fragment.startsWith("fp-link.")) fragment else null
    }
}
