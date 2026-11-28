package com.xdisplay.android.net

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import com.xdisplay.protocol.XDProtocol
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean

data class FoundMac(val serviceName: String, val host: String, val port: Int, val macId: String, val macName: String)

/** 通过 Bonjour（NSD）发现局域网内的 Mac。 */
class MacDiscovery(context: Context) {
    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager

    /** 持续发现，每次有变化就发出完整列表。收集结束时自动停止。 */
    @Suppress("DEPRECATION")
    fun discover(): Flow<List<FoundMac>> = callbackFlow {
        val found = LinkedHashMap<String, FoundMac>()
        val queue = ConcurrentLinkedQueue<NsdServiceInfo>()
        val resolving = AtomicBoolean(false)

        fun resolveNext() {
            if (!resolving.compareAndSet(false, true)) return
            val next = queue.poll()
            if (next == null) { resolving.set(false); return }
            nsd.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) { resolving.set(false); resolveNext() }
                override fun onServiceResolved(info: NsdServiceInfo) {
                    val attrs = info.attributes
                    val macId = attrs["mac"]?.let { String(it) }
                    val host = info.host?.hostAddress
                    if (macId != null && host != null) {
                        found[info.serviceName] = FoundMac(
                            info.serviceName, host, info.port, macId, attrs["name"]?.let { String(it) } ?: info.serviceName,
                        )
                        trySend(found.values.toList())
                    }
                    resolving.set(false); resolveNext()
                }
            })
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { close() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) { queue.add(info); resolveNext() }
            override fun onServiceLost(info: NsdServiceInfo) {
                if (found.remove(info.serviceName) != null) trySend(found.values.toList())
            }
        }
        nsd.discoverServices(XDProtocol.BONJOUR_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        awaitClose { runCatching { nsd.stopServiceDiscovery(listener) } }
    }

    /** 按 Mac ID 查找（地址变化后用于重新定位）。 */
    suspend fun find(macId: String, timeoutMs: Long = 4_000): FoundMac? =
        withTimeoutOrNull(timeoutMs) { discover().first { list -> list.any { it.macId == macId } }.first { it.macId == macId } }
}
