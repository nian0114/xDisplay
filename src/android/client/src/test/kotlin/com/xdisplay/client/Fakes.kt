package com.xdisplay.client

import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.DeviceInfo
import com.xdisplay.protocol.Direction
import com.xdisplay.protocol.Envelope
import com.xdisplay.protocol.MacInfo
import com.xdisplay.protocol.PairChallenge
import com.xdisplay.protocol.PairError
import com.xdisplay.protocol.PairOK
import com.xdisplay.protocol.PairRequest
import com.xdisplay.protocol.PairingCrypto
import com.xdisplay.protocol.ProtocolException
import com.xdisplay.protocol.ReplayGuard
import com.xdisplay.protocol.SessionKeys
import com.xdisplay.protocol.StateSnapshot
import com.xdisplay.protocol.Wire
import com.xdisplay.protocol.WireMessage
import com.xdisplay.protocol.b64
import com.xdisplay.protocol.fromB64
import kotlinx.coroutines.flow.MutableStateFlow

const val BASE_TIME = 1_800_000_000_000L

/** 用与真实 Mac 相同的协议实现的假 Mac：配对、解密、应答命令、推送状态。 */
class FakeMac(var nowMs: () -> Long = { BASE_TIME }) {
    val info = MacInfo("53f2cf28", "测试 Mac")
    private val pairKeys = PairingCrypto.generateKeyPair()
    val publicKey: ByteArray get() = pairKeys.publicKey

    var code: String? = null
    var corruptConfirm = false
    var refuseConnections = false
    var respond = true
    var rev = 1
    var snapshot = sampleSnapshot()
    var commandResult: (Command) -> CommandResult = { CommandResult(true) }

    private val devices = HashMap<String, Pair<DeviceInfo, ByteArray>>()
    private val replay = ReplayGuard()
    private val authenticated = HashMap<FakeTransport, String>()
    val connections = mutableListOf<FakeTransport>()

    /** 解密后的、设备发来的全部消息（按顺序）。 */
    val received = mutableListOf<Pair<ChannelKind, WireMessage>>()
    val commands get() = received.mapNotNull { (_, m) -> if (m.t == "cmd") Command.from(m.a!!, m.p) else null }
    val proxReports get() = received.filter { it.second.t == "prox" }
    val pairedDeviceIds get() = devices.keys.toSet()

    fun connect(t: FakeTransport) {
        connections += t
        code?.let { t.deliver(Wire.encode(PairChallenge(mac = info, pk = pairKeys.publicKey.b64()))) }
    }

    fun disconnected(t: FakeTransport) { authenticated.remove(t); connections.remove(t) }

    fun receive(t: FakeTransport, data: ByteArray) {
        if (Wire.peekType(data) == "pair.req") return handlePair(t, data)
        val env = Wire.decodeOrNull<Envelope>(data) ?: return
        val (_, secret) = devices[env.dev] ?: return
        val plain = try {
            SessionKeys(secret).open(env, Direction.DEVICE_TO_MAC, nowMs = nowMs(), replay = replay)
        } catch (e: ProtocolException) {
            if (e.reason == ProtocolException.Reason.CLOCK_SKEW) {
                t.deliver("""{"t":"err","code":"clock_skew","serverTime":${nowMs()}}""".toByteArray())
            }
            return
        }
        val msg = Wire.decodeOrNull<WireMessage>(plain) ?: return
        authenticated[t] = env.dev
        received += t.channel to msg
        if (!respond) return
        when (msg.t) {
            "hello" -> send(t, WireMessage(t = "state", s = snapshot.copy(rev = rev)))
            "ping" -> send(t, WireMessage(t = "pong"))
            "cmd" -> {
                val cmd = Command.from(msg.a ?: "", msg.p)
                val r = if (cmd == null) CommandResult.failure("bad_request", "不支持的命令") else commandResult(cmd)
                send(t, WireMessage(t = "ack", id = msg.id, ok = r.ok, code = r.code, err = r.message))
                if (cmd == Command.StateGet) send(t, WireMessage(t = "state", s = snapshot.copy(rev = rev)))
                if (cmd == Command.UnpairSelf && r.ok) devices.remove(env.dev)
            }
        }
    }

