package com.xdisplay.android.ui

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AddCircleOutline
import androidx.compose.material.icons.outlined.Bluetooth
import androidx.compose.material.icons.outlined.BluetoothDisabled
import androidx.compose.material.icons.outlined.Bolt
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.DesktopAccessDisabled
import androidx.compose.material.icons.outlined.DesktopWindows
import androidx.compose.material.icons.outlined.Laptop
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material.icons.outlined.LocalCafe
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.LockOpen
import androidx.compose.material.icons.outlined.Schedule
import androidx.compose.material.icons.outlined.Security
import androidx.compose.material.icons.outlined.Sensors
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.outlined.Wifi
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.xdisplay.android.MainViewModel
import com.xdisplay.android.ble.BlePermissions
import com.xdisplay.client.ChannelPolicy
import com.xdisplay.client.ChannelState
import com.xdisplay.client.LinkState
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.ProximityPatch
import com.xdisplay.protocol.StateSnapshot
import kotlinx.coroutines.delay

private enum class Tab(val title: String, val icon: ImageVector) {
    Status("状态遥控", Icons.Outlined.Tune),
    Auto("近场自动化", Icons.Outlined.Sensors),
    Devices("设备与通道", Icons.Outlined.Link),
}

@Composable
fun HomeScreen(vm: MainViewModel, snackbar: SnackbarHostState) {
    var tab by remember { mutableStateOf(Tab.Status) }
    val link by vm.state.collectAsStateWithLifecycle()
    val mac by vm.paired.collectAsStateWithLifecycle()

    Scaffold(
        containerColor = XColors.Bg,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            NavigationBar(containerColor = Color(0xF2F9F9FB)) {
                Tab.entries.forEach { t ->
                    NavigationBarItem(
                        selected = tab == t, onClick = { tab = t },
                        icon = { Icon(t.icon, null) },
                        label = { Text(t.title, fontSize = 10.5.sp) },
                        colors = NavigationBarItemDefaults.colors(
                            selectedIconColor = XColors.Accent, selectedTextColor = XColors.Accent,
                            indicatorColor = Color.Transparent,
                            unselectedIconColor = XColors.Txt3, unselectedTextColor = XColors.Txt3,
                        ),
                    )
                }
            }
        },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            Header(mac?.macName ?: "我的 Mac", link)
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 14.dp).padding(bottom = 20.dp)) {
                when (tab) {
                    Tab.Status -> StatusTab(vm, link)
                    Tab.Auto -> AutoTab(vm, link)
                    Tab.Devices -> DevicesTab(vm, link)
                }
            }
        }
    }
}

// MARK: - 头部

@Composable
private fun Header(title: String, link: LinkState) {
    Column(Modifier.padding(horizontal = 18.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold, color = XColors.Txt, modifier = Modifier.weight(1f), maxLines = 1)
            ChannelPill(link)
        }
        Spacer(Modifier.height(3.dp))
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val (dot, text) = connectionLine(link)
            Dot(dot)
            Text(text, fontSize = 11.5.sp, color = XColors.Txt2, maxLines = 2)
        }
    }
}

private fun connectionLine(l: LinkState): Pair<Color, String> = when {
    l.lan.isConnected && l.ble.isConnected -> XColors.Green to "在线 · 局域网直连 · 蓝牙近场已连接"
    l.lan.isConnected -> XColors.Green to "在线 · 局域网直连（弱网自动切 BLE）"
    l.ble.isConnected -> XColors.Accent to "在线 · BLE GATT 蓝牙直连"
    else -> {
        val why = (l.lan as? ChannelState.Failed)?.reason ?: (l.ble as? ChannelState.Failed)?.reason
        XColors.Orange to ("未连接 · 正在重试" + (why?.let { "（$it）" } ?: ""))
    }
}

