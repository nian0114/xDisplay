package com.xdisplay.client

import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.DeviceKind
import com.xdisplay.protocol.Direction
import com.xdisplay.protocol.SessionKeys
import com.xdisplay.protocol.Wire
import com.xdisplay.protocol.WireMessage
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.async
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class PairingClientTest {
    private fun TestScope.mac() = FakeMac { BASE_TIME + currentTime }

    @Test fun successfulPairingDerivesSameSecretAsMac() = runTest {
        val mac = mac().apply { code = "482913" }
        val outcome = PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "482913", deviceInfo(), mac.publicKey)
        outcome as PairOutcome.Success
        assertEquals("测试 Mac", outcome.mac.name)
        assertArrayEquals(mac.secretFor("dev-1"), outcome.secret)
    }

    @Test fun manualPairingWithoutQrKeyAlsoWorks() = runTest {
        val mac = mac().apply { code = "111222" }
        assertTrue(PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "111222", deviceInfo(), null) is PairOutcome.Success)
    }

    @Test fun wrongCodeIsRejected() = runTest {
        val mac = mac().apply { code = "482913" }
        val o = PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "000000", deviceInfo(), mac.publicKey)
        assertEquals("bad_proof", (o as PairOutcome.Rejected).code)
        assertTrue(mac.pairedDeviceIds.isEmpty())
    }

    @Test fun macNotInPairingModeTimesOut() = runTest {
        val mac = mac()   // code == null：不发送 challenge
        val o = PairingClient(timeoutMs = 2_000).pair(FakeTransport(ChannelKind.LAN, mac), "482913", deviceInfo(), null)
        assertTrue((o as PairOutcome.Failed).message.contains("开始配对"))
    }

    @Test fun publicKeyMismatchWithQrAborts() = runTest {
        val mac = mac().apply { code = "482913" }
        val o = PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "482913", deviceInfo(), ByteArray(32) { 7 })
        o as PairOutcome.Failed
        assertTrue("应标记为安全问题", o.securityIssue)
        assertTrue("不能向公钥不符的对端泄露任何配对信息", mac.pairedDeviceIds.isEmpty())
    }

    @Test fun badConfirmFromMacAborts() = runTest {
        val mac = mac().apply { code = "482913"; corruptConfirm = true }
        val o = PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "482913", deviceInfo(), mac.publicKey)
        assertTrue((o as PairOutcome.Failed).securityIssue)
    }

    @Test fun connectionFailureIsReported() = runTest {
        val mac = mac().apply { refuseConnections = true }
        val o = PairingClient().pair(FakeTransport(ChannelKind.LAN, mac), "482913", deviceInfo(), null)
        assertTrue(o is PairOutcome.Failed)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class MacLinkTest {
    private class Rig(val scope: TestScope, bleEnabled: Boolean = true) {
        val clockSkew = 0L
        val mac = FakeMac { BASE_TIME + scope.currentTime }
        val lan = mutableListOf<FakeTransport>()
        val ble = mutableListOf<FakeTransport>()
        val secret = ByteArray(32) { (it * 3).toByte() }
        val device = deviceInfo()
        var deviceClockOffset = 0L
        val link: MacLink

        init {
            mac.register(device, secret)
            link = MacLink(
                scope = scope.backgroundScope,
                mac = pairedMac(secret),
                kind = DeviceKind.PHONE,
                lanFactory = { FakeTransport(ChannelKind.LAN, mac).also { lan += it } },
                bleFactory = if (bleEnabled) ({ FakeTransport(ChannelKind.BLE, mac).also { ble += it } }) else null,
                clock = object : Clock { override fun nowMs() = BASE_TIME + scope.currentTime + deviceClockOffset },
            )
        }
    }

    private fun TestScope.rig(ble: Boolean = true) = Rig(this, ble)

    @Test fun connectsBothChannelsAndReceivesSnapshot() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        val s = r.link.state.value
        assertTrue(s.lan.isConnected && s.ble.isConnected)
        assertEquals("DELL U2518D", s.snapshot?.displays?.first()?.name)
        assertEquals("两条通道各发一次 hello", 2, r.mac.received.count { it.second.t == "hello" })
    }

    @Test fun commandReturnsAck() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        val d = async { r.link.send(Command.DisplaySet("uuid-1", false)) }
        runCurrent()
        assertTrue(d.await().ok)
        assertEquals(listOf<Command>(Command.DisplaySet("uuid-1", false)), r.mac.commands)
    }

    @Test fun failureAckIsPassedThrough() = runTest {
        val r = rig()
        r.mac.commandResult = { CommandResult.failure("blocked", "不能断开最后一块屏") }
        r.link.start(); runCurrent()
        val d = async { r.link.send(Command.DisplayAll(false)) }
        runCurrent()
        val res = d.await()
        assertFalse(res.ok)
        assertEquals("blocked", res.code)
        assertEquals("不能断开最后一块屏", res.message)
    }

    @Test fun commandTimesOutWhenMacIsSilent() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.mac.respond = false
        val d = async { r.link.send(Command.Unlock, timeoutMs = 3_000) }
        advanceTimeBy(3_100)
        assertEquals("timeout", d.await().code)
    }

    @Test fun notConnectedFailsFast() = runTest {
        val r = rig()
        assertEquals("not_connected", r.link.send(Command.Unlock).code)
    }

    @Test fun autoPolicyPrefersLanAndFallsBackToBle() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        async { r.link.send(Command.AwakeSet(true, "forever")) }; runCurrent()
        assertEquals(ChannelKind.LAN, r.mac.received.last { it.second.t == "cmd" }.first)

        r.lan.first().drop(); runCurrent()
        async { r.link.send(Command.AwakeSet(false)) }; runCurrent()
        assertEquals("局域网断开后应改走蓝牙", ChannelKind.BLE, r.mac.received.last { it.second.t == "cmd" }.first)
    }

    @Test fun bleOnlyPolicyNeverUsesLan() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.link.setPolicy(ChannelPolicy.BLE_ONLY); runCurrent()
        assertEquals(ChannelState.Off, r.link.state.value.lan)
        async { r.link.send(Command.Lock("app")) }; runCurrent()
        assertEquals(ChannelKind.BLE, r.mac.received.last { it.second.t == "cmd" }.first)
        val lanCount = r.lan.size
        advanceTimeBy(60_000)
        assertEquals("仅 BLE 模式下不应再尝试局域网连接", lanCount, r.lan.size)

        r.link.setPolicy(ChannelPolicy.AUTO); advanceTimeBy(2_000)
        assertTrue(r.link.state.value.lan.isConnected)
    }

    @Test fun reconnectsWithExponentialBackoff() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        assertEquals(1, r.lan.size)

        r.mac.refuseConnections = true
        r.lan.last().drop(); runCurrent()
        assertTrue(r.link.state.value.lan is ChannelState.Failed)
        advanceTimeBy(1_000); runCurrent()          // 第 1 次重试（退避 1s）→ 被拒绝
        assertEquals(2, r.lan.size)
        advanceTimeBy(1_900); runCurrent()
        assertEquals("第二次退避应为 2s，尚未到时间", 2, r.lan.size)
        advanceTimeBy(200); runCurrent()
        assertEquals(3, r.lan.size)

        r.mac.refuseConnections = false
        advanceTimeBy(4_100); runCurrent()
        assertTrue(r.link.state.value.lan.isConnected)
        // 成功后退避归零
        r.lan.last().drop(); runCurrent()
        val before = r.lan.size
        advanceTimeBy(1_100); runCurrent()
        assertEquals(before + 1, r.lan.size)
    }

    @Test fun backoffIsCapped() = runTest {
        val r = rig(ble = false)
        r.mac.refuseConnections = true
        r.link.start()
        advanceTimeBy(120_000)
        // 1+2+4+8+15+15+15+15+15+15… ≈ 120s 内约 10 次，而不是每秒一次
        assertTrue("实际 ${r.lan.size} 次", r.lan.size in 8..12)
    }

    @Test fun clockSkewIsCorrectedAutomatically() = runTest {
        val r = rig(ble = false)
        r.deviceClockOffset = 3_600_000          // 手机时间快了一小时
        r.link.start(); runCurrent()
        // 第一条 hello 因时间戳被拒，Mac 回明文提示；链路据此校正后重发 hello 并拿到快照
        assertNotNull(r.link.state.value.snapshot)
        val d = async { r.link.send(Command.StateGet) }; runCurrent()
        assertTrue(d.await().ok)
    }

    @Test fun reportsRssiOverBleEverySecond() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.ble.first().rssi.value = -52
        advanceTimeBy(5_100); runCurrent()
        val reports = r.mac.proxReports
        assertTrue("实际 ${reports.size} 条", reports.size in 4..6)
        assertTrue(reports.all { it.first == ChannelKind.BLE && it.second.rssi == -52 && it.second.sensor == DeviceKind.PHONE })
        assertEquals(-52, r.link.state.value.bleRssi)
    }

    @Test fun doesNotReportWhenDisabledOrBleDown() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.ble.first().rssi.value = -50
        r.link.setProximityReporting(false)
        advanceTimeBy(3_000); runCurrent()
        assertTrue(r.mac.proxReports.isEmpty())

        r.link.setProximityReporting(true)
        r.mac.respond = true
        r.mac.connections.filter { it.channel == ChannelKind.BLE }.forEach { it.drop() }
        r.mac.refuseConnections = true
        advanceTimeBy(500); runCurrent()
        val before = r.mac.proxReports.size
        advanceTimeBy(3_000); runCurrent()
        assertEquals("BLE 断开后不应继续上报（Mac 会据此判定离座）", before, r.mac.proxReports.size)
    }

    @Test fun invalidRssiIsNeverSent() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.ble.first().rssi.value = 5
        advanceTimeBy(3_000); runCurrent()
        assertTrue(r.mac.proxReports.isEmpty())
    }

    @Test fun pushedStateUpdatesAndOlderRevIsIgnored() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        r.mac.push(r.mac.snapshot.copy(lock = "app"), newRev = 10); runCurrent()
        assertEquals("app", r.link.state.value.snapshot?.lock)
        // 乱序到达的旧快照不能覆盖新状态
        r.mac.push(r.mac.snapshot.copy(lock = "none"), newRev = 5); runCurrent()
        assertEquals("app", r.link.state.value.snapshot?.lock)
    }

    @Test fun afterReconnectLowerRevFromRestartedMacIsAccepted() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        r.mac.push(r.mac.snapshot.copy(lock = "app"), newRev = 500); runCurrent()
        r.mac.rev = 1                                  // Mac 重启，rev 重新计数
        r.mac.snapshot = r.mac.snapshot.copy(lock = "none")
        r.lan.last().drop(); advanceTimeBy(1_100); runCurrent()
        assertEquals("none", r.link.state.value.snapshot?.lock)
    }

    @Test fun forgedAndReplayedMessagesAreIgnored() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        val lan = r.lan.last()
        val before = r.link.state.value.snapshot

        // 1. 不知道密钥的人伪造的状态
        val forged = SessionKeys(ByteArray(32) { 9 }).seal(
            Wire.encode(WireMessage(t = "state", s = before!!.copy(rev = 99, lock = "system"))),
            "dev-1", Direction.MAC_TO_DEVICE, nowMs = BASE_TIME + currentTime,
        )
        lan.deliver(Wire.encode(forged)); runCurrent()
        assertEquals("none", r.link.state.value.snapshot?.lock)

        // 2. 方向反射：设备自己发出的消息被送回来
        val reflected = SessionKeys(r.secret).seal(
            Wire.encode(WireMessage(t = "state", s = before.copy(rev = 100, lock = "system"))),
            "dev-1", Direction.DEVICE_TO_MAC, nowMs = BASE_TIME + currentTime,
        )
        lan.deliver(Wire.encode(reflected)); runCurrent()
        assertEquals("none", r.link.state.value.snapshot?.lock)

    }

    /**
     * Mac 重启后 rev 从头计数，而重连后的第一条状态会被无条件接受；
     * 此时若重放一条旧的高 rev 快照，只有重放保护能挡住它。
     */
    @Test fun replayedOldStateAfterMacRestartIsRejected() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        val before = r.link.state.value.snapshot!!
        val captured = SessionKeys(r.secret).seal(
            Wire.encode(WireMessage(t = "state", s = before.copy(rev = 200, lock = "app"))),
            "dev-1", Direction.MAC_TO_DEVICE, nowMs = BASE_TIME + currentTime,
        )
        r.lan.last().deliver(Wire.encode(captured)); runCurrent()
        assertEquals("app", r.link.state.value.snapshot?.lock)       // 合法的第一次

        r.mac.rev = 1                                                  // Mac 重启
        r.mac.snapshot = before.copy(lock = "none")
        r.lan.last().drop(); advanceTimeBy(1_100); runCurrent()
        assertEquals("none", r.link.state.value.snapshot?.lock)

        r.lan.last().deliver(Wire.encode(captured)); runCurrent()      // 攻击者重放
        assertEquals("重放的旧快照不得回滚状态", "none", r.link.state.value.snapshot?.lock)
    }

    @Test fun garbageFromTheNetworkIsHarmless() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        val lan = r.lan.last()
        lan.deliver("not json".toByteArray())
        lan.deliver("{}".toByteArray())
        lan.deliver("""{"v":1,"dev":"dev-1","ts":1,"n":"x","c":"y"}""".toByteArray())
        runCurrent()
        assertTrue(r.link.state.value.lan.isConnected)
        assertNotNull(r.link.state.value.snapshot)
    }

    @Test fun unpairSelfAckIsDelivered() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        val d = async { r.link.send(Command.UnpairSelf) }; runCurrent()
        assertTrue(d.await().ok)
        assertTrue(r.mac.pairedDeviceIds.isEmpty())
    }

    @Test fun stopClosesTransportsAndClearsState() = runTest {
        val r = rig()
        r.link.start(); runCurrent()
        r.link.stop(); runCurrent()
        assertTrue(r.lan.all { it.closed } && r.ble.all { it.closed })
        assertEquals(LinkState(), r.link.state.value)
        val count = r.lan.size
        advanceTimeBy(30_000)
        assertEquals("stop 之后不应再重连", count, r.lan.size)
    }

    @Test fun refreshPullsFullSnapshot() = runTest {
        val r = rig(ble = false)
        r.link.start(); runCurrent()
        r.mac.snapshot = r.mac.snapshot.copy(lock = "system"); r.mac.rev = 1
        val d = async { r.link.refresh() }; runCurrent()
        assertTrue(d.await().ok)
        assertEquals("system", r.link.state.value.snapshot?.lock)
    }
}
