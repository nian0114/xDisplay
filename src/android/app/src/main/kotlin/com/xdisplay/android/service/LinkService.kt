package com.xdisplay.android.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.xdisplay.android.MainActivity
import com.xdisplay.android.XDisplayApplication
import com.xdisplay.client.ChannelState
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * 前台服务：让手机在后台继续保持与 Mac 的连接，并每秒通过蓝牙上报信号强度。
 * 没有它，系统会在应用退到后台后很快回收蓝牙与网络，Mac 就会误判为「离座」。
 */
class LinkService : Service() {
    private var watcher: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val links = (application as XDisplayApplication).links
        if (links.paired.value == null) { stopSelf(); return START_NOT_STICKY }
        ensureChannel()
        val n = notification("正在保持与 ${links.paired.value?.macName} 的连接")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
        links.start()
        watcher?.cancel()
        watcher = links.scope.launch {
            links.state.collect { s ->
                val mac = links.paired.value?.macName ?: return@collect
                val text = when {
                    s.ble is ChannelState.Connected -> "已通过蓝牙连接 $mac · 近场联动中" + (s.bleRssi?.let { "（$it dBm）" } ?: "")
                    s.lan is ChannelState.Connected -> "已通过局域网连接 $mac（蓝牙未连接，近场联动不可用）"
                    else -> "正在连接 $mac…"
                }
                getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(text))
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        watcher?.cancel()
        super.onDestroy()
    }

    private fun ensureChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "近场连接", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "保持与 Mac 的蓝牙连接，用于离座 / 回座联动"
                    setShowBadge(false)
                }
            )
        }
    }

    private fun notification(text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle("xDisplay")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "link"
        private const val NOTIFICATION_ID = 1

        fun start(context: Context) {
            ContextCompat.startForegroundService(context, Intent(context, LinkService::class.java))
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, LinkService::class.java))
        }
    }
}
