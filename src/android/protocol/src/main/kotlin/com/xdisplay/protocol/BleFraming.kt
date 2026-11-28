package com.xdisplay.protocol

/**
 * BLE 单次写入 / 通知受 MTU 限制，长消息按 3 字节头分片：
 * `[msgID: u8][index: u8][total: u8][payload…]`。
 */
object BleChunker {
    const val HEADER_SIZE = 3

    /** `maxPacket` 为单个 BLE 数据包的最大长度（含头）。超出 255 片返回 null。 */
    fun split(data: ByteArray, msgId: Int, maxPacket: Int): List<ByteArray>? {
        val body = maxPacket - HEADER_SIZE
        if (body <= 0) return null
        val total = maxOf(1, (data.size + body - 1) / body)
        if (total > 255) return null
        return (0 until total).map { i ->
            val from = i * body
            val to = minOf(data.size, from + body)
            byteArrayOf(msgId.toByte(), i.toByte(), total.toByte()) + data.copyOfRange(from, to)
        }
    }
}

/** 重组分片。同一 `msgID` 的新消息（index 0）会丢弃未完成的旧残片。 */
class BleReassembler(private val maxBytes: Int = XDProtocol.MAX_MESSAGE_BYTES) {
    private class Partial(val total: Int) {
        val parts = HashMap<Int, ByteArray>()
        var bytes = 0
    }

    private val partials = HashMap<Int, Partial>()

    /** 收齐后返回完整消息，否则返回 null。 */
    @Synchronized
    fun feed(packet: ByteArray): ByteArray? {
        if (packet.size <= BleChunker.HEADER_SIZE) return null
        val id = packet[0].toInt() and 0xFF
        val index = packet[1].toInt() and 0xFF
        val total = packet[2].toInt() and 0xFF
        if (total < 1 || index >= total) return null
        val payload = packet.copyOfRange(BleChunker.HEADER_SIZE, packet.size)

        val existing = partials[id]
        if (index == 0 || existing == null || existing.total != total) partials[id] = Partial(total)
        val p = partials.getValue(id)
        if (!p.parts.containsKey(index)) {
            p.bytes += payload.size
            p.parts[index] = payload
        }
        if (p.bytes > maxBytes) { partials.remove(id); return null }
        if (p.parts.size == total) {
            partials.remove(id)
            val out = java.io.ByteArrayOutputStream()
            for (i in 0 until total) out.write(p.parts[i] ?: ByteArray(0))
            return out.toByteArray()
        }
        return null
    }

    @Synchronized
    fun reset() = partials.clear()
}
