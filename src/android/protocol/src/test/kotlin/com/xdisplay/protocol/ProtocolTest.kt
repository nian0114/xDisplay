package com.xdisplay.protocol

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.util.Base64

private fun bytes(range: IntRange) = ByteArray(range.count()) { (range.first + it).toByte() }

class EnvelopeTest {
    private val secret = bytes(0..31)

    /** 与 Swift 的 testKnownVector 完全相同的输入与输出（docs/PROTOCOL.md「测试向量」）。 */
    @Test fun knownVectorMatchesSwiftImplementation() {
        val keys = SessionKeys(secret)
        val nonce = ByteArray(12) { (0xA0 + it).toByte() }
        val env = keys.seal("""{"t":"ping"}""".toByteArray(), "dev-1", Direction.DEVICE_TO_MAC, nowMs = 1_700_000_000_000, nonce = nonce)
        assertEquals("oKGio6Slpqeoqaqr", env.n)
        assertEquals("MmGNzvJWlwl5v/gk3aIp1GHv4eVz5piPjEPlcQ==", env.c)
        assertEquals(1_700_000_000_000, env.ts)
    }

    @Test fun roundTrip() {
        val keys = SessionKeys(secret)
        val env = keys.seal("hello".toByteArray(), "dev-1", Direction.DEVICE_TO_MAC)
        assertEquals("hello", String(keys.open(env, Direction.DEVICE_TO_MAC)))
    }

    @Test fun macToDeviceDirectionIsIndependent() {
        val keys = SessionKeys(secret)
        val env = keys.seal("x".toByteArray(), "d", Direction.MAC_TO_DEVICE)
        expect(ProtocolException.Reason.AUTH_FAILED) { keys.open(env, Direction.DEVICE_TO_MAC) }
        assertEquals("x", String(keys.open(env, Direction.MAC_TO_DEVICE)))
    }

    @Test fun tamperedFieldsFail() {
        val keys = SessionKeys(secret)
        val env = keys.seal("payload".toByteArray(), "d", Direction.DEVICE_TO_MAC)
        val flipped = Base64.getDecoder().decode(env.c).also { it[0] = (it[0].toInt() xor 1).toByte() }
        for (bad in listOf(env.copy(dev = "other"), env.copy(ts = env.ts + 1), env.copy(c = Base64.getEncoder().encodeToString(flipped)))) {
            expect(ProtocolException.Reason.AUTH_FAILED) { keys.open(bad, Direction.DEVICE_TO_MAC) }
        }
    }

    @Test fun wrongKeyFails() {
        val env = SessionKeys(secret).seal("x".toByteArray(), "d", Direction.DEVICE_TO_MAC)
        expect(ProtocolException.Reason.AUTH_FAILED) { SessionKeys(ByteArray(32) { 9 }).open(env, Direction.DEVICE_TO_MAC) }
    }

    @Test fun clockSkewCarriesServerTime() {
        val keys = SessionKeys(secret)
        val now = System.currentTimeMillis()
        val env = keys.seal("x".toByteArray(), "d", Direction.DEVICE_TO_MAC, nowMs = now - 120_000)
        try {
            keys.open(env, Direction.DEVICE_TO_MAC, nowMs = now)
            fail("应当拒绝")
        } catch (e: ProtocolException) {
            assertEquals(ProtocolException.Reason.CLOCK_SKEW, e.reason)
            assertEquals(now, e.serverTime)
        }
    }

    @Test fun replayIsRejectedButForgeryDoesNotPoisonCache() {
        val keys = SessionKeys(secret)
        val guard = ReplayGuard()
        val env = keys.seal("x".toByteArray(), "d", Direction.DEVICE_TO_MAC)
        expect(ProtocolException.Reason.AUTH_FAILED) { keys.open(env.copy(dev = "evil"), Direction.DEVICE_TO_MAC, replay = guard) }
        keys.open(env, Direction.DEVICE_TO_MAC, replay = guard)
        expect(ProtocolException.Reason.REPLAY) { keys.open(env, Direction.DEVICE_TO_MAC, replay = guard) }
    }