    private fun handlePair(t: FakeTransport, data: ByteArray) {
        val req = Wire.decodeOrNull<PairRequest>(data) ?: return
        val pairingCode = code
        val devPk = req.pk.fromB64()
        val proof = req.proof.fromB64()
        if (pairingCode == null || devPk == null || proof == null) {
            return t.deliver(Wire.encode(PairError(code = "not_pairing", msg = "Mac 当前不在配对模式")))
        }
        val expected = PairingCrypto.proof(pairingCode, pairKeys.publicKey, devPk, req.dev.id)
        if (!expected.contentEquals(proof)) return t.deliver(Wire.encode(PairError(code = "bad_proof", msg = "配对码不正确")))
        val secret = PairingCrypto.deriveSecret(pairKeys.privateKey, devPk, pairingCode, req.dev.id)
        devices[req.dev.id] = req.dev to secret
        code = null
        val confirm = PairingCrypto.confirm(secret, pairKeys.publicKey, devPk).also { if (corruptConfirm) it[0] = (it[0].toInt() xor 1).toByte() }
        t.deliver(Wire.encode(PairOK(mac = info, confirm = confirm.b64())))
    }

    /** 设备已配对且已发过消息的连接。 */
    fun secretFor(deviceId: String) = devices[deviceId]?.second

    fun send(t: FakeTransport, msg: WireMessage, nowOverride: Long? = null) {
        val deviceId = authenticated[t] ?: return
        val secret = devices[deviceId]?.second ?: return
        val env = SessionKeys(secret).seal(Wire.encode(msg), deviceId, Direction.MAC_TO_DEVICE, nowMs = nowOverride ?: nowMs())
        t.deliver(Wire.encode(env))
    }

    /** 向所有已鉴权的连接推送最新状态。 */
    fun push(newSnapshot: StateSnapshot = snapshot, newRev: Int = ++rev) {
        snapshot = newSnapshot
        rev = newRev
        for (t in authenticated.keys.toList()) send(t, WireMessage(t = "state", s = newSnapshot.copy(rev = newRev)))
    }

    /** 预先登记一台设备（跳过配对流程）。 */
    fun register(device: DeviceInfo, secret: ByteArray) { devices[device.id] = device to secret }
}

class FakeTransport(
    override val channel: ChannelKind,
    private val mac: FakeMac,
) : Transport, RssiSource {
    override val rssi = MutableStateFlow<Int?>(null)
    private var listener: Transport.Listener? = null
    var closed = false
        private set
    var openedCount = 0

    override fun open(listener: Transport.Listener) {
        this.listener = listener
        if (mac.refuseConnections) {
            closed = true
            listener.onClosed("连接被拒绝")
            return
        }
        mac.connect(this)
        openedCount++
        listener.onOpen()
    }

    override fun send(data: ByteArray): Boolean {
        if (closed) return false
        mac.receive(this, data)
        return true
    }

    fun deliver(bytes: ByteArray) { if (!closed) listener?.onMessage(bytes) }

    /** 模拟链路中断。 */
    fun drop(reason: String = "链路中断") {
        if (closed) return
        closed = true
        mac.disconnected(this)
        listener?.onClosed(reason)
    }

    override fun close() {
        if (closed) return
        closed = true
        mac.disconnected(this)
        listener?.onClosed(null)
    }
}

fun sampleSnapshot() = StateSnapshot(
    rev = 1,
    mac = MacInfo("53f2cf28", "测试 Mac"),
    displays = listOf(
        StateSnapshot.Display("uuid-1", "DELL U2518D", "外接", "2560 × 1440 · 60Hz", builtin = false, online = true),
    ),
    virtuals = emptyList(),
    awake = StateSnapshot.Awake(on = false, mode = "forever"),
    lock = "none",
    lockMode = "app",
    scenes = listOf(StateSnapshot.Scene("away", "AI 离座挂机", "moon", "⌥⇧A", custom = false)),
    prox = StateSnapshot.Proximity(
        automation = true, autoLock = true, watchProximity = true, priority = "watch", threshold = -60, debounce = 5,
        phase = "near", countdown = 0, sensors = emptyList(),
    ),
)

fun pairedMac(secret: ByteArray = ByteArray(32) { it.toByte() }, deviceId: String = "dev-1") =
    PairedMac("53f2cf28", "测试 Mac", deviceId, "Pixel", "192.168.1.10", 8420, secret)

fun deviceInfo(id: String = "dev-1") =
    DeviceInfo(id, "Pixel", com.xdisplay.protocol.DeviceKind.PHONE, com.xdisplay.protocol.Platform.ANDROID)
