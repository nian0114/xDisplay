package com.xdisplay.client

import com.xdisplay.protocol.DeviceInfo
import com.xdisplay.protocol.MacInfo
import com.xdisplay.protocol.PairChallenge
import com.xdisplay.protocol.PairError
import com.xdisplay.protocol.PairOK
import com.xdisplay.protocol.PairRequest
import com.xdisplay.protocol.PairingCrypto
import com.xdisplay.protocol.Wire
import com.xdisplay.protocol.b64
import com.xdisplay.protocol.fromB64
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withTimeoutOrNull

sealed interface PairOutcome {
    class Success(val mac: MacInfo, val secret: ByteArray) : PairOutcome

    /** Mac 明确拒绝：not_pairing / bad_proof / locked / bad_request。 */
    data class Rejected(val code: String, val message: String) : PairOutcome

    /** 没有走到 Mac 的结论：连接失败、超时，或安全校验未通过。 */
    data class Failed(val message: String, val securityIssue: Boolean = false) : PairOutcome
}

/**
 * 通过局域网完成配对握手（docs/PROTOCOL.md 第 4 节）。
 *
 * 扫码配对时传入二维码里的 `expectedMacPublicKey`，收到的 challenge 必须与之完全一致，否则中止（防中间人）。
 * 手动输入配对码时传 null，安全性依赖配对码的一次性与错误次数限制。
 */
class PairingClient(private val timeoutMs: Long = 8_000) {
    suspend fun pair(
        transport: Transport,
        code: String,
        device: DeviceInfo,
        expectedMacPublicKey: ByteArray? = null,
    ): PairOutcome {
        val inbox = Channel<ByteArray>(Channel.UNLIMITED)
        val opened = CompletableDeferred<Unit>()
        val closed = CompletableDeferred<String?>()
        transport.open(object : Transport.Listener {
            override fun onOpen() { opened.complete(Unit) }
            override fun onMessage(data: ByteArray) { inbox.trySend(data) }
            override fun onClosed(reason: String?) {
                closed.complete(reason)
                opened.completeExceptionally(IllegalStateException(reason ?: "连接已关闭"))
                inbox.close()
            }
        })
        try {
            withTimeoutOrNull(timeoutMs) { opened.await() } ?: return PairOutcome.Failed("无法连接到 Mac")
            val challengeRaw = withTimeoutOrNull(timeoutMs) { inbox.receiveCatching().getOrNull() }
                ?: return PairOutcome.Failed("Mac 没有响应：请确认 Mac 上已点击「开始配对」")
            val challenge = Wire.decodeOrNull<PairChallenge>(challengeRaw)
                ?.takeIf { it.t == "pair.challenge" } ?: return PairOutcome.Failed("收到无法识别的配对消息")
            val macPk = challenge.pk.fromB64()?.takeIf { it.size == 32 } ?: return PairOutcome.Failed("Mac 公钥无效")
            if (expectedMacPublicKey != null && !expectedMacPublicKey.contentEquals(macPk)) {
                return PairOutcome.Failed("Mac 公钥与二维码不一致，已中止（可能存在中间人）", securityIssue = true)
            }

            val keys = PairingCrypto.generateKeyPair()
            val proof = PairingCrypto.proof(code, macPk, keys.publicKey, device.id)
            if (!transport.send(Wire.encode(PairRequest(dev = device, pk = keys.publicKey.b64(), proof = proof.b64())))) {
                return PairOutcome.Failed("发送配对请求失败")
            }

            val replyRaw = withTimeoutOrNull(timeoutMs) { inbox.receiveCatching().getOrNull() }
                ?: return PairOutcome.Failed("配对无响应")
            Wire.decodeOrNull<PairError>(replyRaw)?.takeIf { it.t == "pair.err" }?.let {
                return PairOutcome.Rejected(it.code, it.msg)
            }
            val ok = Wire.decodeOrNull<PairOK>(replyRaw)?.takeIf { it.t == "pair.ok" }
                ?: return PairOutcome.Failed("无法解析配对回复")
            val secret = PairingCrypto.deriveSecret(keys.privateKey, macPk, code, device.id)
            if (!PairingCrypto.verifyConfirm(ok.confirm, secret, macPk, keys.publicKey)) {
                return PairOutcome.Failed("Mac 的确认码不匹配，已中止", securityIssue = true)
            }
            return PairOutcome.Success(ok.mac, secret)
        } catch (e: IllegalStateException) {
            return PairOutcome.Failed(e.message ?: "连接中断")
        } finally {
            transport.close()
        }
    }
}