    @Test fun malformedEnvelopes() {
        val keys = SessionKeys(secret)
        val bad = Envelope(dev = "d", ts = System.currentTimeMillis(), n = "AAAA", c = "AAAA")
        expect(ProtocolException.Reason.BAD_ENVELOPE) { keys.open(bad, Direction.DEVICE_TO_MAC) }
        expect(ProtocolException.Reason.UNSUPPORTED_VERSION) { keys.open(bad.copy(v = 2), Direction.DEVICE_TO_MAC) }
    }

    private fun expect(reason: ProtocolException.Reason, block: () -> Unit) {
        try {
            block()
            fail("应抛出 $reason")
        } catch (e: ProtocolException) {
            assertEquals(reason, e.reason)
        }
    }
}

class PairingTest {
    private val macPriv = bytes(1..32)
    private val devPriv = bytes(33..64)
    private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)

    /** 与 Swift 的 testKnownPairingVector 完全相同。 */
    @Test fun knownVectorMatchesSwiftImplementation() {
        val mac = PairingCrypto.fromPrivate(macPriv)
        val dev = PairingCrypto.fromPrivate(devPriv)
        assertEquals("B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=", b64(mac.publicKey))
        assertEquals("WGmv9FBUlzLLqu1eXfmzCm2jHLDldCutWtShp2jxpns=", b64(dev.publicKey))
        val proof = PairingCrypto.proof("482913", mac.publicKey, dev.publicKey, "dev-1")
        assertEquals("viKdrgWJoadYUo0WAIOoE+UpJtAo/72odE5bI9aW44o=", b64(proof))
        val secret = PairingCrypto.deriveSecret(dev.privateKey, mac.publicKey, "482913", "dev-1")
        assertEquals("wV0rGkZDr/txHtj1B8cBnKEMcn5jSqF9gsvwv6wV6lc=", b64(secret))
        assertEquals("Xg9tXI7kvmQFUQSyhgyWWhJ0xcIxri7mfMTBGdWOmsU=", b64(PairingCrypto.confirm(secret, mac.publicKey, dev.publicKey)))
    }

    @Test fun bothSidesDeriveTheSameSecret() {
        val mac = PairingCrypto.generateKeyPair()
        val dev = PairingCrypto.generateKeyPair()
        val a = PairingCrypto.deriveSecret(dev.privateKey, mac.publicKey, "000111", "d")
        val b = PairingCrypto.deriveSecret(mac.privateKey, dev.publicKey, "000111", "d")
        assertArrayEquals(a, b)
        assertEquals(32, a.size)
        assertTrue(PairingCrypto.verifyConfirm(b64(PairingCrypto.confirm(a, mac.publicKey, dev.publicKey)), b, mac.publicKey, dev.publicKey))
        assertFalse(PairingCrypto.verifyConfirm("AAAA", b, mac.publicKey, dev.publicKey))
    }

    @Test fun differentDevicesGetDifferentSecrets() {
        val mac = PairingCrypto.generateKeyPair()
        val dev = PairingCrypto.generateKeyPair()
        val a = PairingCrypto.deriveSecret(mac.privateKey, dev.publicKey, "1", "a")
        val b = PairingCrypto.deriveSecret(mac.privateKey, dev.publicKey, "1", "b")
        assertFalse(a.contentEquals(b))
    }

    @Test fun pairingUrlRoundTripAndRejects() {
        val url = PairingUrl("ab12cd34", "nian 的 Mac", "192.168.1.5", 8420, bytes(0..31), "004213")
        assertEquals(url, PairingUrl.parse(url.toUrlString()))
        assertNull(PairingUrl.parse("https://example.com"))
        assertNull(PairingUrl.parse("xdisplay://pair?v=2&mac=a"))
        assertNull(PairingUrl.parse(url.toUrlString().replace("code=004213", "code=12ab56")))
        assertNull(PairingUrl.parse(url.toUrlString().replace("port=8420", "port=99999")))
    }

    /** Swift 端（Mac 实际生成的格式）产出的二维码内容必须能被解析。 */
    @Test fun parsesUrlProducedByTheMacApp() {
        val text = "xdisplay://pair?v=1&mac=53f2cf28&name=Nian%E7%9A%84MacBook&host=192.168.2.172&port=8420" +
            "&pk=kR2TwG20G1U1kw3Yn84JoJKl6sGUN1rrD0MThjJ49iw&code=893717"
        val u = assertNotNull(PairingUrl.parse(text))
        assertEquals("Nian的MacBook", u.macName)
        assertEquals(32, u.publicKey.size)
        assertEquals("893717", u.code)
    }

    private fun <T> assertNotNull(v: T?): T { org.junit.Assert.assertNotNull(v); return v!! }
}

