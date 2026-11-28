import Foundation
import Security
import XDisplayCore

/// 配对密钥存放在钥匙串（仅本机、首次解锁后可读），不写入状态文件。
final class KeychainSecretStore: SecretStore {
    private let service: String

    init(service: String = "com.xdisplay.mac.pairing") { self.service = service }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id]
    }

    func secret(for deviceID: String) -> Data? {
        var q = query(deviceID)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    func setSecret(_ secret: Data, for deviceID: String) throws {
        SecItemDelete(query(deviceID) as CFDictionary)
        var q = query(deviceID)
        q[kSecValueData as String] = secret
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw DisplayError.failed("钥匙串写入失败（\(status)）")
        }
    }

    func deleteSecret(for deviceID: String) {
        SecItemDelete(query(deviceID) as CFDictionary)
    }
}
