package com.xdisplay.android.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import com.xdisplay.client.RssiSource
import com.xdisplay.client.Transport
import com.xdisplay.protocol.BleChunker
import com.xdisplay.protocol.BleReassembler
import com.xdisplay.protocol.ChannelKind
import com.xdisplay.protocol.XDProtocol
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

object BlePermissions {
    fun required(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        else arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)

    fun granted(context: Context) = required().all {
        ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
    }

    fun supported(context: Context) = context.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)

    fun adapter(context: Context): BluetoothAdapter? =
        (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
}

/**
 * BLE 通道：本机作为中心设备，扫描并连接 Mac 广播的 xDisplay GATT 服务。
 *
 * 流程：扫描(Service UUID) → 连接 → 协商 MTU → 发现服务 → 读取 info 核对 Mac ID →
 * 订阅 notify → 就绪。之后每秒读取一次 RSSI（[rssi]），供上层上报给 Mac 做近场判定。
 */
@SuppressLint("MissingPermission")
@Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
class BleGattTransport(
    private val context: Context,
    private val macId: String,
    private val scope: CoroutineScope,
) : Transport, RssiSource {
    override val channel = ChannelKind.BLE

    private val _rssi = MutableStateFlow<Int?>(null)
    override val rssi: StateFlow<Int?> = _rssi

    private val serviceUuid = UUID.fromString(XDProtocol.BLE_SERVICE)
    private val discoveryUuid = UUID.fromString(XDProtocol.BLE_DISCOVERY_SERVICE)
    private val commandUuid = UUID.fromString(XDProtocol.BLE_COMMAND_CHARACTERISTIC)
    private val notifyUuid = UUID.fromString(XDProtocol.BLE_NOTIFY_CHARACTERISTIC)
    private val infoUuid = UUID.fromString(XDProtocol.BLE_INFO_CHARACTERISTIC)
    private val cccdUuid = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

    private var listener: Transport.Listener? = null
    private val finished = AtomicBoolean(false)
    @Volatile private var opened = false
    @Volatile private var gatt: BluetoothGatt? = null
    @Volatile private var commandChar: BluetoothGattCharacteristic? = null
    @Volatile private var mtu = 23
    private var msgId = 0
    private val reassembler = BleReassembler()
    private val writes = Channel<ByteArray>(Channel.UNLIMITED)
    @Volatile private var pendingWrite: CompletableDeferred<Int>? = null
    private val jobs = mutableListOf<Job>()

    override fun open(listener: Transport.Listener) {
        this.listener = listener
        val adapter = BlePermissions.adapter(context)
        when {
            !BlePermissions.supported(context) || adapter == null -> return fail("此设备不支持蓝牙低功耗")
            !BlePermissions.granted(context) -> return fail("缺少蓝牙权限")
            !adapter.isEnabled -> return fail("蓝牙未开启")
        }
        val scanner = adapter!!.bluetoothLeScanner ?: return fail("蓝牙扫描器不可用")
        val callback = object : ScanCallback() {
            private val handled = AtomicBoolean(false)
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                if (finished.get() || !handled.compareAndSet(false, true)) return
                runCatching { scanner.stopScan(this) }
                gatt = result.device.connectGatt(context, false, gattCallback, android.bluetooth.BluetoothDevice.TRANSPORT_LE)
            }

            override fun onScanFailed(errorCode: Int) = fail("蓝牙扫描失败（$errorCode）")
        }
        scanner.startScan(
            listOf(
                ScanFilter.Builder().setServiceUuid(ParcelUuid(serviceUuid)).build(),
                ScanFilter.Builder().setServiceUuid(ParcelUuid(discoveryUuid)).build(),
            ),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_BALANCED).build(),
            callback,
        )
        jobs += scope.launch {
            delay(SCAN_TIMEOUT_MS)
            if (!opened && gatt == null) {
                runCatching { scanner.stopScan(callback) }
                fail("没有发现 Mac 的蓝牙广播，请确认 Mac 在附近且已开启「允许手机 / 手表连接」")
            }
        }
        jobs += scope.launch {
            // 连上后一段时间内仍未就绪（MTU / 服务发现 / 订阅卡住）则放弃，交给上层退避重连。
            delay(SCAN_TIMEOUT_MS + CONNECT_TIMEOUT_MS)
            if (!opened) fail("蓝牙连接超时")
        }
        scopeCleanup = { runCatching { scanner.stopScan(callback) } }
    }

    private var scopeCleanup: (() -> Unit)? = null

    override fun send(data: ByteArray): Boolean {
        if (!opened || finished.get()) return false
        val chunks = BleChunker.split(data, msgId++ and 0xFF, maxPacket = mtu - 3) ?: return false
        chunks.forEach { writes.trySend(it) }
        return true
    }

    override fun close() = fail(null)

    private fun fail(reason: String?) {
        if (!finished.compareAndSet(false, true)) return
        opened = false
        scopeCleanup?.invoke()
        jobs.forEach { it.cancel() }
        writes.close()
        _rssi.value = null
        runCatching { gatt?.disconnect(); gatt?.close() }
        gatt = null
        listener?.onClosed(reason)
    }

    // MARK: - GATT 回调

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            when (newState) {
                BluetoothProfile.STATE_CONNECTED -> if (!g.requestMtu(247)) g.discoverServices()
                BluetoothProfile.STATE_DISCONNECTED -> fail(if (opened) "蓝牙连接已断开" else "蓝牙连接失败（状态 $status）")
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, newMtu: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) mtu = newMtu
            g.discoverServices()
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            val service = g.getService(serviceUuid)
            val info = service?.getCharacteristic(infoUuid)
            commandChar = service?.getCharacteristic(commandUuid)
            if (status != BluetoothGatt.GATT_SUCCESS || info == null || commandChar == null || service.getCharacteristic(notifyUuid) == null) {
                return fail("这不是 xDisplay 的蓝牙服务")
            }
            g.readCharacteristic(info)
        }

        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, status: Int) =
            handleInfo(g, value, status)

        // Android 12 及更早版本走旧回调
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) =
            handleInfo(g, c.value ?: ByteArray(0), status)

        private fun handleInfo(g: BluetoothGatt, value: ByteArray, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) return fail("读取 Mac 信息失败")
            val mac = runCatching { JSONObject(String(value)).getString("mac") }.getOrNull()
            if (mac != macId) return fail("附近的是另一台 Mac，不是已配对的这台")
            val notify = g.getService(serviceUuid).getCharacteristic(notifyUuid)
            g.setCharacteristicNotification(notify, true)
            val cccd = notify.getDescriptor(cccdUuid) ?: return fail("缺少通知描述符")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            } else {
                cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                g.writeDescriptor(cccd)
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) return fail("订阅 Mac 通知失败")
            opened = true
            startWriter(g)
            startRssiPolling(g)
            listener?.onOpen()
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) = feed(value)
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) = feed(c.value ?: ByteArray(0))

        private fun feed(packet: ByteArray) {
            reassembler.feed(packet)?.let { listener?.onMessage(it) }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            pendingWrite?.complete(status)
        }

        override fun onReadRemoteRssi(g: BluetoothGatt, rssi: Int, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) _rssi.value = rssi
        }
    }

    // MARK: - 写入与 RSSI

    /** BLE 一次只能有一个未完成的写入：逐包写入并等待 onCharacteristicWrite。 */
    private fun startWriter(g: BluetoothGatt) {
        jobs += scope.launch {
            for (packet in writes) {
                val c = commandChar ?: break
                val done = CompletableDeferred<Int>()
                pendingWrite = done
                val started = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    g.writeCharacteristic(c, packet, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == android.bluetooth.BluetoothStatusCodes.SUCCESS
                } else {
                    c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    c.value = packet
                    g.writeCharacteristic(c)
                }
                val status = if (started) withTimeoutOrNull(WRITE_TIMEOUT_MS) { done.await() } else null
                if (status != BluetoothGatt.GATT_SUCCESS) return@launch fail("蓝牙写入失败")
            }
        }
    }

    private fun startRssiPolling(g: BluetoothGatt) {
        jobs += scope.launch {
            while (isActive) {
                g.readRemoteRssi()
                delay(1_000)
            }
        }
    }

    private companion object {
        const val SCAN_TIMEOUT_MS = 12_000L
        const val CONNECT_TIMEOUT_MS = 15_000L
        const val WRITE_TIMEOUT_MS = 5_000L
    }
}