class BleFramingTest {
    @Test fun roundTripVariousSizes() {
        for (size in listOf(1, 17, 180, 181, 182, 1000, 4000)) {
            val data = ByteArray(size) { (it % 251).toByte() }
            val chunks = BleChunker.split(data, 7, 20)!!
            assertTrue(chunks.all { it.size <= 20 })
            val r = BleReassembler()
            var out: ByteArray? = null
            for (c in chunks) out = r.feed(c) ?: out
            assertArrayEquals("size $size", data, out)
        }
    }

    @Test fun typicalMtuLargeMessage() {
        val chunks = BleChunker.split(ByteArray(40_000), 1, 182)!!
        val r = BleReassembler()
        var out: ByteArray? = null
        for (c in chunks) out = r.feed(c) ?: out
        assertEquals(40_000, out?.size)
    }

    @Test fun tooManyChunksReturnsNull() {
        assertNull(BleChunker.split(ByteArray(10_000), 1, 23))
    }

    @Test fun newMessageSupersedesPartial() {
        val a = BleChunker.split(ByteArray(100) { 1 }, 5, 23)!!
        val b = BleChunker.split(ByteArray(30) { 2 }, 5, 23)!!
        val r = BleReassembler()
        r.feed(a[0])
        var out: ByteArray? = null
        for (c in b) out = r.feed(c) ?: out
        assertArrayEquals(ByteArray(30) { 2 }, out)
    }

    @Test fun interleavedMessagesWithDifferentIds() {
        val a = BleChunker.split(ByteArray(50) { 1 }, 1, 23)!!
        val b = BleChunker.split(ByteArray(50) { 2 }, 2, 23)!!
        val r = BleReassembler()
        val results = mutableListOf<ByteArray>()
        for (i in 0 until maxOf(a.size, b.size)) {
            if (i < a.size) r.feed(a[i])?.let(results::add)
            if (i < b.size) r.feed(b[i])?.let(results::add)
        }
        assertEquals(2, results.size)
    }

    @Test fun garbageIsIgnored() {
        val r = BleReassembler()
        assertNull(r.feed(ByteArray(0)))
        assertNull(r.feed(byteArrayOf(1, 2)))
        assertNull(r.feed(byteArrayOf(1, 5, 3, 9)))
        assertNull(r.feed(byteArrayOf(1, 0, 0, 9)))
    }

    @Test fun oversizedMessageDropped() {
        val r = BleReassembler(maxBytes = 50)
        var out: ByteArray? = null
        for (c in BleChunker.split(ByteArray(200), 3, 23)!!) out = r.feed(c) ?: out
        assertNull(out)
    }
}

/** 读取 Swift 生成的共享夹具，逐条解码再编码，结构必须完全一致。 */
class FixtureTest {
    private val fixtures: JsonObject = Json.parseToJsonElement(
        File("../../../docs/fixtures/wire-messages.json").readText()
    ).jsonObject

    private inline fun <reified T> roundTrip(name: String) {
        val original = fixtures.getValue(name)
        val decoded = Wire.json.decodeFromJsonElement(kotlinx.serialization.serializer<T>(), original)
        val again = Wire.json.encodeToJsonElement(kotlinx.serialization.serializer<T>(), decoded)
        assertEquals("$name 重新编码后应与 Swift 产出的 JSON 一致", original, again)
    }

    @Test fun pairingMessages() {
        roundTrip<PairChallenge>("pair.challenge")
        roundTrip<PairRequest>("pair.req")
        roundTrip<PairOK>("pair.ok")
        roundTrip<PairError>("pair.err")
    }

