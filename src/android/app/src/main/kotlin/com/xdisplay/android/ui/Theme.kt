package com.xdisplay.android.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.material3.Icon

/** 颜色与尺寸取自 prototype/DESIGN_SPEC.md（手机端部分）。 */
object XColors {
    val Accent = Color(0xFF007AFF)
    val Green = Color(0xFF34C759)
    val Orange = Color(0xFFFF9500)
    val Red = Color(0xFFFF3B30)
    val Txt = Color(0xFF1D1D1F)
    val Txt2 = Color(0xFF6E6E73)
    val Txt3 = Color(0xFF76767B)
    val Bg = Color(0xFFF2F2F7)
    val Card = Color.White
    val Hairline = Color(0x14000000)
    val Fill = Color(0xFFF2F2F7)
    val Dark = Color(0xFF1C1C1E)
}

@Composable
fun XDisplayTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = lightColorScheme(
            primary = XColors.Accent, onPrimary = Color.White,
            background = XColors.Bg, surface = XColors.Card, onSurface = XColors.Txt,
            error = XColors.Red,
        ),
        content = content,
    )
}

@Composable
fun XCard(modifier: Modifier = Modifier, padded: Boolean = true, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(12.dp),
        color = XColors.Card,
        border = BorderStroke(0.5.dp, XColors.Hairline),
    ) {
        Column(Modifier.padding(horizontal = 13.dp, vertical = if (padded) 11.dp else 2.dp), content = content)
    }
}

@Composable
fun SectionLabel(text: String, trailing: (@Composable () -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().padding(start = 6.dp, end = 4.dp, top = 14.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = XColors.Txt2, modifier = Modifier.weight(1f))
        trailing?.invoke()
    }
}

enum class Tone { On, Off, Blue, Orange, Red }

@Composable
fun Tag(text: String, tone: Tone = Tone.Off) {
    val (fg, bg) = when (tone) {
        Tone.On -> Color(0xFF1E8E3E) to XColors.Green.copy(alpha = 0.14f)
        Tone.Off -> Color(0xFF8E8E93) to XColors.Fill
        Tone.Blue -> Color(0xFF0066CC) to XColors.Accent.copy(alpha = 0.12f)
        Tone.Orange -> Color(0xFFB26200) to XColors.Orange.copy(alpha = 0.14f)
        Tone.Red -> Color(0xFFC92A22) to XColors.Red.copy(alpha = 0.12f)
    }
    Box(Modifier.clip(RoundedCornerShape(5.dp)).background(bg).padding(horizontal = 7.dp, vertical = 3.dp)) {
        Text(text, fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = fg, maxLines = 1)
    }
}

/** 一行：左侧标题 + 说明，右侧控件。 */
@Composable
fun Row2(
    title: String,
    subtitle: String? = null,
    modifier: Modifier = Modifier,
    divider: Boolean = true,
    trailing: @Composable () -> Unit,
) {
    Column(modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(end = 10.dp)) {
                Text(title, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = XColors.Txt)
                if (subtitle != null) Text(subtitle, fontSize = 11.sp, color = XColors.Txt2, lineHeight = 15.sp)
            }
            trailing()
        }
        if (divider) Box(Modifier.fillMaxWidth().height(0.5.dp).background(XColors.Hairline))
    }
}

@Composable
fun SwitchRow(
    title: String,
    subtitle: String? = null,
    checked: Boolean,
    enabled: Boolean = true,
    tint: Color = XColors.Green,
    divider: Boolean = true,
    onChange: (Boolean) -> Unit,
) {
    Row2(title, subtitle, divider = divider) {
        Switch(
            checked = checked, onCheckedChange = onChange, enabled = enabled,
            colors = SwitchDefaults.colors(checkedTrackColor = tint, checkedThumbColor = Color.White, uncheckedTrackColor = Color(0xFFD1D1D6),
                uncheckedThumbColor = Color.White, uncheckedBorderColor = Color.Transparent, checkedBorderColor = Color.Transparent),
        )
    }
}

@Composable
fun SmallButton(text: String, enabled: Boolean = true, danger: Boolean = false, primary: Boolean = false, onClick: () -> Unit) {
    Button(
        onClick = onClick, enabled = enabled,
        shape = RoundedCornerShape(8.dp),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 12.dp, vertical = 0.dp),
        modifier = Modifier.heightIn(min = 32.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (primary) XColors.Accent else Color.White,
            contentColor = if (primary) Color.White else if (danger) XColors.Red else XColors.Txt,
            disabledContainerColor = XColors.Fill, disabledContentColor = XColors.Txt3,
        ),
        border = if (primary) null else BorderStroke(0.5.dp, Color(0x24000000)),
    ) { Text(text, fontSize = 12.sp, fontWeight = FontWeight.Medium) }
}

/** 快捷操作大按钮（2 列网格里的单元）。 */
@Composable
fun ActionTile(
    icon: ImageVector,
    text: String,
    modifier: Modifier = Modifier,
    dark: Boolean = false,
    color: Color = XColors.Accent,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Surface(
        modifier = modifier.heightIn(min = 64.dp).alpha(if (enabled) 1f else 0.4f).clickable(enabled = enabled, onClick = onClick),
        shape = RoundedCornerShape(12.dp),
        color = if (dark) XColors.Dark else Color.White,
    ) {
        Column(Modifier.padding(horizontal = 8.dp, vertical = 10.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
            Icon(icon, null, Modifier.size(20.dp), tint = if (dark) Color.White else color)
            Spacer(Modifier.height(5.dp))
            Text(text, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = if (dark) Color.White else color, maxLines = 2)
        }
    }
}

@Composable
fun Dot(color: Color) {
    Box(Modifier.size(7.dp).clip(CircleShape).background(color))
}
