package com.xdisplay.android.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.DesktopWindows
import androidx.compose.material.icons.outlined.Keyboard
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.xdisplay.android.MainViewModel
import com.xdisplay.android.PairUi
import com.xdisplay.android.net.FoundMac

private enum class PairMode { Welcome, Scan, Manual }

@Composable
fun PairScreen(vm: MainViewModel, hasExisting: Boolean, snackbar: SnackbarHostState) {
    var mode by remember { mutableStateOf(PairMode.Welcome) }
    val ui by vm.pairUi.collectAsStateWithLifecycle()

    Scaffold(containerColor = XColors.Bg, snackbarHost = { SnackbarHost(snackbar) }) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                if (mode != PairMode.Welcome || hasExisting) {
                    IconButton(onClick = {
                        vm.clearPairError()
                        if (mode != PairMode.Welcome) mode = PairMode.Welcome else vm.cancelRepair()
                    }) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "返回") }
                } else Spacer(Modifier.size(48.dp))
            }
            when (mode) {
                PairMode.Welcome -> Welcome(hasExisting, ui, onScan = { vm.clearPairError(); mode = PairMode.Scan }, onManual = { vm.clearPairError(); mode = PairMode.Manual })
                PairMode.Scan -> ScanPane(vm, ui)
                PairMode.Manual -> ManualPane(vm, ui)
            }
        }
    }
}

