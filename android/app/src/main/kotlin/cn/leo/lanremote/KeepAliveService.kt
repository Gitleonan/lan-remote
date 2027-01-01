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
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import org.json.JSONObject

/**
 * Foreground service that keeps the LAN connection process alive while the
 * user is on the remote screen, and mirrors the connection state into an
 * ongoing notification. On Xiaomi HyperOS the notification carries the
 * focus-notification ("超级岛") extras so the state shows on the island and
 * tapping it returns to the app; other devices simply get the plain ongoing
 * notification. The service never touches pairing data or the protocol.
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

object RemoteStatusNotifier {
    const val NOTIFICATION_ID = 0x4c52 // "LR"
    private const val CHANNEL_ID = "remote_status"

    @Volatile var lastName: String? = null
        private set
    @Volatile var lastStatus: String? = null
        private set
    private var lastKey: String? = null

    fun isXiaomi(): Boolean {
        val maker = (Build.MANUFACTURER ?: "").lowercase()
        val brand = (Build.BRAND ?: "").lowercase()
        return maker.contains("xiaomi") || brand in setOf("xiaomi", "redmi", "poco")
    }

    /** Show/update the ongoing status. Safe to call on every state emit. */
    fun update(context: Context, name: String, status: String) {
        val key = "$name|$status"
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
        if (Build.VERSION.SDK_INT >= 26 && manager?.getNotificationChannel(CHANNEL_ID) == null) {
            val channel = NotificationChannel(
                CHANNEL_ID, "遥控连接状态", NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "后台保持与 Apple TV 的连接，并在通知/超级岛显示状态"
                setShowBadge(false)
            }
            manager?.createNotificationChannel(channel)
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
        if (isXiaomi()) {
            // HyperOS focus notification / 超级岛. Extras are ignored by
            // non-Xiaomi systems, which keep the plain notification above.
            try {
                val icon = Icon.createWithResource(context, R.mipmap.ic_launcher)
                val extras = Bundle()
                extras.putParcelable("miui.focus.pic_remote", icon)
                extras.putString("miui.focus.param", focusParam(name, status))
                builder.addExtras(extras)
            } catch (_: Exception) {
                // Island extras are best-effort; never break the notification.
            }
        }
        return builder.build()
    }

    private fun focusParam(name: String, status: String): String {
        val picInfo = JSONObject()
            .put("type", 1)
            .put("pic", "miui.focus.pic_remote")
        val island = JSONObject()
            .put("islandProperty", 1)
            .put(
                "bigIslandArea",
                JSONObject()
                    .put(
                        "imageTextInfoLeft",
                        JSONObject()
                            .put("type", 1)
                            .put("picInfo", picInfo)
                            .put(
                                "textInfo",
                                JSONObject().put("title", name).put("content", status),
                            ),
                    )
                    .put(
                        "imageTextInfoRight",
                        JSONObject()
                            .put("type", 2)
                            .put(
                                "textInfo",
                                JSONObject().put("title", status),
                            ),
                    ),
            )
            .put(
                "smallIslandArea",
                JSONObject().put("picInfo", picInfo),
            )
        val paramV2 = JSONObject()
            .put("protocol", 1)
            .put("business", "lan_remote_status")
            .put("enableFloat", true)
            .put("updatable", true)
            .put("filterWhenNoPermission", false)
            .put(
                "baseInfo",
                JSONObject()
                    .put("type", 2)
                    .put("title", "$name · $status")
                    .put("content", "点按回到遥控"),
            )
            .put("picInfo", JSONObject().put("pic_remote", picInfo))
            .put("island", island)
        return JSONObject().put("param_v2", paramV2).toString()
    }
}
