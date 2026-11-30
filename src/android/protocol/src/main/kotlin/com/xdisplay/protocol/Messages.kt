package com.xdisplay.protocol

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

// MARK: - 身份

@Serializable
data class MacInfo(val id: String, val name: String)

@Serializable
data class DeviceInfo(val id: String, val name: String, val kind: DeviceKind, val platform: Platform)

// MARK: - 配对（明文，尚未建立密钥）

@Serializable
data class PairChallenge(val t: String = "pair.challenge", val v: Int = XDProtocol.VERSION, val mac: MacInfo, val pk: String)

@Serializable
data class PairRequest(val t: String = "pair.req", val dev: DeviceInfo, val pk: String, val proof: String)

@Serializable
data class PairOK(val t: String = "pair.ok", val mac: MacInfo, val confirm: String)

@Serializable
data class PairError(val t: String = "pair.err", val code: String, val msg: String)

// MARK: - 命令

@Serializable
data class ProximityPatch(
    val automation: Boolean? = null,
    val autoLock: Boolean? = null,
    val watchProximity: Boolean? = null,
    /** watch / phone / any */
    val priority: String? = null,
    val threshold: Int? = null,
    val debounce: Int? = null,
    val guardActive: Boolean? = null,
    val guardInput: Boolean? = null,
    val guardVideo: Boolean? = null,
    val idleTimeout: Int? = null,
    /** "default" 或 "scene:<id>" */
    val awayAction: String? = null,
    /** "default" / "none" / "scene:<id>" */
    val returnAction: String? = null,
)

@Serializable
data class Payload(
    val id: String? = null,
    val on: Boolean? = null,
    val mode: String? = null,
    val prox: ProximityPatch? = null,
    val name: String? = null,
    val w: Int? = null,
    val h: Int? = null,
    val hidpi: Boolean? = null,
    val hz: Int? = null,
)

sealed interface Command {
    val action: String
    val payload: Payload?

    data object StateGet : Command { override val action = "state.get"; override val payload: Payload? = null }
    data class DisplaySet(val id: String, val on: Boolean) : Command {
        override val action = "display.set"; override val payload get() = Payload(id = id, on = on)
    }
    data class DisplayAll(val on: Boolean) : Command {
        override val action = "display.all"; override val payload get() = Payload(on = on)
    }
    /** mode: forever / 2h / 4h */
    data class AwakeSet(val on: Boolean, val mode: String? = null) : Command {
        override val action = "awake.set"; override val payload get() = Payload(on = on, mode = mode)
    }
    /** mode: app / system / null（跟随 Mac 偏好） */
    data class Lock(val mode: String? = null) : Command {
        override val action = "lock"; override val payload get() = Payload(mode = mode)
    }
    data object Unlock : Command { override val action = "unlock"; override val payload: Payload? = null }
    data class SceneRun(val id: String) : Command {
        override val action = "scene.run"; override val payload get() = Payload(id = id)
    }
    data class VirtualToggle(val id: String) : Command {
        override val action = "virtual.toggle"; override val payload get() = Payload(id = id)
    }
    data class VirtualAdd(val name: String?, val width: Int, val height: Int, val hidpi: Boolean? = null, val hz: Int? = null) : Command {
        override val action = "virtual.add"; override val payload get() = Payload(name = name, w = width, h = height, hidpi = hidpi, hz = hz)
    }
    data class Proximity(val patch: ProximityPatch) : Command {
        override val action = "prox.settings"; override val payload get() = Payload(prox = patch)
    }
    /** 设备主动解除自己与这台 Mac 的配对（"忘记这台 Mac"）。 */
    data object UnpairSelf : Command { override val action = "device.unpair"; override val payload: Payload? = null }

    companion object {
        fun from(action: String, p: Payload?): Command? = when (action) {
            "state.get" -> StateGet
            "display.set" -> if (p?.id != null && p.on != null) DisplaySet(p.id, p.on) else null
            "display.all" -> p?.on?.let(::DisplayAll)
            "awake.set" -> p?.on?.let { AwakeSet(it, p.mode) }
            "lock" -> Lock(p?.mode)
            "unlock" -> Unlock
            "scene.run" -> p?.id?.let(::SceneRun)
            "virtual.toggle" -> p?.id?.let(::VirtualToggle)
            "virtual.add" -> if (p?.w != null && p.h != null) VirtualAdd(p.name, p.w, p.h, p.hidpi, p.hz) else null
            "prox.settings" -> p?.prox?.let(::Proximity)
            "device.unpair" -> UnpairSelf
            else -> null
        }
    }
}