@Composable
private fun ChannelPill(l: LinkState) {
    val (icon, text, tone) = when {
        l.lan.isConnected -> Triple(Icons.Outlined.Wifi, "局域网", XColors.Accent)
        l.ble.isConnected -> Triple(Icons.Outlined.Bluetooth, "BLE 直连", XColors.Accent)
        else -> Triple(Icons.Outlined.BluetoothDisabled, "未连接", XColors.Txt3)
    }
    Row(
        Modifier.clip(RoundedCornerShape(99.dp)).background(Color.White).padding(horizontal = 9.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Icon(icon, null, Modifier.size(12.dp), tint = tone)
        Text(text, fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = tone)
    }
}

// MARK: - 状态遥控

@Composable
private fun StatusTab(vm: MainViewModel, link: LinkState) {
    val snap = link.snapshot
    if (snap == null) {
        XCard { Text(if (link.connected) "正在获取 Mac 的状态…" else "尚未连接到 Mac。连接恢复后这里会显示显示器与锁屏状态。",
            fontSize = 12.sp, color = XColors.Txt2, modifier = Modifier.padding(vertical = 8.dp)) }
        return
    }
    val on = link.connected
    val remain = awakeRemain(snap)

    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        StatTile("防休眠", if (snap.awake.on) (remain?.let { "剩余 ${formatRemain(it)}" } ?: "持续保持") else "未激活", Modifier.weight(1f),
            valueColor = if (snap.awake.on) XColors.Green else XColors.Txt)
        StatTile("锁屏状态", when (snap.lock) { "app" -> "应用锁"; "system" -> "系统锁"; else -> "已解锁" }, Modifier.weight(1f),
            valueColor = when (snap.lock) { "app" -> Color(0xFF0066CC); "system" -> Color(0xFFC92A22); else -> Color(0xFF1E8E3E) })
    }
    Spacer(Modifier.height(8.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        StatTile("外接物理屏", "${snap.externalsOnline} / ${snap.externals.size} 在线", Modifier.weight(1f))
        StatTile("虚拟屏", "${snap.virtuals.count { it.enabled }} 启用", Modifier.weight(1f))
    }

    SectionLabel("物理屏信号")
    XCard(padded = false) {
        if (snap.externals.isEmpty()) Text("未检测到外接显示器", fontSize = 12.sp, color = XColors.Txt2, modifier = Modifier.padding(vertical = 12.dp))
        snap.externals.forEachIndexed { i, d ->
            SwitchRow(d.name, "${d.conn} · ${d.res}", d.online, enabled = on, divider = i < snap.externals.lastIndex) {
                vm.run(Command.DisplaySet(d.id, it))
            }
        }
    }

    SectionLabel("快捷操作")
    ActionGrid {
        ActionTile(Icons.Outlined.DesktopAccessDisabled, "一键断开物理屏", Modifier.weight(1f), dark = true, enabled = on && snap.externalsOnline > 0) { vm.run(Command.DisplayAll(false)) }
        ActionTile(Icons.Outlined.DesktopWindows, "一键恢复物理屏", Modifier.weight(1f), enabled = on && snap.externalsOnline < snap.externals.size) { vm.run(Command.DisplayAll(true)) }
    }
    Spacer(Modifier.height(8.dp))
    ActionGrid {
        ActionTile(Icons.Outlined.LocalCafe, if (snap.awake.on) "关闭防休眠" else "开启防休眠", Modifier.weight(1f), color = Color(0xFFC26D00), enabled = on) {
            vm.run(Command.AwakeSet(!snap.awake.on))
        }
        when (snap.lock) {
            "app" -> ActionTile(Icons.Outlined.LockOpen, "解除应用锁", Modifier.weight(1f), enabled = on) { vm.run(Command.Unlock) }
            "system" -> ActionTile(Icons.Outlined.Lock, "系统已锁定", Modifier.weight(1f), color = XColors.Red, enabled = false) {}
            else -> ActionTile(Icons.Outlined.Lock, if (snap.lockMode == "app") "启用应用锁" else "立即系统锁屏", Modifier.weight(1f), color = XColors.Red, enabled = on) {
                vm.run(Command.Lock())
            }
        }
    }

    SectionLabel("虚拟屏")
    XCard(padded = false) {
        if (snap.virtuals.isEmpty()) Text("暂无虚拟屏", fontSize = 12.sp, color = XColors.Txt2, modifier = Modifier.padding(vertical = 12.dp).align(Alignment.CenterHorizontally))
        snap.virtuals.forEach { v ->
            SwitchRow(v.name, v.res + if (v.hidpi) " · HiDPI" else "", v.enabled, enabled = on, tint = XColors.Accent) { vm.run(Command.VirtualToggle(v.id)) }
        }
        Row2("基于预设快速新建", divider = false) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                SmallButton("1080p", enabled = on) { vm.run(Command.VirtualAdd(null, 1920, 1080)) }
                SmallButton("4K", enabled = on) { vm.run(Command.VirtualAdd(null, 3840, 2160)) }
            }
        }
    }

    SectionLabel("执行 Mac 端场景")
    val busy = snap.sceneRun != null
    snap.scenes.chunked(2).forEach { row ->
        ActionGrid {
            row.forEach { sc ->
                ActionTile(sceneIcon(sc.icon), sc.name, Modifier.weight(1f), enabled = on && !busy) { vm.run(Command.SceneRun(sc.id)) }
            }
            if (row.size == 1) Spacer(Modifier.weight(1f))
        }
        Spacer(Modifier.height(8.dp))
    }
}

