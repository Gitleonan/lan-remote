package cn.leo.lanremote

import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var sink: EventChannel.EventSink? = null
    private var remote: RemoteController? = null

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

    override fun onResume() { super.onResume(); remote?.foreground() }
    override fun onStop() { remote?.background(); super.onStop() }
    override fun onDestroy() { sink = null; remote?.destroy(); remote = null; super.onDestroy() }
}
