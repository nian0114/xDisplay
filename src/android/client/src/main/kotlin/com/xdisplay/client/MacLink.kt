package com.xdisplay.client

import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.DeviceKind
import com.xdisplay.protocol.Direction
import com.xdisplay.protocol.Envelope
import com.xdisplay.protocol.ProtocolException
import com.xdisplay.protocol.ReplayGuard
import com.xdisplay.protocol.SessionKeys
import com.xdisplay.protocol.StateSnapshot
import com.xdisplay.protocol.Wire
import com.xdisplay.protocol.WireMessage
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * 与一台已配对 Mac 的连接管理器：
 * - 局域网与 BLE 两条通道各自监督、断线指数退避重连；
 * - 解密 / 鉴权 / 重放保护，维护最新状态快照；
 * - 命令按策略选择通道并等待 ack；
 * - 通过 BLE 每秒上报 RSSI，供 Mac 判定离座 / 回座。
 */
class MacLink(
    private val scope: CoroutineScope,
    private val mac: PairedMac,
    private val kind: DeviceKind,
    private val lanFactory: () -> Transport,
    private val bleFactory: (() -> Transport)? = null,
    private val clock: Clock = Clock.System,
    private val appVersion: String = "1.0",
    private val maxBackoffMs: Long = 15_000,
) {
    private val keys = SessionKeys(mac.secret)
    private val replay = ReplayGuard()
    private val _state = MutableStateFlow(LinkState())
    val state: StateFlow<LinkState> = _state.asStateFlow()

    private val transports = ConcurrentHashMap<ChannelKind, Transport>()
    private val pending = ConcurrentHashMap<String, CompletableDeferred<WireMessage>>()
    private val counter = AtomicInteger()
    private val jobs = mutableListOf<Job>()

    @Volatile private var started = false
    @Volatile private var policy = ChannelPolicy.AUTO
    @Volatile private var proximityReporting = true
    @Volatile private var clockOffsetMs = 0L
    @Volatile private var acceptNextState = true
    @Volatile private var lastRev = -1

    private fun now() = clock.nowMs() + clockOffsetMs

    // MARK: - 生命周期

    @Synchronized
    fun start() {
        if (started) return
        started = true
        jobs += supervise(ChannelKind.LAN)
        if (bleFactory != null) jobs += supervise(ChannelKind.BLE)
        jobs += scope.launch { reportProximityLoop() }
        jobs += scope.launch { keepAliveLoop() }
    }

    @Synchronized
    fun stop() {
        started = false
        jobs.forEach { it.cancel() }
        jobs.clear()
        transports.values.forEach { it.close() }
        transports.clear()
        pending.values.forEach { it.cancel() }
        pending.clear()
        _state.update { LinkState() }
    }

    fun setPolicy(p: ChannelPolicy) {
        policy = p
        // 切到仅 BLE 时立即放弃局域网连接；supervisor 随后进入 Off。
        if (p == ChannelPolicy.BLE_ONLY) transports[ChannelKind.LAN]?.close()
    }

    /** 是否通过 BLE 上报 RSSI（让这台手机充当近场传感器）。 */
    fun setProximityReporting(on: Boolean) { proximityReporting = on }

    // MARK: - 通道监督

    private fun wanted(channel: ChannelKind) = started && when (channel) {
        ChannelKind.LAN -> policy == ChannelPolicy.AUTO
        ChannelKind.BLE -> bleFactory != null
    }

    private fun setChannel(channel: ChannelKind, s: ChannelState) = _state.update {
        if (channel == ChannelKind.LAN) it.copy(lan = s) else it.copy(ble = s)
    }

    private fun supervise(channel: ChannelKind): Job = scope.launch {
        var backoff = 1_000L
        while (isActive) {
            if (!wanted(channel)) {
                setChannel(channel, ChannelState.Off)
                delay(300)
                continue
            }
            setChannel(channel, ChannelState.Connecting)
            val transport = (if (channel == ChannelKind.LAN) lanFactory else bleFactory!!)()
            val closed = CompletableDeferred<String?>()
            transports[channel] = transport
            transport.open(object : Transport.Listener {
                override fun onOpen() {
                    backoff = 1_000
                    acceptNextState = true
                    setChannel(channel, ChannelState.Connected)
                    scope.launch { sendMessage(channel, WireMessage.hello(appVersion, channel)) }
                }
                override fun onMessage(data: ByteArray) = handle(channel, data)
                override fun onClosed(reason: String?) { closed.complete(reason) }
            })
            val reason = closed.await()
            transports.remove(channel, transport)
            if (channel == ChannelKind.BLE) _state.update { it.copy(bleRssi = null) }
            if (!wanted(channel)) continue
            setChannel(channel, ChannelState.Failed(reason ?: "连接已断开"))
            delay(backoff)
            backoff = minOf(backoff * 2, maxBackoffMs)
        }
    }

    // MARK: - 收发

    private fun sendMessage(channel: ChannelKind, msg: WireMessage): Boolean {
        val t = transports[channel] ?: return false
        return try {
            val env = keys.seal(Wire.encode(msg), mac.deviceId, Direction.DEVICE_TO_MAC, nowMs = now())
            t.send(Wire.encode(env))
        } catch (e: Exception) {
            false
        }
    }

    private fun handle(channel: ChannelKind, data: ByteArray) {
        // 明文：只有 Mac 的时钟偏差提示
        if (Wire.peekType(data) != null) {
            Wire.parseClockSkew(data)?.let { serverTime ->
                clockOffsetMs = serverTime - clock.nowMs()
                _state.update { it.copy(lastError = "手机与 Mac 的时间相差较大，已自动校正") }
                scope.launch { sendMessage(channel, WireMessage.hello(appVersion, channel)) }
            }
            return
        }
        val env = Wire.decodeOrNull<Envelope>(data) ?: return
        if (env.dev != mac.deviceId) return
        val plain = try {
            keys.open(env, Direction.MAC_TO_DEVICE, nowMs = now(), replay = replay)
        } catch (e: ProtocolException) {
            return   // 无法认证 / 重放 / 过期：静默丢弃
        }
        val msg = Wire.decodeOrNull<WireMessage>(plain) ?: return
        when (msg.t) {
            "state" -> msg.s?.let(::acceptState)
            "ack" -> msg.id?.let { pending.remove(it)?.complete(msg) }
        }
    }

    private fun acceptState(s: StateSnapshot) {
        // 重连后 Mac 的 rev 可能重新计数，因此每次建立连接后的第一条状态无条件接受。
        if (acceptNextState || s.rev > lastRev) {
            acceptNextState = false
            lastRev = s.rev
            _state.update { it.copy(snapshot = s, lastError = null) }
        }
    }

    // MARK: - 命令

    private fun pickChannel(): ChannelKind? = when {
        policy == ChannelPolicy.AUTO && transports[ChannelKind.LAN] != null && _state.value.lan.isConnected -> ChannelKind.LAN
        _state.value.ble.isConnected && transports[ChannelKind.BLE] != null -> ChannelKind.BLE
        else -> null
    }

    suspend fun send(cmd: Command, timeoutMs: Long = 6_000): CommandResult {
        val channel = pickChannel() ?: return CommandResult.failure("not_connected", "未连接到 Mac")
        val id = "c${counter.incrementAndGet()}"
        val waiter = CompletableDeferred<WireMessage>()
        pending[id] = waiter
        if (!sendMessage(channel, WireMessage.cmd(id, cmd))) {
            pending.remove(id)
            return CommandResult.failure("send_failed", "发送失败，请稍后重试")
        }
        val ack = withTimeoutOrNull(timeoutMs) { waiter.await() }
        pending.remove(id)
        return if (ack == null) CommandResult.failure("timeout", "Mac 没有响应")
        else CommandResult(ack.ok == true, ack.code, ack.err)
    }

    /** 主动拉取最新状态快照（通道切换或蓝牙重连后也会自动执行）。 */
    suspend fun refresh(): CommandResult {
        acceptNextState = true
        return send(Command.StateGet)
    }

    // MARK: - 周期任务

    private suspend fun reportProximityLoop() {
        while (scope.isActive) {
            delay(1_000)
            if (!proximityReporting || !_state.value.ble.isConnected) continue
            val rssi = (transports[ChannelKind.BLE] as? RssiSource)?.rssi?.value
            _state.update { it.copy(bleRssi = rssi) }
            if (rssi != null && rssi in -120..0) sendMessage(ChannelKind.BLE, WireMessage.prox(kind, rssi))
        }
    }

    private suspend fun keepAliveLoop() {
        while (scope.isActive) {
            delay(25_000)
            if (_state.value.lan.isConnected) sendMessage(ChannelKind.LAN, WireMessage.ping)
        }
    }
}
