package com.xdisplay.protocol

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.Base64

/** 线上协议常量，详见 docs/PROTOCOL.md。 */
object XDProtocol {
    const val VERSION = 1

    // 局域网
    const val BONJOUR_TYPE = "_xdisplay._tcp"
    const val DEFAULT_PORT = 8420
    const val WEB_SOCKET_PATH = "/xd/v1"

    // BLE GATT
    const val BLE_SERVICE = "7A1C0001-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    /** 16-bit 精简发现 UUID（0x7A1C），避免 Mac 端 128-bit 广播槽位被其他 App 占满时被挤入 Android 不可见的 Overflow Area。 */
    const val BLE_DISCOVERY_SERVICE = "00007A1C-0000-1000-8000-00805F9B34FB"
    const val BLE_COMMAND_CHARACTERISTIC = "7A1C0002-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    const val BLE_NOTIFY_CHARACTERISTIC = "7A1C0003-5D2E-4B8A-9C3F-0E5D1A2B3C4D"
    const val BLE_INFO_CHARACTERISTIC = "7A1C0004-5D2E-4B8A-9C3F-0E5D1A2B3C4D"

    // 安全参数
    const val MAX_CLOCK_SKEW_MS = 60_000L
    const val MAX_MESSAGE_BYTES = 64 * 1024
}

@Serializable
enum class DeviceKind {
    @SerialName("phone") PHONE,
    @SerialName("watch") WATCH,
}

@Serializable
enum class Platform {
    @SerialName("ios") IOS,
    @SerialName("android") ANDROID,
    @SerialName("watchos") WATCHOS,
}

@Serializable
enum class ChannelKind {
    @SerialName("lan") LAN,
    @SerialName("ble") BLE,
}

fun ByteArray.b64(): String = Base64.getEncoder().encodeToString(this)
fun String.fromB64(): ByteArray? = runCatching { Base64.getDecoder().decode(this) }.getOrNull()

/** URL 安全的 Base64（无填充），用于二维码。 */
fun ByteArray.b64url(): String = Base64.getUrlEncoder().withoutPadding().encodeToString(this)
fun String.fromB64url(): ByteArray? = runCatching { Base64.getUrlDecoder().decode(this) }.getOrNull()
