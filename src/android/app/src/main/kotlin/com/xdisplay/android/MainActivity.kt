package com.xdisplay.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.xdisplay.android.ui.HomeScreen
import com.xdisplay.android.ui.PairScreen
import com.xdisplay.android.ui.XDisplayTheme

class MainActivity : ComponentActivity() {
    private val vm: MainViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        handleLink(intent)
        setContent {
            XDisplayTheme {
                val paired by vm.paired.collectAsStateWithLifecycle()
                val repairing by vm.repairing.collectAsStateWithLifecycle()
                val snackbar = remember { SnackbarHostState() }
                LaunchedEffect(Unit) { vm.toasts.collect { snackbar.showSnackbar(it) } }

                if (paired == null || repairing) PairScreen(vm, hasExisting = paired != null, snackbar = snackbar)
                else HomeScreen(vm, snackbar)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleLink(intent)
    }

    /** 点击二维码链接（xdisplay://pair?...）直接进入配对。 */
    private fun handleLink(intent: Intent?) {
        intent?.data?.takeIf { it.scheme == "xdisplay" }?.let { vm.pairFromQr(it.toString()) }
    }

    override fun onStart() {
        super.onStart()
        vm.links.start()
    }

    override fun onStop() {
        super.onStop()
        // 没有开启「后台保持连接」时，退到后台就释放蓝牙与网络，避免无谓耗电。
        if (!vm.links.prefs.background.value) vm.links.stop()
    }
}
