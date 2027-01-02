package cn.leo.lanremote

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.provider.Settings

/**
 * Foreground service that keeps the LAN connection process alive while the
 * user is on the remote screen, and mirrors the connection state into an
 * ongoing notification. On Xiaomi HyperOS the notification carries the
 * focus-notification ("超级岛") extras so the state shows on the island and
 * tapping it returns to the app; other devices simply get the plain ongoing
 * notification. The service never touches pairing data or the protocol.
 *
 * Island payload follows Xiaomi's official HyperOS guide
 * (dev.mi.com/xiaomihyperos/documentation/detail?pId=2131): `param_v2` with
 * `param_island` (not `island`), required `ticker`/`aodTitle`, and pictures
 * in a `miui.focus.pics` bundle. Note the system side still gates display:
 * the app needs the per-app 焦点通知/超级岛 switch on, and Xiaomi's platform
 * whitelist (focus-notification permission applied per package) decides
 * whether third-party apps may show at all — see [RemoteStatusNotifier].
 */
class KeepAliveService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val name = intent?.getStringExtra(EXTRA_NAME) ?: RemoteStatusNotifier.lastName
        val status = intent?.getStringExtra(EXTRA_STATUS) ?: RemoteStatusNotifier.lastStatus
        if (name == null || status == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        val notification = RemoteStatusNotifier.build(this, name, status)
        try {
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(
                    RemoteStatusNotifier.NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                )
            } else {
                startForeground(RemoteStatusNotifier.NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // Foreground-service start can be refused (e.g. background start
            // limits on some ROMs). The remote still works in-app; do not crash.
            stopSelf()
            return START_NOT_STICKY
        }
        return START_NOT_STICKY
    }

    companion object {
        const val EXTRA_NAME = "name"
        const val EXTRA_STATUS = "status"
    }
}

/**
 * Builds the `miui.focus.param` JSON. Pure string building (no Android or
 * org.json dependency) so the required-field structure is JVM-unit-testable.
 * Field layout mirrors the official template example: big island A area is
 * icon + text, B area is a picture, small island is a picture, and the
 * expanded focus notification uses `baseInfo` type 2.
 */
object FocusNotificationParam {
    const val PIC_KEY = "miui.focus.pic_remote"

    fun build(name: String, status: String): String {
        val title = json("$name · $status")
        val pic = """{"type":1,"pic":"$PIC_KEY"}"""
        return """{"param_v2":{""" +
            """"protocol":1,"business":"lan_remote_status",""" +
            // Never auto-expand into a floating banner: not on first show,
            // not on updates. The island stays a quiet capsule.
            """"islandFirstFloat":false,"enableFloat":false,""" +
            """"updatable":true,"reopen":"reopen","filterWhenNoPermission":false,""" +
            """"ticker":$title,"tickerPic":"$PIC_KEY",""" +
            """"aodTitle":$title,"aodPic":"$PIC_KEY",""" +
            """"param_island":{"islandProperty":1,"islandTimeout":3600,""" +
            """"bigIslandArea":{""" +
            """"imageTextInfoLeft":{"type":1,"picInfo":$pic,""" +
            """"textInfo":{"frontTitle":${json(name)},"title":${json(status)},""" +
            """"content":"点按回到遥控","useHighLight":false}},""" +
            """"picInfo":$pic},""" +
            """"smallIslandArea":{"picInfo":$pic}},""" +
            """"baseInfo":{"type":2,"title":$title,"content":"点按回到遥控"}}}"""
    }

    private fun json(value: String): String {
        val out = StringBuilder("\"")
        for (ch in value) {
            when {
                ch == '"' -> out.append("\\\"")
                ch == '\\' -> out.append("\\\\")
                ch == '\n' -> out.append("\\n")
                ch == '\r' -> out.append("\\r")
                ch == '\t' -> out.append("\\t")
                ch < ' ' -> out.append("\\u%04x".format(ch.code))
                else -> out.append(ch)
            }
        }
        return out.append('"').toString()
    }
}

object RemoteStatusNotifier {
    const val NOTIFICATION_ID = 0x4c52 // "LR"
    // v2: the v1 channel was created with IMPORTANCE_LOW, which cannot be
    // raised in place; the official island example uses IMPORTANCE_DEFAULT.
    private const val CHANNEL_ID = "remote_status_v2"
    private const val OLD_CHANNEL_ID = "remote_status"

    @Volatile var lastName: String? = null
        private set
    @Volatile var lastStatus: String? = null
        private set
    private var lastKey: String? = null

