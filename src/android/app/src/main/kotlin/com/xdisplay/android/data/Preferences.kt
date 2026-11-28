package com.xdisplay.android.data

import android.content.Context
import com.xdisplay.client.ChannelPolicy
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** 手机端自己的偏好（不影响 Mac 上的设置）。 */
class Preferences(context: Context) {
    private val prefs = context.getSharedPreferences("xdisplay_prefs", Context.MODE_PRIVATE)

    private val _policy = MutableStateFlow(
        if (prefs.getString("policy", null) == "ble") ChannelPolicy.BLE_ONLY else ChannelPolicy.AUTO
    )
    val policy: StateFlow<ChannelPolicy> = _policy.asStateFlow()

    private val _reporting = MutableStateFlow(prefs.getBoolean("reporting", true))
    /** 让这台手机通过蓝牙上报信号强度，充当近场传感器。 */
    val reporting: StateFlow<Boolean> = _reporting.asStateFlow()

    private val _background = MutableStateFlow(prefs.getBoolean("background", false))
    /** 用前台服务在后台保持连接与上报。 */
    val background: StateFlow<Boolean> = _background.asStateFlow()

    fun setPolicy(p: ChannelPolicy) {
        _policy.value = p
        prefs.edit().putString("policy", if (p == ChannelPolicy.BLE_ONLY) "ble" else "auto").apply()
    }

    fun setReporting(on: Boolean) { _reporting.value = on; prefs.edit().putBoolean("reporting", on).apply() }
    fun setBackground(on: Boolean) { _background.value = on; prefs.edit().putBoolean("background", on).apply() }
}
