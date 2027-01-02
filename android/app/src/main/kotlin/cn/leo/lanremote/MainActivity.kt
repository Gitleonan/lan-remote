package cn.leo.lanremote

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.KeyEvent
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var sink: EventChannel.EventSink? = null
    private var remote: RemoteController? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Edge-to-edge: the Flutter gradient fills the status/navigation bars.
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
            window.insetsController?.setSystemBarsAppearance(
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
                WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
            )
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0x4c52)
        }
    }

    private fun notificationStatus(): Map<String, Any> {
        val granted = Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        val manager = getSystemService(NotificationManager::class.java)
        val power = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val xiaomi = RemoteStatusNotifier.isXiaomi()
        return mapOf(
            "granted" to granted,
            "enabled" to (manager?.areNotificationsEnabled() ?: false),
            "xiaomi" to xiaomi,
            // HyperOS island: protocol 3 = 超级岛; focusGranted is the
            // official canShowFocus answer (user switch + platform grant).
            "focusProtocol" to
                if (xiaomi) RemoteStatusNotifier.focusProtocol(this) else 0,
            "focusGranted" to
                (xiaomi && RemoteStatusNotifier.canShowFocus(this)),
            "batteryUnrestricted" to
                (power?.isIgnoringBatteryOptimizations(packageName) ?: false),
        )
    }

    private fun openNotificationSettings(): Boolean = try {
        startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
        )
        true
    } catch (_: Exception) { false }

    private fun openBatterySettings(): Boolean {
        // Xiaomi: jump to the app's battery page in Security Center when
        // available; otherwise the system battery-optimization list.
        val attempts = listOf(
            Intent().setClassName(
                "com.miui.securitycenter",
                "com.miui.powercenter.legacypowerrank.PowerDetailActivity",
            ).putExtra("package_name", packageName),
            Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.parse("package:$packageName")),
        )
        for (intent in attempts) {
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val controller = RemoteController(applicationContext) { state -> sink?.success(state) }
        remote = controller
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "lanremote/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                events?.success(controller.state())
            }
            override fun onCancel(arguments: Any?) { sink = null }
        })
        MethodChannel(messenger, "lanremote/update").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "version" -> result.success(installedVersion())
                    "openRelease" -> result.success(openGithubRelease(call.argument<String>("url"), false))
                    "openApk" -> result.success(openGithubRelease(call.argument<String>("url"), true))
                    "lastUpdateCheck" -> result.success(lastUpdateCheck())
                    "recordUpdateCheck" -> {
                        recordUpdateCheck(call.argument<Number>("atMs")?.toLong() ?: 0L)
                        result.success(true)
                    }
                    "updateDir" -> result.success(updateDir().absolutePath)
                    "installApk" -> result.success(installApk(call.argument<String>("path")))
                    "openInstallSettings" -> result.success(openInstallSettings())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) { result.error("UPDATE_ERROR", e.javaClass.simpleName, null) }
        }
        MethodChannel(messenger, "lanremote/control").setMethodCallHandler { call, result ->
            try {
                val v: Any? = when (call.method) {
                    "state" -> controller.state()
                    "scan" -> { controller.scan(call.argument<Boolean>("auto") ?: false); true }
                    "select" -> { controller.selectName(call.argument<String>("name") ?: ""); true }
                    "manual" -> { controller.manual(call.argument<String>("host") ?: "", call.argument<Int>("port") ?: 0); true }
                    "pin" -> { controller.pin(call.argument<String>("pin") ?: ""); true }
                    "retryPair" -> { controller.retryPair(); true }
                    "reconnect" -> { controller.reconnect(); true }
                    "leave" -> { controller.leave(); true }
                    "forget" -> { controller.forget(call.argument<String>("name") ?: ""); true }
                    "key" -> controller.key(call.argument<String>("key") ?: "", call.argument<Boolean>("hold") ?: false)
                    "touch" -> controller.touch((call.argument<Number>("x") ?: 0).toLong(), (call.argument<Number>("y") ?: 0).toLong(), call.argument<String>("phase") ?: "")
                    "tap" -> controller.tap()
                    "text" -> controller.sendText(call.argument<String>("text") ?: "")
                    "submitText" -> controller.submitText(call.argument<String>("text") ?: "", call.argument<Boolean>("replace") ?: false)
                    "setTheme" -> { controller.setTheme(call.argument<Boolean>("dark") ?: false); true }
                    "setTouchMode" -> { controller.setTouchMode(call.argument<Boolean>("touch") ?: true); true }
                    "notificationStatus" -> {
                        Thread {
                            val status = try {
                                notificationStatus()
                            } catch (_: Exception) {
                                emptyMap<String, Any>()
                            }
                            runOnUiThread { result.success(status) }
                        }.start()
                        return@setMethodCallHandler
                    }
                    "openNotificationSettings" -> openNotificationSettings()
                    "openBatterySettings" -> openBatterySettings()
                    "mute" -> controller.toggleMute()
                    "skip" -> controller.skip(call.argument<Int>("seconds") ?: 0)
                    "loadApps" -> controller.loadApps()
                    "launch" -> controller.launchApp(call.argument<String>("id") ?: "")
                    else -> { result.notImplemented(); return@setMethodCallHandler }
                }
                result.success(v)
            } catch (e: Exception) { result.error("REMOTE_ERROR", e.javaClass.simpleName, null) }
        }
    }

    @Suppress("DEPRECATION")
    private fun installedVersion(): Map<String, Any> {
        val info = packageManager.getPackageInfo(packageName, 0)
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode
                   else info.versionCode.toLong()
        return mapOf(
            "name" to (info.versionName ?: ""),
            "code" to code,
            "arm64" to Build.SUPPORTED_ABIS.contains("arm64-v8a")
        )
    }

    // Only a user tap can open a version-specific release or the verified
    // release's named APK in the browser. APK installation remains with Android.
    private fun openGithubRelease(url: String?, apk: Boolean): Boolean {
        if (url == null) return false
        val uri = Uri.parse(url)
        if (uri.scheme != "https" || uri.host != "github.com" ||
            (uri.port != -1 && uri.port != 443) || uri.userInfo != null ||
            uri.query != null || uri.fragment != null) return false
        val parts = uri.pathSegments
        if (parts.size != (if (apk) 6 else 5) ||
            !Regex("[A-Za-z0-9-]+").matches(parts[0]) ||
            !Regex("[A-Za-z0-9][A-Za-z0-9._-]*").matches(parts[1]) ||
            parts[2] != "releases" ||
            parts[3] != (if (apk) "download" else "tag") ||
            !Regex("v[0-9]+\\.[0-9]+\\.[0-9]+").matches(parts[4]) ||
            (apk && parts[5] != "LAN-Remote-${parts[4]}-arm64.apk")) return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
            true
        } catch (_: Exception) { false }
    }

    private fun updatePrefs() =
        getSharedPreferences("lan_remote", Context.MODE_PRIVATE)

    private fun lastUpdateCheck(): Long =
        updatePrefs().getLong("lastUpdateCheckMs", 0L)

    private fun recordUpdateCheck(atMs: Long) {
        if (atMs > 0) updatePrefs().edit().putLong("lastUpdateCheckMs", atMs).apply()
    }

    private fun updateDir(): File = File(cacheDir, "updates").apply { mkdirs() }

    /**
     * Hands a verified APK to the system installer. Only files inside the
     * app-private update cache are accepted; Dart verifies size + SHA-256
     * against the release manifest before this is ever called, and Android
     * still verifies the package signature and asks the user to confirm.
     * Returns "started", "needsPermission", or "failed".
     */
    private fun installApk(path: String?): String {
        if (path == null) return "failed"
        val file = try { File(path).canonicalFile } catch (_: Exception) { return "failed" }
        val dir = try { updateDir().canonicalFile } catch (_: Exception) { return "failed" }
        if (!file.isFile || file.parentFile != dir ||
            !file.name.matches(Regex("LAN-Remote-v[0-9]+\\.[0-9]+\\.[0-9]+-arm64\\.apk"))
        ) return "failed"
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            return "needsPermission"
        }
        return try {
            val uri = Uri.Builder()
                .scheme("content")
                .authority("$packageName.fileprovider")
                .appendPath(file.name)
                .build()
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_ACTIVITY_NEW_TASK,
                    ),
            )
            "started"
        } catch (_: Exception) { "failed" }
    }

    private fun openInstallSettings(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        val attempts = listOf(
            Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName"),
            ),
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.parse("package:$packageName")),
        )
        for (intent in attempts) {
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {
            }
        }
        return false
    }

    // Hardware volume keys mirror the iPhone remote while a TV is connected.
    // If there is no connection, leave the phone's normal behavior untouched.
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val key = when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP -> "VolumeUp"
            KeyEvent.KEYCODE_VOLUME_DOWN -> "VolumeDown"
            else -> null
        }
        if (key != null && remote?.key(key, false) == true) return true
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if ((keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
            && remote?.state()?.get("connection") == "connected") return true
        return super.onKeyUp(keyCode, event)
    }

    override fun onResume() {
        super.onResume()
        RemoteStatusNotifier.setForeground(this, true)
        remote?.foreground()
    }
    override fun onStop() {
        // Island payload goes on only once we leave the foreground, so
        // opening the app never pops a banner over the remote.
        RemoteStatusNotifier.setForeground(this, false)
        remote?.background()
        super.onStop()
    }
    override fun onDestroy() { sink = null; remote?.destroy(); remote = null; super.onDestroy() }
}
