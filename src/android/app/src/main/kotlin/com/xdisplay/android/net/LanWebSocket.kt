package com.xdisplay.android.net

import com.xdisplay.client.Transport
import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.XDProtocol
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** 局域网通道：到 Mac 的 WebSocket（文本帧，内容为加密信封 JSON）。 */
class LanWebSocket(
    private val client: OkHttpClient,
    private val scope: CoroutineScope,
    /** 解析 Mac 的地址；返回 null 表示找不到。允许在这里做 Bonjour 重新发现。 */
    private val endpoint: suspend () -> Pair<String, Int>?,
) : Transport {
    override val channel = ChannelKind.LAN

    @Volatile private var socket: WebSocket? = null
    private val closed = AtomicBoolean(false)
    private var listener: Transport.Listener? = null

    override fun open(listener: Transport.Listener) {
        this.listener = listener
        scope.launch(Dispatchers.IO) {
            val ep = endpoint()
            if (ep == null || closed.get()) return@launch fail("找不到 Mac，请确认手机与 Mac 在同一 Wi-Fi")
            val host = if (ep.first.contains(':')) "[${ep.first}]" else ep.first
            val request = Request.Builder().url("http://$host:${ep.second}${XDProtocol.WEB_SOCKET_PATH}").build()
            socket = client.newWebSocket(request, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) { listener.onOpen() }
                override fun onMessage(webSocket: WebSocket, text: String) { listener.onMessage(text.toByteArray()) }
                override fun onMessage(webSocket: WebSocket, bytes: ByteString) { listener.onMessage(bytes.toByteArray()) }
                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
                override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { fail(null) }
                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                    fail(t.message ?: "局域网连接失败")
                }
            })
        }
    }

    override fun send(data: ByteArray): Boolean = socket?.send(String(data)) == true

    override fun close() {
        socket?.close(1000, null)
        fail(null)
    }

    private fun fail(reason: String?) {
        if (closed.compareAndSet(false, true)) {
            socket?.cancel()
            listener?.onClosed(reason)
        }
    }

    companion object {
        fun newClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(5, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)      // WebSocket 长连接不设读超时
            .pingInterval(20, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .build()
    }
}