@Composable
private fun Welcome(hasExisting: Boolean, ui: PairUi, onScan: () -> Unit, onManual: () -> Unit) {
    Column(Modifier.fillMaxSize().padding(horizontal = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Spacer(Modifier.height(32.dp))
        Box(Modifier.size(72.dp).clip(RoundedCornerShape(18.dp)).background(XColors.Accent), contentAlignment = Alignment.Center) {
            Icon(Icons.Outlined.DesktopWindows, null, Modifier.size(38.dp), tint = Color.White)
        }
        Spacer(Modifier.height(20.dp))
        Text(if (hasExisting) "重新配对" else "连接你的 Mac", fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(8.dp))
        Text(
            "在 Mac 上打开 xDisplay › 联动与连接，点击「开始配对」，会出现二维码和 6 位配对码。",
            fontSize = 13.sp, color = XColors.Txt2, lineHeight = 19.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
        Spacer(Modifier.height(24.dp))
        // 通过二维码链接（深链）直接进入配对时，也要让用户看到进度与结果
        when (ui) {
            is PairUi.Working -> Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 16.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Spacer(Modifier.size(10.dp)); Text("正在配对…", fontSize = 13.sp, color = XColors.Txt2)
            }
            is PairUi.Error -> Box(Modifier.padding(bottom = 16.dp)) { ErrorCard(ui) {} }
            PairUi.Idle -> Spacer(Modifier.height(8.dp))
        }
        Button(onClick = onScan, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(12.dp)) {
            Icon(Icons.Outlined.QrCodeScanner, null); Spacer(Modifier.size(8.dp)); Text("扫描二维码", fontSize = 15.sp)
        }
        Spacer(Modifier.height(10.dp))
        OutlinedButton(onClick = onManual, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(12.dp)) {
            Icon(Icons.Outlined.Keyboard, null); Spacer(Modifier.size(8.dp)); Text("手动输入配对码", fontSize = 15.sp)
        }
        Spacer(Modifier.height(24.dp))
        Text("手机需要与 Mac 在同一 Wi-Fi 下完成首次配对。配对后，近场联动只需要蓝牙。", fontSize = 11.5.sp, color = XColors.Txt3, lineHeight = 17.sp,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
    }
}

@Composable
private fun ScanPane(vm: MainViewModel, ui: PairUi) {
    val ctx = LocalContext.current
    var granted by remember { mutableStateOf(ContextCompat.checkSelfPermission(ctx, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
    LaunchedEffect(Unit) { if (!granted) launcher.launch(Manifest.permission.CAMERA) }

    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Text("扫描 Mac 上的二维码", fontSize = 20.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(14.dp))
        Box(Modifier.fillMaxWidth().weight(1f).clip(RoundedCornerShape(16.dp)).background(Color.Black), contentAlignment = Alignment.Center) {
            when {
                ui is PairUi.Working -> Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(color = Color.White)
                    Spacer(Modifier.height(12.dp)); Text("正在配对…", color = Color.White)
                }
                !granted -> Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("需要相机权限才能扫码", color = Color.White, fontSize = 14.sp)
                    Spacer(Modifier.height(12.dp))
                    Button(onClick = { launcher.launch(Manifest.permission.CAMERA) }) { Text("授权相机") }
                }
                ui is PairUi.Error -> Unit
                else -> QrScanner(Modifier.fillMaxSize()) { vm.pairFromQr(it) }
            }
        }
        Spacer(Modifier.height(12.dp))
        (ui as? PairUi.Error)?.let { ErrorCard(it) { vm.clearPairError() } }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun ManualPane(vm: MainViewModel, ui: PairUi) {
    val macs by remember { vm.links.discover() }.collectAsStateWithLifecycle(initialValue = emptyList())
    var selected by remember { mutableStateOf<FoundMac?>(null) }
    var code by remember { mutableStateOf("") }
    val target = selected ?: macs.singleOrNull()

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp)) {
        Text("输入配对码", fontSize = 20.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(6.dp))
        Text("先在 Mac 上点击「开始配对」，再选择这台 Mac 并输入屏幕上的 6 位数字。", fontSize = 12.5.sp, color = XColors.Txt2, lineHeight = 18.sp)

        SectionLabel("附近的 Mac")
        if (macs.isEmpty()) {
            XCard {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 6.dp)) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Spacer(Modifier.size(10.dp))
                    Text("正在查找同一 Wi-Fi 下的 Mac…", fontSize = 12.sp, color = XColors.Txt2)
                }
            }
        }
        macs.forEach { m ->
            val isSel = target?.macId == m.macId
            Row(
                Modifier.fillMaxWidth().padding(bottom = 8.dp).clip(RoundedCornerShape(12.dp)).background(Color.White)
                    .border(if (isSel) 1.5.dp else 0.dp, if (isSel) XColors.Accent else Color.Transparent, RoundedCornerShape(12.dp))
                    .clickable { selected = m }.padding(13.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Outlined.DesktopWindows, null, tint = XColors.Accent)
                Spacer(Modifier.size(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(m.macName, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    Text("${m.host}:${m.port}", fontSize = 11.sp, color = XColors.Txt2)
                }
                if (isSel) Tag("已选择", Tone.Blue)
            }
        }

        SectionLabel("配对码")
        OutlinedTextField(
            value = code, onValueChange = { v -> code = v.filter(Char::isDigit).take(6); vm.clearPairError() },
            singleLine = true, modifier = Modifier.fillMaxWidth(), placeholder = { Text("6 位数字") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
            textStyle = androidx.compose.ui.text.TextStyle(fontSize = 24.sp, letterSpacing = 6.sp, fontWeight = FontWeight.Bold),
            shape = RoundedCornerShape(12.dp),
        )
        Spacer(Modifier.height(14.dp))
        (ui as? PairUi.Error)?.let { ErrorCard(it) { vm.clearPairError() }; Spacer(Modifier.height(14.dp)) }
        Button(
            onClick = { target?.let { vm.pairManual(it, code) } },
            enabled = target != null && code.length == 6 && ui !is PairUi.Working,
            modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(12.dp),
            colors = ButtonDefaults.buttonColors(),
        ) {
            if (ui is PairUi.Working) CircularProgressIndicator(Modifier.size(20.dp), color = Color.White, strokeWidth = 2.dp) else Text("配对", fontSize = 15.sp)
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun ErrorCard(e: PairUi.Error, onDismiss: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(XColors.Red.copy(alpha = 0.10f)).clickable(onClick = onDismiss).padding(12.dp),
        verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(Icons.Outlined.Warning, null, tint = XColors.Red, modifier = Modifier.size(18.dp))
        Column {
            if (e.security) Text("安全警告", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFFC92A22))
            Text(e.message, fontSize = 12.5.sp, color = Color(0xFFC92A22), lineHeight = 18.sp)
        }
    }
}