private fun sceneIcon(key: String) = when (key) {
    "moon" -> Icons.Outlined.DarkMode
    "sun" -> Icons.Outlined.LightMode
    "shield" -> Icons.Outlined.Security
    "cup" -> Icons.Outlined.LocalCafe
    "bolt" -> Icons.Outlined.Bolt
    else -> Icons.Outlined.Tune
}

@Composable
private fun ActionGrid(content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), content = content)
}

@Composable
private fun StatTile(label: String, value: String, modifier: Modifier = Modifier, valueColor: Color = XColors.Txt) {
    Column(modifier.clip(RoundedCornerShape(12.dp)).background(Color.White).padding(horizontal = 12.dp, vertical = 10.dp)) {
        Text(label, fontSize = 11.sp, color = XColors.Txt2)
        Spacer(Modifier.height(4.dp))
        Text(value, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = valueColor, maxLines = 1)
    }
}

/** 防休眠剩余秒数：Mac 只在离散变化时推送，倒计时由本机每秒自行递减。 */
@Composable
private fun awakeRemain(snap: StateSnapshot): Int? {
    val state = produceState(snap.awake.remain, snap.rev, snap.awake.on, snap.awake.remain) {
        value = snap.awake.remain
        while (value != null && snap.awake.on) {
            delay(1_000)
            value = value?.minus(1)?.coerceAtLeast(0)
        }
    }
    return state.value
}

private fun formatRemain(s: Int) = "%d:%02d:%02d".format(s / 3600, (s % 3600) / 60, s % 60)

// MARK: - 近场自动化

