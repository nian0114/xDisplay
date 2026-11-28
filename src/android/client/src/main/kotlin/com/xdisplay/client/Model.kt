package com.xdisplay.client

import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.StateSnapshot
import kotlinx.coroutines.flow.StateFlow

/** 一台已配对的 Mac。`secret` 只存在于内存，持久化时由应用层加密。 */
class PairedMac(
    val macId: String,
    val macName: String,
    val deviceId: String,
    val deviceName: String,
    val host: String,
    val port: Int,
    val secret: ByteArray,
) {
    fun copy(host: String = this.host, port: Int = this.port, macName: String = this.macName) =
        PairedMac(macId, macName, deviceId, deviceName, host, port, secret)
}

/** 到 Mac 的一条连接（局域网 WebSocket 或 BLE GATT）。回调可能来自任意线程。 */
interface Transport {
    val channel: ChannelKind

    /** 开始连接。连接成功触发 onOpen，之后每条完整消息触发 onMessage，断开触发 onClosed（只触发一次）。 */
    fun open(listener: Listener)

    /** 发送一条完整消息；返回 false 表示链路不可用。 */
    fun send(data: ByteArray): Boolean

    fun close()

    interface Listener {
        fun onOpen()
        fun onMessage(data: ByteArray)
        fun onClosed(reason: String?)
    }
}

/** BLE 通道额外提供该连接的 RSSI（dBm），断开时为 null。 */
interface RssiSource {
    val rssi: StateFlow<Int?>
}

interface Clock {
    fun nowMs(): Long

    object System : Clock {
        override fun nowMs() = java.lang.System.currentTimeMillis()
    }
}

enum class ChannelPolicy {
    /** 局域网优先，弱网 / 无网时自动改用 BLE。 */
    AUTO,

    /** 只使用 BLE，不依赖 Wi-Fi。 */
    BLE_ONLY,
}

sealed interface ChannelState {
    data object Off : ChannelState
    data object Connecting : ChannelState
    data object Connected : ChannelState
    data class Failed(val reason: String) : ChannelState

    val isConnected get() = this is Connected
}

data class LinkState(
    val lan: ChannelState = ChannelState.Off,
    val ble: ChannelState = ChannelState.Off,
    val snapshot: StateSnapshot? = null,
    /** 本机与 Mac 的 BLE 连接的 RSSI。 */
    val bleRssi: Int? = null,
    val lastError: String? = null,
) {
    val connected get() = lan.isConnected || ble.isConnected
    fun channel(kind: ChannelKind) = if (kind == ChannelKind.LAN) lan else ble
}

data class CommandResult(val ok: Boolean, val code: String? = null, val message: String? = null) {
    companion object {
        fun failure(code: String, message: String) = CommandResult(false, code, message)
    }
}
