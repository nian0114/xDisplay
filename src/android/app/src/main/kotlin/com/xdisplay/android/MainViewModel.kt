package com.xdisplay.android

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.xdisplay.android.net.FoundMac
import com.xdisplay.android.service.LinkService
import com.xdisplay.client.ChannelPolicy
import com.xdisplay.client.CommandResult
import com.xdisplay.client.PairOutcome
import com.xdisplay.protocol.Command
import com.xdisplay.protocol.PairingUrl
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

sealed interface PairUi {
    data object Idle : PairUi
    data object Working : PairUi
    data class Error(val message: String, val security: Boolean = false) : PairUi
}

class MainViewModel(app: Application) : AndroidViewModel(app) {
    val links = (app as XDisplayApplication).links

    val paired = links.paired
    val state = links.state
    val policy = links.prefs.policy
    val reporting = links.prefs.reporting
    val background = links.prefs.background

    private val _toasts = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val toasts: SharedFlow<String> = _toasts.asSharedFlow()

    private val _pairUi = MutableStateFlow<PairUi>(PairUi.Idle)
    val pairUi: StateFlow<PairUi> = _pairUi.asStateFlow()

    /** 用户从「设备与通道」进入重新配对时为 true，此时即使已有 Mac 也显示配对页。 */
    private val _repairing = MutableStateFlow(false)
    val repairing: StateFlow<Boolean> = _repairing.asStateFlow()

    fun startRepair() { _pairUi.value = PairUi.Idle; _repairing.value = true }
    fun cancelRepair() { _repairing.value = false; _pairUi.value = PairUi.Idle }
    fun clearPairError() { _pairUi.value = PairUi.Idle }

    /** 执行命令；失败时用提示告诉用户原因。 */
    fun run(cmd: Command, onDone: (CommandResult) -> Unit = {}) {
        viewModelScope.launch {
            val r = links.send(cmd)
            if (!r.ok) _toasts.tryEmit(r.message ?: "操作失败")
            onDone(r)
        }
    }

    fun refresh() = viewModelScope.launch {
        val r = links.refresh()
        _toasts.tryEmit(if (r.ok) "已同步最新状态" else (r.message ?: "同步失败"))
    }

    fun pairFromQr(text: String) {
        val url = PairingUrl.parse(text)
        if (url == null) { _pairUi.value = PairUi.Error("这不是 xDisplay 的配对二维码"); return }
        launchPair { links.pair(url) }
    }

    fun pairManual(found: FoundMac, code: String) = launchPair { links.pairManual(found, code) }

    private fun launchPair(block: suspend () -> PairOutcome) {
        if (_pairUi.value == PairUi.Working) return
        _pairUi.value = PairUi.Working
        viewModelScope.launch {
            when (val o = block()) {
                is PairOutcome.Success -> {
                    _pairUi.value = PairUi.Idle
                    _repairing.value = false
                    _toasts.tryEmit("已与「${o.mac.name}」配对")
                }
                is PairOutcome.Rejected -> _pairUi.value = PairUi.Error(
                    when (o.code) {
                        "bad_proof" -> "配对码不正确，请核对 Mac 上显示的 6 位数字"
                        "not_pairing" -> "Mac 当前不在配对模式，请先在 Mac 上点击「开始配对」"
                        "locked" -> "错误次数过多，请在 Mac 上重新生成配对码"
                        else -> o.message
                    }
                )
                is PairOutcome.Failed -> _pairUi.value = PairUi.Error(o.message, o.securityIssue)
            }
        }
    }

    fun forget() {
        viewModelScope.launch {
            LinkService.stop(getApplication())
            links.prefs.setBackground(false)
            links.forget()
            _toasts.tryEmit("已忘记这台 Mac")
        }
    }

    fun setPolicy(p: ChannelPolicy) = links.setPolicy(p)
    fun setReporting(on: Boolean) = links.setReporting(on)

    fun setBackground(on: Boolean) {
        links.prefs.setBackground(on)
        if (on) LinkService.start(getApplication()) else LinkService.stop(getApplication())
    }

    /** 授予蓝牙权限后重建连接，使 BLE 通道立即生效。 */
    fun onBluetoothPermissionChanged() = links.restart()
}