@Composable
private fun AutoTab(vm: MainViewModel, link: LinkState) {
    val ctx = LocalContext.current
    val snap = link.snapshot
    val prox = snap?.prox
    val on = link.connected && prox != null
    val reporting by vm.reporting.collectAsStateWithLifecycle()
    val background by vm.background.collectAsStateWithLifecycle()
    var hasBle by remember { mutableStateOf(BlePermissions.granted(ctx)) }
    var hasNotif by remember { mutableStateOf(notificationsGranted(ctx)) }

    val bleLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        hasBle = BlePermissions.granted(ctx)
        if (hasBle) vm.onBluetoothPermissionChanged()
    }
    val notifLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        hasNotif = granted
        vm.setBackground(true)
    }

    if (prox != null) PhaseBanner(prox, link)

    // 本机作为传感器
    SectionLabel("本机作为近场传感器")
    XCard(padded = false) {
        Row2("蓝牙信号", if (link.ble.isConnected) "RSSI ${link.bleRssi?.let { "$it dBm" } ?: "读取中"}（阈值 ${prox?.threshold ?: -60} dBm）"
        else (link.ble as? ChannelState.Failed)?.reason ?: "未连接", divider = true) {
            Tag(if (link.ble.isConnected) "在线" else "离线", if (link.ble.isConnected) Tone.On else Tone.Off)
        }
        if (link.ble.isConnected) {
            val pct = ((((link.bleRssi ?: -100) + 100) * 1.6f).coerceIn(4f, 100f)) / 100f
            LinearProgressIndicator(
                progress = { pct }, modifier = Modifier.fillMaxWidth().height(5.dp).clip(RoundedCornerShape(99.dp)),
                color = if ((link.bleRssi ?: -100) > (prox?.threshold ?: -60)) XColors.Green else XColors.Orange, trackColor = Color(0xFFE5E5EA),
            )
            Spacer(Modifier.height(10.dp))
        }
        if (!hasBle) {
            Row2("需要蓝牙权限", "授权后才能扫描并连接 Mac 的蓝牙，实现近场联动") {
                SmallButton("授权", primary = true) { bleLauncher.launch(BlePermissions.required()) }
            }
        }
        SwitchRow("上报近场信号", "通过蓝牙每秒向 Mac 报告信号强度；关闭后这台手机不参与离座判定", reporting, enabled = hasBle) { vm.setReporting(it) }
        SwitchRow("后台保持连接", "用前台通知常驻，应用退到后台也继续上报，避免被系统回收后误判为离座", background, enabled = hasBle, divider = false) { want ->
            if (want && !hasNotif && Build.VERSION.SDK_INT >= 33) notifLauncher.launch(Manifest.permission.POST_NOTIFICATIONS) else vm.setBackground(want)
        }
    }

    if (prox == null) {
        SectionLabel("Mac 端规则")
        XCard { Text("连接到 Mac 后可以在这里调整离座判定规则。", fontSize = 12.sp, color = XColors.Txt2, modifier = Modifier.padding(vertical = 8.dp)) }
        return
    }

    SectionLabel("Mac 看到的传感器")
    XCard(padded = false) {
        prox.sensors.forEachIndexed { i, s ->
            Row2(if (s.kind == "watch") "Apple Watch" else "手机", if (s.connected) "RSSI ${s.rssi?.let { "$it dBm" } ?: "—"}" else "未连接", divider = i < prox.sensors.lastIndex) {
                Tag(if (s.connected) "在线" else "离线", if (s.connected) Tone.On else Tone.Off)
            }
        }
    }

    SectionLabel("联动规则")
    XCard(padded = false) {
        SwitchRow("近场自动化总开关", "离开断屏 · 靠近亮屏 / 免密解应用锁", prox.automation, enabled = on) { vm.run(Command.Proximity(ProximityPatch(automation = it))) }
        Row2("触发设备优先级", "手机放桌上、戴表离开时以手表为准") {
            Picker(
                listOf("watch" to "手表优先", "phone" to "手机优先", "any" to "任意设备"), prox.priority, enabled = on,
            ) { vm.run(Command.Proximity(ProximityPatch(priority = it))) }
        }
        val awayOptions = buildList {
            add("default" to "默认（断屏+锁屏）")
            snap.scenes.forEach { add("scene:${it.id}" to "场景：${it.name}") }
        }
        val awaySub = if (prox.awayAction.startsWith("scene:")) {
            val scName = snap.scenes.firstOrNull { "scene:${it.id}" == prox.awayAction }?.name
            if (scName != null) "已绑定场景「$scName」，由场景步骤决定锁屏" else "执行所选离座场景"
        } else {
            "默认断开外接屏并按下方开关决定是否锁屏"
        }
        Row2("离开时执行", awaySub) {
            Picker(awayOptions, prox.awayAction, enabled = on) {
                vm.run(Command.Proximity(ProximityPatch(awayAction = it)))
            }
        }
        if (prox.awayAction == "default") {
            SwitchRow("离开时自动锁屏", "策略：" + if (snap.lockMode == "app") "xDisplay 应用锁（回座免密）" else "macOS 系统锁", prox.autoLock, enabled = on) {
                vm.run(Command.Proximity(ProximityPatch(autoLock = it)))
            }
        }
        val returnOptions = buildList {
            add("default" to "默认（亮屏+解应用锁）")
            snap.scenes.forEach { add("scene:${it.id}" to "场景：${it.name}") }
            add("none" to "不执行动作")
        }
        val returnSub = when {
            prox.returnAction == "none" -> "仅更新在座状态，不自动亮屏或解锁"
            prox.returnAction.startsWith("scene:") -> {
                val scName = snap.scenes.firstOrNull { "scene:${it.id}" == prox.returnAction }?.name
                if (scName != null) "回座确认后自动执行场景「$scName」" else "执行所选回座场景"
            }
            else -> "默认恢复外接屏并免密解除应用锁"
        }
        Row2("回座时执行", returnSub) {
            Picker(returnOptions, prox.returnAction, enabled = on) {
                vm.run(Command.Proximity(ProximityPatch(returnAction = it)))
            }
        }
        SwitchRow("Apple Watch 独立贴身近场", "不依赖手机，手表自己感知离开与靠近", prox.watchProximity, enabled = on, divider = false) {
            vm.run(Command.Proximity(ProximityPatch(watchProximity = it)))
        }
    }

    SectionLabel("触发规则")
    XCard {
        var threshold by remember(prox.threshold) { mutableIntStateOf(prox.threshold) }
        Text("靠近阈值：$threshold dBm（${if (threshold >= -55) "近" else if (threshold >= -70) "中" else "远"} · 低于 ${threshold - 10} dBm 判定离开）",
            fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Slider(
            value = threshold.toFloat(), onValueChange = { threshold = it.toInt() }, enabled = on,
            onValueChangeFinished = { vm.run(Command.Proximity(ProximityPatch(threshold = threshold))) },
            valueRange = -85f..-40f, steps = 8,
            colors = SliderDefaults.colors(
                thumbColor = XColors.Accent, activeTrackColor = XColors.Accent, inactiveTrackColor = Color(0xFFE5E5EA),
                activeTickColor = Color.White.copy(alpha = 0.7f), inactiveTickColor = Color(0xFFAEAEB2),
            ),
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("远 -85", fontSize = 10.sp, color = XColors.Txt2); Text("中 -60", fontSize = 10.sp, color = XColors.Txt2); Text("近 -40", fontSize = 10.sp, color = XColors.Txt2)
        }
        Row2("离开防抖延迟", "断连持续超过该时长才触发熄屏") {
            Picker(listOf(5, 15, 30, 60).map { it to "$it 秒" }, prox.debounce, enabled = on) { vm.run(Command.Proximity(ProximityPatch(debounce = it))) }
        }
        Row2("靠近确认窗口", "RSSI 连续 3 次高于阈值才亮屏", divider = false) { Tag("3 秒", Tone.Blue) }
    }

    SectionLabel("电脑活跃防误锁（Mac 端同步）")
    XCard(padded = false) {
        SwitchRow(
            "电脑活跃防误锁",
            "手机没电或蓝牙误断时，活跃则暂缓断屏锁屏",
            prox.guardActive,
            enabled = on,
            divider = prox.guardActive,
        ) { vm.run(Command.Proximity(ProximityPatch(guardActive = it))) }
        if (prox.guardActive) {
            SwitchRow(
                "键鼠操作检测",
                "检测到鼠标或键盘操作时暂缓",
                prox.guardInput,
                enabled = on,
            ) { vm.run(Command.Proximity(ProximityPatch(guardInput = it))) }
            if (prox.guardInput) {
                Row2("无操作判定时长", "超时空闲后补发离座锁屏") {
                    Picker(
                        listOf(5 to "5 秒", 10 to "10 秒", 15 to "15 秒", 30 to "30 秒", 60 to "60 秒", 120 to "2 分钟"),
                        prox.idleTimeout,
                        enabled = on,
                    ) { vm.run(Command.Proximity(ProximityPatch(idleTimeout = it))) }
                }
            }
            SwitchRow(
                "视频播放检测",
                "看网页或本地视频时暂缓断屏锁屏",
                prox.guardVideo,
                enabled = on,
                divider = false,
            ) { vm.run(Command.Proximity(ProximityPatch(guardVideo = it))) }
        }
    }
}