    @Test fun wireMessages() {
        val names = fixtures.keys.filter { it.startsWith("cmd.") || it in setOf("hello", "ping", "prox", "ack", "ack.ok", "state", "state.bare") }
        assertEquals("夹具应覆盖 12 条命令与 7 条其他报文", 19, names.size)
        for (n in names) roundTrip<WireMessage>(n)
    }

    @Test fun commandsRoundTripThroughPayload() {
        for ((name, element) in fixtures.filter { it.key.startsWith("cmd.") }) {
            val msg = Wire.json.decodeFromJsonElement(kotlinx.serialization.serializer<WireMessage>(), element)
            val cmd = Command.from(msg.a!!, msg.p)
            assertNotNull("$name 应能解析为命令", cmd)
            assertEquals(name, "cmd." + cmd!!.action.let { if (name == "cmd.virtual.add.min") "virtual.add.min" else it })
            assertEquals("$name payload", msg.p, cmd.payload)
        }
    }

    @Test fun stateSnapshotFieldsAreUnderstood() {
        val msg = Wire.json.decodeFromJsonElement(kotlinx.serialization.serializer<WireMessage>(), fixtures.getValue("state"))
        val s = msg.s!!
        assertEquals(7, s.rev)
        assertEquals(1, s.externalsOnline.coerceAtLeast(1))
        assertEquals("2h", s.awake.mode)
        assertEquals(7100, s.awake.remain)
        assertEquals("away", s.sceneRun?.id)
        assertNull(s.scenes[1].shortcut)
        assertNull(s.prox.sensors[1].rssi)
        assertEquals("leaving", s.prox.phase)
        assertTrue(s.prox.guardActive)
        assertEquals(30, s.prox.idleTimeout)
        assertEquals("scene:away", s.prox.awayAction)
        assertEquals("scene:back", s.prox.returnAction)
        assertNull(s.prox.deferReason)

        val bare = Wire.json.decodeFromJsonElement(kotlinx.serialization.serializer<WireMessage>(), fixtures.getValue("state.bare")).s!!
        assertEquals("deferred", bare.prox.phase)
        assertEquals("正在播放视频（Google Chrome）", bare.prox.deferReason)
        assertFalse(bare.prox.guardActive)
        assertEquals(60, bare.prox.idleTimeout)
        assertEquals("default", bare.prox.awayAction)
        assertEquals("none", bare.prox.returnAction)
    }

    @Test fun legacyProximitySnapshotDecodesWithGuardDefaults() {
        val legacy = """{"automation":true,"autoLock":true,"watchProximity":true,"priority":"watch","threshold":-60,"debounce":5,"phase":"near","countdown":0,"sensors":[]}"""
        val prox = Wire.decode<StateSnapshot.Proximity>(legacy.toByteArray())
        assertTrue(prox.guardActive)
        assertTrue(prox.guardInput)
        assertTrue(prox.guardVideo)
        assertEquals(30, prox.idleTimeout)
        assertEquals("default", prox.awayAction)
        assertEquals("default", prox.returnAction)
        assertNull(prox.deferReason)
    }

    @Test fun peekTypeAndClockSkew() {
        assertEquals("pair.req", Wire.peekType(Wire.encode(PairRequest(dev = DeviceInfo("d", "n", DeviceKind.PHONE, Platform.ANDROID), pk = "a", proof = "b"))))
        assertNull(Wire.peekType(Wire.encode(Envelope(dev = "d", ts = 1, n = "n", c = "c"))))
        assertNull(Wire.peekType("not json".toByteArray()))
        assertEquals(1234L, Wire.parseClockSkew("""{"t":"err","code":"clock_skew","serverTime":1234}""".toByteArray()))
        assertNull(Wire.parseClockSkew("""{"t":"err","code":"other"}""".toByteArray()))
    }

    @Test fun envelopeJsonShapeMatchesSwift() {
        val env = SessionKeys(bytes(0..31)).seal("x".toByteArray(), "dev-1", Direction.DEVICE_TO_MAC, nowMs = 1)
        val obj = Wire.json.parseToJsonElement(String(Wire.encode(env))).jsonObject
        assertEquals(setOf("v", "dev", "ts", "n", "c"), obj.keys)
    }
}
