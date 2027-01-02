package cn.leo.lanremote

import android.content.Context
import dev.companionremote.app.data.CredentialsRepository
import dev.companionremote.app.discovery.AtvDiscovery
import dev.companionremote.app.discovery.DiscoveredAtv
import dev.companionremote.protocol.client.CompanionClient
import dev.companionremote.protocol.client.HidCommand
import dev.companionremote.protocol.client.KeyboardFocusState
import dev.companionremote.protocol.client.MediaControlCommand
import dev.companionremote.protocol.client.SystemStatus
import dev.companionremote.protocol.client.TouchPhase
import dev.companionremote.protocol.companion.CompanionConnection
import dev.companionremote.protocol.hap.HapCredentials
import dev.companionremote.protocol.hap.PairSetup
import dev.companionremote.protocol.transport.SocketTransport
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel

/** Controller uses CyberRemote's MIT-licensed protocol and local credential repository.
 * Flutter observes UI state only. Pairing secrets and sockets never cross the channel. */
class RemoteController(context: Context, private val notify: (Map<String, Any?>) -> Unit) {
    private val app = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val discovery = AtvDiscovery(app)
    private val credentials = CredentialsRepository(app)
    private val prefs = app.getSharedPreferences("lan_remote", Context.MODE_PRIVATE)
    private var devices = LinkedHashMap<String, DiscoveredAtv>()
    private var paired = setOf<String>()
    private var active: DiscoveredAtv? = null
    private var selected: DiscoveredAtv? = null
    private var stage = "devices"
    private var connection = "disconnected"
    private var scanning = false
    private var message: String? = null
    private var pinReady = false
    private var pairConnection: CompanionConnection? = null
    private var pairSetup: PairSetup? = null
    private var client: CompanionClient? = null
    private var scanJob: Job? = null
    private var actionJob: Job? = null
    private var monitorJob: Job? = null
    private var powerJob: Job? = null
    private var commandJob: Job? = null
    private var idleJob: Job? = null
    private var queue: Channel<suspend (CompanionClient) -> Unit>? = null
    private var keyboard = "Unknown"
    private var text = ""
    private var textRevision = 0
    private var focusGeneration = 0
    private var apps: List<Map<String,String>> = emptyList()
    private var appLoading = false
    private var muted = false
    private var rememberedVolume: Double? = null
    private var notice: String? = null
    private var powerState = "unknown" // awake / asleep / unknown (real, from tvOS)
    private var noticeRevision = 0