@Composable
private fun PhaseBanner(p: StateSnapshot.Proximity, link: LinkState) {
    val anySensor = p.sensors.any { it.connected }
    val (bg, fg, icon, text) = when (p.phase) {
        "leaving" -> Quad(Color(0x24FF9500), Color(0xFFB26200), Icons.Outlined.Schedule, "设备离开范围 · 防抖 ${p.countdown}s 后熄屏")
        "deferred" -> Quad(Color(0x1F007AFF), Color(0xFF0066CC), Icons.Outlined.Security, "设备离座 · ${p.deferReason ?: "检测到 Mac 活跃"}，已暂缓锁屏")
        "away" -> Quad(Color(0x1FFF3B30), Color(0xFFC92A22), Icons.Outlined.BluetoothDisabled, "已离座 · 物理屏已断开")
        "returning" -> Quad(Color(0x24FF9500), Color(0xFFB26200), Icons.Outlined.Sensors, "设备回到范围 · RSSI 采样确认靠近中…")
        else -> if (!anySensor) {
            Quad(Color(0xFFF2F2F7), XColors.Txt2, Icons.Outlined.Bluetooth, "等待蓝牙近场连接 · 暂无传感器在线")
        } else {
            Quad(Color(0x2434C759), Color(0xFF1E8E3E), Icons.Outlined.Bluetooth, "在座 · " + p.sensors.joinToString(" · ") {
                (if (it.kind == "watch") "Watch " else "Phone ") + if (it.connected) "${it.rssi ?: "—"}dBm" else "断开"
            })
        }
    }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(11.dp)).background(bg).padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(icon, null, Modifier.size(15.dp), tint = fg)
        Text(text, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = fg)
    }
}