// MARK: - 状态快照

@Serializable
data class StateSnapshot(
    val rev: Int,
    val mac: MacInfo,
    val displays: List<Display>,
    val virtuals: List<Virtual>,
    val awake: Awake,
    /** none / app / system */
    val lock: String,
    val lockMode: String,
    val scenes: List<Scene>,
    val sceneRun: SceneRun? = null,
    val prox: Proximity,
) {
    @Serializable
    data class Display(val id: String, val name: String, val conn: String, val res: String, val builtin: Boolean, val online: Boolean)

    @Serializable
    data class Virtual(val id: String, val name: String, val res: String, val hz: Int, val hidpi: Boolean, val enabled: Boolean)

    @Serializable
    data class Awake(val on: Boolean, val mode: String, val remain: Int? = null)

    @Serializable
    data class Scene(val id: String, val name: String, val icon: String, val shortcut: String? = null, val custom: Boolean)

    @Serializable
    data class SceneRun(val id: String, val index: Int)

    @Serializable
    data class Sensor(val kind: String, val connected: Boolean, val rssi: Int? = null)

    @Serializable
    data class Proximity(
        val automation: Boolean,
        val autoLock: Boolean,
        val watchProximity: Boolean,
        val priority: String,
        val threshold: Int,
        val debounce: Int,
        val guardActive: Boolean = true,
        val guardInput: Boolean = true,
        val guardVideo: Boolean = true,
        val idleTimeout: Int = 30,
        /** "default" 或 "scene:<id>" */
        val awayAction: String = "default",
        /** "default" / "none" / "scene:<id>" */
        val returnAction: String = "default",
        /** near / leaving / deferred / away / returning */
        val phase: String,
        val countdown: Int,
        val deferReason: String? = null,
        val sensors: List<Sensor>,
    )

    val externals get() = displays.filter { !it.builtin }
    val externalsOnline get() = externals.count { it.online }
}

// MARK: - 加密后的明文消息

/** 信封解密后的 JSON。设备→Mac：hello / cmd / prox / ping；Mac→设备：state / ack / pong。 */
@Serializable
data class WireMessage(
    val t: String,
    val id: String? = null,
    val app: String? = null,
    val channel: ChannelKind? = null,
    val a: String? = null,
    val p: Payload? = null,
    val sensor: DeviceKind? = null,
    val rssi: Int? = null,
    val ok: Boolean? = null,
    val err: String? = null,
    val code: String? = null,
    val s: StateSnapshot? = null,
) {
    companion object {
        fun hello(app: String, channel: ChannelKind) = WireMessage(t = "hello", app = app, channel = channel)
        fun cmd(id: String, c: Command) = WireMessage(t = "cmd", id = id, a = c.action, p = c.payload)
        fun prox(sensor: DeviceKind, rssi: Int) = WireMessage(t = "prox", sensor = sensor, rssi = rssi)
        val ping = WireMessage(t = "ping")
    }
}

object Wire {
    val json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
    }

    inline fun <reified T> encode(v: T): ByteArray = json.encodeToString(kotlinx.serialization.serializer<T>(), v).toByteArray()
    inline fun <reified T> decode(data: ByteArray): T = json.decodeFromString(kotlinx.serialization.serializer<T>(), String(data))
    inline fun <reified T> decodeOrNull(data: ByteArray): T? = runCatching { decode<T>(data) }.getOrNull()

    /** 读取顶层 `t` 字段，用于区分明文配对消息与加密信封（信封没有 `t`）。 */
    fun peekType(data: ByteArray): String? = runCatching {
        ((json.parseToJsonElement(String(data)) as? JsonObject)?.get("t") as? JsonPrimitive)?.contentOrNull
    }.getOrNull()

    /** Mac 在时间戳偏差过大时返回的明文提示：`{"t":"err","code":"clock_skew","serverTime":…}`。 */
    fun parseClockSkew(data: ByteArray): Long? = runCatching {
        val o = json.parseToJsonElement(String(data)) as? JsonObject ?: return null
        if ((o["t"] as? JsonPrimitive)?.contentOrNull == "err" && (o["code"] as? JsonPrimitive)?.contentOrNull == "clock_skew") {
            (o["serverTime"] as? JsonPrimitive)?.contentOrNull?.toLongOrNull()
        } else null
    }.getOrNull()
}