    fun state(): Map<String, Any?> = mapOf(
        "stage" to stage, "connection" to connection, "scanning" to scanning,
        "message" to message, "pinReady" to pinReady, "activeName" to (active ?: selected)?.name,
        "devices" to devices.values.map { mapOf("name" to it.name, "host" to it.host, "port" to it.port,
            "model" to it.model, "paired" to (it.name in paired)) },
        "keyboard" to keyboard, "focusGeneration" to focusGeneration, "text" to text, "textRevision" to textRevision,
        "apps" to apps, "appLoading" to appLoading, "muted" to muted,
        "notice" to notice, "noticeRevision" to noticeRevision,
        "powerState" to powerState,
        "lastPowerAction" to prefs.getString("lastPowerAction", null),
        "darkTheme" to prefs.getBoolean("darkTheme", false),
        "touchMode" to prefs.getBoolean("touchMode", true)
    )
    private fun emit() {
        syncKeepAlive()
        notify(state())
    }
    // Mirror remote-screen state into the foreground service / island.
    // Leaving the remote screen (or forgetting the device) stops it.
    private fun syncKeepAlive() {
        val device = active
        if (stage == "remote" && device != null) {
            val status = when (connection) {
                "connected" -> "已连接"
                "connecting" -> "正在连接"
                else -> "未连接"
            }
            RemoteStatusNotifier.update(app, device.name, status)
        } else {
            RemoteStatusNotifier.stop(app)
        }
    }
    fun setTouchMode(touch: Boolean) {
        prefs.edit().putBoolean("touchMode", touch).apply()
    }
    private fun friendly(e: Throwable): String = when {
        e.message?.contains("proof mismatch", true) == true -> "配对码错误，请重新配对"
        e is java.net.ConnectException || e is java.net.SocketTimeoutException -> "无法连接 Apple TV，请确认同一局域网"
        e is SecurityException -> "局域网权限未授权"
        else -> "操作未完成，请重试（${e.javaClass.simpleName}）"
    }
    // v0.2: Restore the encrypted pairing immediately, not after a full
    // discovery window. A saved endpoint is tried first; Bonjour resolves a
    // changed Companion port if the Apple TV has rebooted.
    fun scan(auto: Boolean = false) {
        if (scanJob?.isActive == true || stage != "devices") return
        message = null
        devices.clear()
        scanning = true
        emit()
        scanJob = scope.launch {
            try {
                paired = credentials.pairedDeviceNames().toSet()
                val remembered = prefs.getString("lastDevice", null)
                    ?: paired.singleOrNull()
                if (auto && remembered != null && remembered in paired) {
                    val saved = credentials.load(remembered)
                    if (saved != null) {
                        val endpoint = DiscoveredAtv(
                            remembered,
                            prefs.getString("lastHost", "") ?: "",
                            prefs.getInt("lastPort", 0),
                            prefs.getString("lastModel", null),
                        )
                        selected = endpoint
                        active = endpoint
                        stage = "remote"
                        scanning = false
                        connection = "connecting"
                        emit()
                        // Keep the actual connect in actionJob so a user
                        // selecting another device / leaving can cancel it.
                        actionJob?.cancel()
                        actionJob = scope.launch {
                            try { connectNow(endpoint, HapCredentials.parse(saved)) }
                            catch (e: CancellationException) { throw e }
                            catch (e: Exception) {
                                connection = "disconnected"; message = friendly(e); emit()
                            }
                        }
                        return@launch
                    }
                }
                discovery.scan(6_000) { d ->
                    devices[d.name] = d
                    emit()
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { message = friendly(e) }
            finally { scanning = false; emit() }
        }
    }
    fun setTheme(dark: Boolean) {
        prefs.edit().putBoolean("darkTheme", dark).apply()
        emit()
    }
    private fun toast(value: String) {
        notice = value; noticeRevision++; emit()
    }
    fun selectName(name: String) { devices[name]?.let { select(it) } }
    fun manual(host: String, port: Int) {
        if (host.isBlank() || port !in 1..65535) return
        select(DiscoveredAtv("$host:$port", host, port, null))
    }
    private fun select(device: DiscoveredAtv) {
        scanJob?.cancel()
        closePair()
        closeClient()
        actionJob?.cancel()
        active = null
        selected = device
        message = null
        stage = if (device.name in paired) "remote" else "pairing"
        if (stage == "remote") { active = device; connection = "connecting" }
        pinReady = false
        emit()
        actionJob = scope.launch {
            try {
                val saved = credentials.load(device.name)
                if (saved != null) {
                    stage = "remote"
                    active = device
                    connectNow(device, HapCredentials.parse(saved))
                } else {
                    val transport = SocketTransport.connect(device.host, device.port)
                    val conn = CompanionConnection(transport)
                    pairConnection = conn
                    conn.start()
                    val setup = PairSetup(conn, name = "LAN Remote")
                    setup.startPairing()
                    pairSetup = setup
                    pinReady = true
                    emit()
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                closePair()
                message = friendly(e)
                if (stage == "remote") connection = "disconnected"
                emit()
            }
        }
    }
    fun pin(value: String) {
        if (!pinReady || !value.matches(Regex("[0-9]{4}"))) return
        val setup = pairSetup ?: return
        val device = selected ?: return
        pinReady = false
        message = null
        emit()
        actionJob = scope.launch {
            try {
                val saved = setup.finishPairing(value)
                credentials.save(device.name, saved.toString())
                paired = paired + device.name
                closePair()
                active = device
                stage = "remote"
                connectNow(device, saved)
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                closePair()
                message = friendly(e)
                if (stage == "remote") connection = "disconnected"
                emit()
            }
        }
    }
    fun retryPair() { selected?.let { select(it) } }
    private fun closePair() {
        pairConnection?.close()
        pairConnection = null
        pairSetup = null
        pinReady = false
    }
    private suspend fun connectNow(device: DiscoveredAtv, saved: HapCredentials) {
        connection = "connecting"
        message = null
        powerState = "unknown"
        keyboard = "Unknown"
        focusGeneration++
        text = ""
        textRevision++
        apps = emptyList()
        appLoading = false
        emit()
        var last: Throwable? = null
        repeat(3) { attempt ->
            if (attempt > 0) delay(500L)
            var candidate: CompanionClient? = null
            try {
                // The Bonjour service port can change after reboot.
                val hasEndpoint = device.host.isNotBlank() && device.port in 1..65535
                val manual = hasEndpoint && device.model == null && device.name == "${device.host}:${device.port}"
                val target = when {
                    manual || (attempt == 0 && hasEndpoint) -> device
                    else -> discovery.resolveByName(device.name, timeoutMs = 4_000)
                        ?: if (hasEndpoint) device else throw java.net.ConnectException("TV not discovered")
                }
                val transport = SocketTransport.connect(target.host, target.port, timeoutMs = 3_000)
                candidate = CompanionClient(CompanionConnection(transport), saved, name = "LAN Remote")
                candidate.connect()
                client = candidate
                active = target
                prefs.edit().putString("lastDevice", target.name)
                    .putString("lastHost", target.host).putInt("lastPort", target.port)
                    .putString("lastModel", target.model).apply()
                connection = "connected"
                startCommands(candidate)
                observe(candidate)
                emit()
                return
            } catch (e: CancellationException) { candidate?.close(); throw e }
            catch (e: Exception) { candidate?.close(); last = e }
        }
        connection = "disconnected"
        message = friendly(last ?: IllegalStateException())
        emit()
    }
    fun reconnect() {
        val d = active ?: selected ?: return
        actionJob?.cancel()
        closeClient()
        stage = "remote"
        active = d
        actionJob = scope.launch {
            try {
                val saved = credentials.load(d.name)
                if (saved == null) {
                    if (d.host.isBlank() || d.port !in 1..65535) { leave(); return@launch }
                    select(d); return@launch
                }
                connectNow(d, HapCredentials.parse(saved))
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { connection = "disconnected"; message = friendly(e); emit() }
        }
    }
    fun leave() {
        scanJob?.cancel()
        scanJob = null
        actionJob?.cancel()
        closePair()
        closeClient()
        selected = null
        active = null
        stage = "devices"
        message = null
        emit()
        scan()
    }
    fun forget(name: String) {
        if (active?.name == name || selected?.name == name) leave()
        scope.launch {
            credentials.delete(name)
            paired = paired - name
            if (prefs.getString("lastDevice", null) == name) prefs.edit().remove("lastDevice").remove("lastHost").remove("lastPort").remove("lastModel").apply()
            emit()
        }
    }
    private fun closeClient() {
        powerJob?.cancel()
        monitorJob?.cancel()
        commandJob?.cancel()
        queue?.close()
        queue = null
        client?.close()
        client = null
        connection = "disconnected"
        powerState = "unknown"
        muted = false
        rememberedVolume = null
        keyboard = "Unknown"
        focusGeneration++
        text = ""
        textRevision++
        apps = emptyList()
        appLoading = false
    }
    private fun startCommands(c: CompanionClient) {
        commandJob?.cancel()
        queue?.close()
        val q = Channel<suspend (CompanionClient) -> Unit>(capacity = 256)
        queue = q
        commandJob = scope.launch {
            try {
                for (cmd in q) cmd(c)
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (client === c) {
                    closeClient()
                    message = friendly(e)
                    emit()
                }
            }
        }
    }
    private fun observe(c: CompanionClient) {
        powerJob?.cancel()
        powerJob = scope.launch {
            c.powerStatus.collect { status ->
                val mapped = when (status) {
                    SystemStatus.Asleep -> "asleep"
                    SystemStatus.Awake, SystemStatus.Screensaver,
                    SystemStatus.Idle -> "awake"
                    SystemStatus.Unknown -> "unknown"
                }
                if (mapped != powerState) {
                    powerState = mapped
                    emit()
                }
            }
        }
        // Ask tvOS once; newer tvOS may drop the handler, then SystemStatus
        // events (or last-action inference in the UI) carry the state.
        enqueue { it.fetchAttentionState() }
        monitorJob?.cancel()
        monitorJob = scope.launch {
            c.keyboardSession.collect { session ->
                val focus = session.focus
                keyboard = focus.name
                focusGeneration++
                text = ""
                textRevision++
                emit()
                if (focus == KeyboardFocusState.Focused) {
                    // Serialize the initial fetch with any queued user input.
                    val rev = textRevision
                    enqueue {
                        val value = it.textGet()
                        if (client === c && keyboard == "Focused" && textRevision == rev) {
                            text = value ?: ""
                            textRevision++
                            emit()
                        }
                    }
                }
            }
        }
    }
    private fun enqueue(command: suspend (CompanionClient) -> Unit): Boolean {
        if (client == null || connection != "connected") return false
        return queue?.trySend(command)?.isSuccess == true
    }
    fun key(name: String, hold: Boolean): Boolean {
        val cmd = HidCommand.entries.firstOrNull { it.name == name } ?: return false
        return enqueue {
            when (cmd) {
                HidCommand.Wake -> {
                    it.wake()
                    prefs.edit().putString("lastPowerAction", "Wake").apply()
                    emit()
                }
                HidCommand.Sleep -> {
                    it.sleep()
                    prefs.edit().putString("lastPowerAction", "Sleep").apply()
                    emit()
                }
                else -> {
                    if (hold) it.holdButton(cmd) else it.pressButton(cmd)
                    if (cmd == HidCommand.VolumeUp && muted) { muted = false; emit() }
                }
            }
        }
    }
    fun touch(x: Long, y: Long, phase: String): Boolean {
        val kind = TouchPhase.entries.firstOrNull { it.name == phase } ?: return false
        return enqueue { it.touchEvent(x, y, kind) }
    }
    fun tap(): Boolean = enqueue { it.tap() }
    fun sendText(value: String): Boolean {
        if (keyboard != "Focused") return false
        text = value
        textRevision++ // Prevent a delayed initial fetch from replacing local edits.
        val generation = focusGeneration
        return enqueue { if (generation == focusGeneration && keyboard == "Focused") it.textSet(value) }
    }
    /** RTI Return is a newline insertion, not the remote HID Select button.
     * The queued edit and return are ordered, and stale fields cannot be submitted. */
    fun submitText(value: String, replace: Boolean): Boolean {
        if (keyboard != "Focused") return false
        val generation = focusGeneration
        text = value
        textRevision++
        return enqueue { c ->
            if (generation != focusGeneration || keyboard != "Focused") return@enqueue
            if (replace && c.textSet(value) == null) {
                toast("电视输入框已关闭，请重新选择输入框"); return@enqueue
            }
            if (generation == focusGeneration && keyboard == "Focused") {
                if (c.textAppend("\n") == null) toast("电视输入框已关闭")
            }
        }
    }

    fun skip(seconds: Int): Boolean {
        if (seconds !in listOf(-10, 10)) return false
        return enqueue { c ->
            try {
                c.mediaControl(MediaControlCommand.SkipBy, mapOf("_skpS" to seconds.toDouble()))
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { toast("当前播放器不支持快进或快退") }
        }
    }

    fun toggleMute(): Boolean = enqueue { c ->
        try {
            val volume = (c.mediaControl(MediaControlCommand.GetVolume)["_vol"] as? Number)?.toDouble()
            if (volume == null || volume !in 0.0..1.0) {
                toast("当前音响不支持网络静音"); return@enqueue
            }
            if (volume > 0.001) {
                rememberedVolume = volume
                c.mediaControl(MediaControlCommand.SetVolume, mapOf("_vol" to 0.0))
                muted = true; emit()
            } else {
                val previous = rememberedVolume
                if (previous == null) toast("当前音量为零，请使用音量 + 恢复")
                else {
                    c.mediaControl(MediaControlCommand.SetVolume, mapOf("_vol" to previous))
                    muted = false; emit()
                }
            }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { toast("当前音响不支持网络静音") }
    }

    fun loadApps(): Boolean {
        if (appLoading) return true
        appLoading = true
        val ok = enqueue {
            try {
                apps = it.appList().map { (id, name) -> mapOf("id" to id, "name" to name) }.sortedBy { row -> row["name"] }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { toast("暂时无法获取应用列表") }
            finally { appLoading = false; emit() }
        }
        if (!ok) appLoading = false
        emit()
        return ok
    }
    fun launchApp(id: String): Boolean = if (apps.any { it["id"] == id }) enqueue { it.launchApp(id) } else false
    fun foreground() {
        idleJob?.cancel()
        if (stage == "remote" && connection == "disconnected" && active != null) reconnect()
    }
    fun background() {
        // The foreground service keeps the process and the TV connection
        // alive in the background (island shows the state, tapping returns).
        // Only tear down when we are not on the remote screen at all.
        idleJob?.cancel()
        if (stage != "remote") return
        syncKeepAlive()
        if (connection == "disconnected" && active != null) reconnect()
    }
    fun destroy() {
        RemoteStatusNotifier.stop(app)
        scope.cancel()
        closePair()
        closeClient()
    }
}