private data class Quad<A, B, C, D>(val a: A, val b: B, val c: C, val d: D)

// MARK: - 设备与通道

@Composable
private fun DevicesTab(vm: MainViewModel, link: LinkState) {
    val mac by vm.paired.collectAsStateWithLifecycle()
    val policy by vm.policy.collectAsStateWithLifecycle()
    var confirm by remember { mutableStateOf(false) }

    SectionLabel("已绑定的 Mac（1）")
    XCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(32.dp).clip(RoundedCornerShape(8.dp)).background(XColors.Accent.copy(alpha = 0.12f)), contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Laptop, null, Modifier.size(18.dp), tint = XColors.Accent)
            }
            Spacer(Modifier.size(10.dp))
            Column(Modifier.weight(1f)) {
                Text(mac?.macName ?: "—", fontSize = 13.sp, fontWeight = FontWeight.Medium)
                Text("${mac?.host}:${mac?.port} · 蓝牙 ${if (link.ble.isConnected) "已连接" else "未连接"}", fontSize = 11.sp, color = XColors.Txt2)
            }
            Tag(if (link.connected) "当前" else "离线", if (link.connected) Tone.On else Tone.Off)
        }
    }

    SectionLabel("控制通道策略")
    XCard(padded = false) {
        SwitchRow("局域网优先（自动容灾）", "同局域网走 WebSocket，弱网 / 无网自动切 BLE GATT", policy == ChannelPolicy.AUTO) {
            if (it) vm.setPolicy(ChannelPolicy.AUTO) else vm.setPolicy(ChannelPolicy.BLE_ONLY)
        }
        SwitchRow("强制 BLE 蓝牙直连", "仅通过低功耗蓝牙传输控屏指令，不依赖 Wi-Fi", policy == ChannelPolicy.BLE_ONLY, tint = XColors.Accent, divider = false) {
            vm.setPolicy(if (it) ChannelPolicy.BLE_ONLY else ChannelPolicy.AUTO)
        }
    }

    SectionLabel("添加与同步")
    XCard(padded = false) {
        Row2("扫码 / 输入配对码", "重新配对会替换当前绑定的 Mac") { SmallButton("配对") { vm.startRepair() } }
        Row2("拉取全量状态快照", "通道切换或蓝牙重连后会自动执行") { SmallButton("同步", enabled = link.connected) { vm.refresh() } }
        Row2("忘记这台 Mac", "删除本机保存的配对凭证，并通知 Mac 移除本设备", divider = false) { SmallButton("忘记", danger = true) { confirm = true } }
    }

    SectionLabel("Server 远程模式") { Tag("预留", Tone.Orange) }
    XCard(padded = false) {
        Row2("服务器地址", "跨网段远程控制通道，后续阶段提供", divider = false) { Text("relay.example.com", fontSize = 12.sp, color = XColors.Txt3) }
    }

    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text("忘记「${mac?.macName}」？") },
            text = { Text("本机将失去对这台 Mac 的控制权限，需重新扫码配对。") },
            confirmButton = { TextButton(onClick = { confirm = false; vm.forget() }) { Text("忘记", color = XColors.Red) } },
            dismissButton = { TextButton(onClick = { confirm = false }) { Text("取消") } },
        )
    }
}

// MARK: - 小控件

@Composable
private fun <T> Picker(options: List<Pair<T, String>>, selected: T, enabled: Boolean = true, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        SmallButton((options.firstOrNull { it.first == selected }?.second ?: "—") + " ▾", enabled = enabled) { open = true }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (v, label) -> DropdownMenuItem(text = { Text(label, fontSize = 13.sp) }, onClick = { open = false; onSelect(v) }) }
        }
    }
}

private fun notificationsGranted(ctx: android.content.Context): Boolean =
    Build.VERSION.SDK_INT < 33 ||
        androidx.core.content.ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED
