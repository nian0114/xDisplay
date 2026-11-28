package com.xdisplay.android.data

import android.content.Context
import android.util.Base64
import com.xdisplay.client.PairedMac
import org.json.JSONObject
import java.util.UUID

/** 保存已配对的 Mac。配对密钥经 [SecretCipher] 加密，其余字段明文。 */
class PairedMacStore(context: Context, private val cipher: SecretCipher = KeystoreSecretCipher()) {
    private val prefs = context.getSharedPreferences("xdisplay_pairing", Context.MODE_PRIVATE)

    /** 本机在协议里的设备 ID：首次使用时生成，卸载前保持不变。 */
    val deviceId: String
        get() = prefs.getString(KEY_DEVICE_ID, null) ?: UUID.randomUUID().toString().also {
            prefs.edit().putString(KEY_DEVICE_ID, it).apply()
        }

    fun load(): PairedMac? {
        val json = prefs.getString(KEY_MAC, null) ?: return null
        return runCatching {
            val o = JSONObject(json)
            val secret = cipher.decrypt(Base64.decode(o.getString("secret"), Base64.NO_WRAP)) ?: return null
            PairedMac(
                macId = o.getString("macId"), macName = o.getString("macName"),
                deviceId = o.getString("deviceId"), deviceName = o.getString("deviceName"),
                host = o.getString("host"), port = o.getInt("port"), secret = secret,
            )
        }.getOrNull()
    }

    fun save(mac: PairedMac) {
        val o = JSONObject()
            .put("macId", mac.macId).put("macName", mac.macName)
            .put("deviceId", mac.deviceId).put("deviceName", mac.deviceName)
            .put("host", mac.host).put("port", mac.port)
            .put("secret", Base64.encodeToString(cipher.encrypt(mac.secret), Base64.NO_WRAP))
        prefs.edit().putString(KEY_MAC, o.toString()).apply()
    }

    fun clear() { prefs.edit().remove(KEY_MAC).apply() }

    private companion object {
        const val KEY_MAC = "mac"
        const val KEY_DEVICE_ID = "device_id"
    }
}
