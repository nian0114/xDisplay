package com.xdisplay.protocol

import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.SecureRandom

class X25519KeyPair(val privateKey: ByteArray, val publicKey: ByteArray)

/**
 * 配对密码学（与 Swift 实现逐字节一致，见 docs/PROTOCOL.md 第 4 节与测试向量）。
 *
 * proof   = HMAC-SHA256(UTF8(code), "xd-pair-v1" ‖ macPk ‖ devPk ‖ UTF8(devId))
 * secret  = HKDF-SHA256(X25519(devPriv, macPk), salt = UTF8(code), info = "xdisplay-v1 device-key|" + devId, 32)
 * confirm = HMAC-SHA256(secret, "xd-pair-ok" ‖ macPk ‖ devPk)
 */
object PairingCrypto {
    fun generateKeyPair(random: SecureRandom = SecureRandom()): X25519KeyPair =
        fromPrivate(X25519PrivateKeyParameters(random).encoded)

    fun fromPrivate(privateKey: ByteArray): X25519KeyPair {
        val priv = X25519PrivateKeyParameters(privateKey, 0)
        return X25519KeyPair(priv.encoded, priv.generatePublicKey().encoded)
    }

    fun proof(code: String, macPublicKey: ByteArray, devicePublicKey: ByteArray, deviceId: String): ByteArray =
        Kdf.hmacSha256(code.toByteArray(), "xd-pair-v1".toByteArray() + macPublicKey + devicePublicKey + deviceId.toByteArray())

    fun deriveSecret(privateKey: ByteArray, peerPublicKey: ByteArray, code: String, deviceId: String): ByteArray {
        val agreement = X25519Agreement()
        agreement.init(X25519PrivateKeyParameters(privateKey, 0))
        val shared = ByteArray(agreement.agreementSize)
        agreement.calculateAgreement(X25519PublicKeyParameters(peerPublicKey, 0), shared, 0)
        return Kdf.hkdfSha256(shared, code.toByteArray(), "xdisplay-v1 device-key|$deviceId".toByteArray(), 32)
    }

    fun confirm(secret: ByteArray, macPublicKey: ByteArray, devicePublicKey: ByteArray): ByteArray =
        Kdf.hmacSha256(secret, "xd-pair-ok".toByteArray() + macPublicKey + devicePublicKey)

    fun verifyConfirm(expectedBase64: String, secret: ByteArray, macPublicKey: ByteArray, devicePublicKey: ByteArray): Boolean {
        val got = expectedBase64.fromB64() ?: return false
        return Kdf.constantTimeEquals(got, confirm(secret, macPublicKey, devicePublicKey))
    }
}

/** 二维码内容：`xdisplay://pair?v=1&mac=…&name=…&host=…&port=…&pk=<base64url>&code=<6 位>`。 */
data class PairingUrl(
    val macId: String,
    val macName: String,
    val host: String,
    val port: Int,
    val publicKey: ByteArray,
    val code: String,
) {
    override fun equals(other: Any?) = other is PairingUrl && macId == other.macId && macName == other.macName &&
        host == other.host && port == other.port && publicKey.contentEquals(other.publicKey) && code == other.code

    override fun hashCode() = macId.hashCode() * 31 + code.hashCode()

    fun toUrlString(): String {
        fun enc(s: String) = URLEncoder.encode(s, "UTF-8").replace("+", "%20")
        return "xdisplay://pair?v=${XDProtocol.VERSION}&mac=${enc(macId)}&name=${enc(macName)}&host=${enc(host)}" +
            "&port=$port&pk=${publicKey.b64url()}&code=$code"
    }

    companion object {
        fun parse(text: String): PairingUrl? {
            val trimmed = text.trim()
            val prefix = "xdisplay://pair?"
            if (!trimmed.startsWith(prefix)) return null
            val q = trimmed.removePrefix(prefix).split("&").mapNotNull {
                val i = it.indexOf('=')
                if (i <= 0) null else it.substring(0, i) to runCatching { URLDecoder.decode(it.substring(i + 1), "UTF-8") }.getOrNull()
            }.toMap()
            if (q["v"] != XDProtocol.VERSION.toString()) return null
            val pk = q["pk"]?.fromB64url()?.takeIf { it.size == 32 } ?: return null
            val port = q["port"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val code = q["code"]?.takeIf { it.length == 6 && it.all(Char::isDigit) } ?: return null
            return PairingUrl(
                macId = q["mac"] ?: return null,
                macName = q["name"] ?: return null,
                host = q["host"]?.takeIf { it.isNotEmpty() } ?: return null,
                port = port, publicKey = pk, code = code,
            )
        }
    }
}