    /**
     * While the app is in the foreground the notification stays plain and
     * silent (no island, no floating banner over the remote); the island
     * payload is only attached in the background, where it is useful.
     */
    @Volatile var appForeground: Boolean = true
        private set

    fun isXiaomi(): Boolean {
        val maker = (Build.MANUFACTURER ?: "").lowercase()
        val brand = (Build.BRAND ?: "").lowercase()
        return maker.contains("xiaomi") || brand in setOf("xiaomi", "redmi", "poco")
    }

    /** HyperOS focus protocol: 1=OS1, 2=OS2 focus, 3=OS3 island, 0=none. */
    fun focusProtocol(context: Context): Int = try {
        Settings.System.getInt(
            context.contentResolver, "notification_focus_protocol", 0,
        )
    } catch (_: Exception) {
        0
    }

    /**
     * Official per-app focus-permission query (Xiaomi Q&A, pId=2146).
     * Blocking IPC — call off the main thread. False can mean the user
     * switch is off or Xiaomi's platform whitelist has not granted this
     * package focus-notification permission.
     */
    fun canShowFocus(context: Context): Boolean = try {
        val extras = Bundle().apply { putString("package", context.packageName) }
        val result = context.contentResolver.call(
            Uri.parse("content://miui.statusbar.notification.public"),
            "canShowFocus",
            null,
            extras,
        )
        result?.getBoolean("canShowFocus", false) ?: false
    } catch (_: Exception) {
        false
    }

    fun setForeground(context: Context, foreground: Boolean) {
        if (appForeground == foreground) return
        appForeground = foreground
        // Re-post so the island payload appears/disappears with the switch.
        val name = lastName
        val status = lastStatus
        if (name != null && status != null) {
            lastKey = null
            update(context, name, status)
        }
    }

    /** Show/update the ongoing status. Safe to call on every state emit. */
    fun update(context: Context, name: String, status: String) {
        val key = "$name|$status|${if (appForeground) "fg" else "bg"}"
        if (key == lastKey) return
        lastKey = key
        lastName = name
        lastStatus = status
        val app = context.applicationContext
        val intent = Intent(app, KeepAliveService::class.java)
            .putExtra(KeepAliveService.EXTRA_NAME, name)
            .putExtra(KeepAliveService.EXTRA_STATUS, status)
        try {
            if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent)
            else app.startService(intent)
        } catch (_: Exception) {
            // Background FGS start refused: fall back to a plain notification
            // update so the island/status still refreshes when possible.
            try {
                val manager = app.getSystemService(NotificationManager::class.java)
                manager?.notify(NOTIFICATION_ID, build(app, name, status))
            } catch (_: Exception) {
            }
        }
    }

    fun stop(context: Context) {
        if (lastKey == null) return
        lastKey = null
        lastName = null
        lastStatus = null
        val app = context.applicationContext
        try {
            app.stopService(Intent(app, KeepAliveService::class.java))
        } catch (_: Exception) {
        }
        try {
            app.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }

    fun build(context: Context, name: String, status: String): Notification {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && manager != null) {
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID, "遥控连接状态", NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = "后台保持与 Apple TV 的连接，并在通知/超级岛显示状态"
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
                manager.createNotificationChannel(channel)
            }
            // Retire the old low-importance channel from v0.4.0/0.4.1.
            try {
                manager.deleteNotificationChannel(OLD_CHANNEL_ID)
            } catch (_: Exception) {
            }
        }
        val open = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val title = "$name · $status"
        val builder = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle(title)
            .setContentText("点按回到遥控")
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
        // No setSilent on the platform Builder; the channel has sound and
        // vibration off and onlyAlertOnce is set, so updates stay quiet.
        if (isXiaomi() && !appForeground) {
            // HyperOS focus notification / 超级岛, background only so opening
            // the app never pops a banner over the remote. Extras are ignored
            // by non-Xiaomi systems, which keep the plain notification above.
            try {
                val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
                val pics = Bundle().apply {
                    putParcelable(FocusNotificationParam.PIC_KEY, icon)
                }
                val extras = Bundle().apply {
                    putBundle("miui.focus.pics", pics)
                    // Some ROM builds read the picture directly from extras.
                    putParcelable(FocusNotificationParam.PIC_KEY, icon)
                    putString(
                        "miui.focus.param",
                        FocusNotificationParam.build(name, status),
                    )
                }
                builder.addExtras(extras)
            } catch (_: Exception) {
                // Island extras are best-effort; never break the notification.
            }
        }
        return builder.build()
    }
}
