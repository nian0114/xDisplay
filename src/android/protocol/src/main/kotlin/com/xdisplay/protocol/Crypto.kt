package com.xdisplay.protocol

import kotlinx.serialization.Serializable
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.params.HKDFParameters
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class ProtocolException(val reason: Reason, val serverTime: Long? = null) : Exception(reason.name) {
    enum class Reason { BAD_ENVELOPE, UNSUPPORTED_VERSION, CLOCK_SKEW, REPLAY, AUTH_FAILED }
}

enum class Direction(val label: String) {
    DEVICE_TO_MAC("d2m"),
    MAC_TO_DEVICE("m2d"),
}

/**
 * 加密信封。除 `dev`、`ts` 外全部内容均在密文中。
 * `c` = Base64(密文 ‖ 16 字节 GCM 标签)，`n` = Base64(12 字节随机数)，AAD = "xd1|<dev>|<ts>|<direction>"。
 */
@Serializable
data class Envelope(val v: Int = XDProtocol.VERSION, val dev: String, val ts: Long, val n: String, val c: String)

/** 防重放：记录时间窗口内见过的随机数。 */
class ReplayGuard(private val windowMs: Long = XDProtocol.MAX_CLOCK_SKEW_MS * 2) {
    private val seen = HashMap<String, Long>()

    /** 返回 false 表示重复。 */
    @Synchronized
    fun register(nonce: String, nowMs: Long = System.currentTimeMillis()): Boolean {
        if (seen.size > 2048) seen.entries.removeIf { nowMs - it.value >= windowMs }
        val t = seen[nonce]
        if (t != null && nowMs - t < windowMs) return false
        seen[nonce] = nowMs
        return true
    }
}

internal object Kdf {
    fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val gen = HKDFBytesGenerator(SHA256Digest())
        gen.init(HKDFParameters(ikm, salt, info))
        return ByteArray(length).also { gen.generateBytes(it, 0, length) }
    }

    fun hmacSha256(key: ByteArray, message: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(message)
    }

    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = java.security.MessageDigest.isEqual(a, b)
}

/** 由配对得到的 32 字节共享密钥派生出两个方向独立的会话密钥。 */
class SessionKeys(secret: ByteArray) {
    private val d2m = Kdf.hkdfSha256(secret, ByteArray(0), "xdisplay-v1 d2m".toByteArray(), 32)
    private val m2d = Kdf.hkdfSha256(secret, ByteArray(0), "xdisplay-v1 m2d".toByteArray(), 32)
    private val random = SecureRandom()

    private fun key(d: Direction) = if (d == Direction.DEVICE_TO_MAC) d2m else m2d

    private fun aad(dev: String, ts: Long, d: Direction) = "xd1|$dev|$ts|${d.label}".toByteArray()

    /** `nonce` 仅用于测试向量，生产环境必须使用随机值（默认）。 */
    fun seal(
        plaintext: ByteArray,
        device: String,
        direction: Direction,
        nowMs: Long = System.currentTimeMillis(),
        nonce: ByteArray? = null,
    ): Envelope {
        val iv = nonce ?: ByteArray(12).also { random.nextBytes(it) }
        require(iv.size == 12) { "GCM 随机数必须是 12 字节" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key(direction), "AES"), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad(device, nowMs, direction))
        return Envelope(dev = device, ts = nowMs, n = iv.b64(), c = cipher.doFinal(plaintext).b64())
    }

    fun open(
        env: Envelope,
        direction: Direction,
        nowMs: Long = System.currentTimeMillis(),
        replay: ReplayGuard? = null,
    ): ByteArray {
        if (env.v != XDProtocol.VERSION) throw ProtocolException(ProtocolException.Reason.UNSUPPORTED_VERSION)
        if (kotlin.math.abs(nowMs - env.ts) > XDProtocol.MAX_CLOCK_SKEW_MS) {
            throw ProtocolException(ProtocolException.Reason.CLOCK_SKEW, serverTime = nowMs)
        }
        val iv = env.n.fromB64()
        val ct = env.c.fromB64()
        if (iv == null || iv.size != 12 || ct == null || ct.size < 16) throw ProtocolException(ProtocolException.Reason.BAD_ENVELOPE)
        val plain = try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key(direction), "AES"), GCMParameterSpec(128, iv))
            cipher.updateAAD(aad(env.dev, env.ts, direction))
            cipher.doFinal(ct)
        } catch (e: java.security.GeneralSecurityException) {
            throw ProtocolException(ProtocolException.Reason.AUTH_FAILED)
        }
        // 认证通过后才登记随机数，避免未认证流量污染缓存。
        if (replay != null && !replay.register(env.n, nowMs)) throw ProtocolException(ProtocolException.Reason.REPLAY)
        return plain
    }
}
