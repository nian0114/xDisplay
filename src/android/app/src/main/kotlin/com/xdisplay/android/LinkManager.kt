package com.xdisplay.android

import android.content.Context
import android.os.Build
import com.xdisplay.android.ble.BleGattTransport
import com.xdisplay.android.ble.BlePermissions
import com.xdisplay.android.data.PairedMacStore
import com.xdisplay.android.data.Preferences
import com.xdisplay.android.net.FoundMac
import com.xdisplay.android.net.LanWebSocket
import com.xdisplay.android.net.MacDiscovery
import com.xdisplay.client.ChannelPolicy
import com.xdisplay.client.ChannelState
import com.xdisplay.client.CommandResult
import com.xdisplay.client.LinkState
import com.xdisplay.client.MacLink
import com.xdisplay.client.PairOutcome
import com.xdisplay.client.PairedMac
import com.xdisplay.client.PairingClient
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.DeviceInfo
import com.xdisplay.protocol.DeviceKind
import com.xdisplay.protocol.PairingUrl
import com.xdisplay.protocol.Platform
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

/**
 * 应用级的连接中枢：保存已配对的 Mac、创建 [MacLink]、负责配对与「忘记这台 Mac」。
 * Activity 与前台服务共用同一个实例，所以界面退出后服务仍可保持连接。
 */
class LinkManager(private val app: Context) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    val store = PairedMacStore(app)
    val prefs = Preferences(app)
    private val discovery by lazy { MacDiscovery(app) }
    private val http = LanWebSocket.newClient()

    private val _paired = MutableStateFlow(store.load())
    val paired: StateFlow<PairedMac?> = _paired.asStateFlow()

    private val _state = MutableStateFlow(LinkState())
    val state: StateFlow<LinkState> = _state.asStateFlow()

    private var link: MacLink? = null
    private var mirror: Job? = null
    private val lanAttempts = AtomicInteger()

    fun deviceInfo() = DeviceInfo(
        id = store.deviceId,
        name = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}".take(60),
        kind = DeviceKind.PHONE,
        platform = Platform.ANDROID,
    )

    // MARK: - 生命周期

    @Synchronized
    fun start() {
        val mac = _paired.value ?: return
        if (link != null) return
        val l = MacLink(
            scope = scope,
            mac = mac,
            kind = DeviceKind.PHONE,
            lanFactory = { LanWebSocket(http, scope) { resolveLan() } },
            bleFactory = if (BlePermissions.supported(app)) ({ BleGattTransport(app, mac.macId, scope) }) else null,
            appVersion = BuildConfig.VERSION_NAME,
        )
        l.setPolicy(prefs.policy.value)
        l.setProximityReporting(prefs.reporting.value)
        link = l
        l.start()
        mirror = scope.launch {
            l.state.collect { s ->
                if (s.lan is ChannelState.Connected) lanAttempts.set(0)
                _state.value = s
            }
        }
    }

    @Synchronized
    fun stop() {
        mirror?.cancel(); mirror = null
        link?.stop(); link = null
        _state.value = LinkState()
    }

    /** 重新读取权限等外部条件后重建连接（例如刚授予蓝牙权限）。 */
    @Synchronized
    fun restart() { stop(); start() }

    /** 发现局域网内的 Mac（手动配对页使用）。 */
    fun discover() = discovery.discover()

    // MARK: - 局域网地址解析

    /** 首次直接用配对时保存的地址；失败重试时先用 Bonjour 重新定位（Mac 的 IP 可能变了）。 */
    private suspend fun resolveLan(): Pair<String, Int>? {
        val mac = _paired.value ?: return null
        if (lanAttempts.getAndIncrement() > 0) {
            discovery.find(mac.macId, 3_000)?.let { found ->
                if (found.host != mac.host || found.port != mac.port) {
                    val updated = mac.copy(host = found.host, port = found.port, macName = found.macName)
                    store.save(updated); _paired.value = updated
                }
                return found.host to found.port
            }
        }
        return mac.host to mac.port
    }

    // MARK: - 命令

    suspend fun send(cmd: Command): CommandResult = link?.send(cmd) ?: CommandResult.failure("not_connected", "未连接到 Mac")

    suspend fun refresh(): CommandResult = link?.refresh() ?: CommandResult.failure("not_connected", "未连接到 Mac")

    // MARK: - 配对

    suspend fun pair(url: PairingUrl): PairOutcome =
        doPair(url.host, url.port, url.code, url.macName, url.publicKey)

    suspend fun pairManual(found: FoundMac, code: String): PairOutcome =
        doPair(found.host, found.port, code, found.macName, null)

    private suspend fun doPair(host: String, port: Int, code: String, fallbackName: String, expectedPk: ByteArray?): PairOutcome {
        val device = deviceInfo()
        val transport = LanWebSocket(http, scope) { host to port }
        val outcome = PairingClient().pair(transport, code, device, expectedPk)
        if (outcome is PairOutcome.Success) {
            val mac = PairedMac(
                macId = outcome.mac.id, macName = outcome.mac.name.ifBlank { fallbackName },
                deviceId = device.id, deviceName = device.name, host = host, port = port, secret = outcome.secret,
            )
            stop()
            store.save(mac)
            _paired.value = mac
            start()
        }
        return outcome
    }

    /** 忘记这台 Mac：先请 Mac 删除本机的配对（尽力而为），再清除本地凭证。 */
    suspend fun forget(): CommandResult? {
        val remote = link?.send(Command.UnpairSelf, timeoutMs = 3_000)
        stop()
        store.clear()
        _paired.value = null
        return remote
    }

    // MARK: - 偏好

    fun setPolicy(p: ChannelPolicy) { prefs.setPolicy(p); link?.setPolicy(p) }
    fun setReporting(on: Boolean) { prefs.setReporting(on); link?.setProximityReporting(on) }
}
