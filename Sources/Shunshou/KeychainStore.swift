import Foundation
import Security

// 翻译凭据 Keychain 存储（阶段3#14）：原先明文躺在 config.json（默认 644 权限同组/他人可读），
// 迁 Keychain 后 config.json 不再存任何密钥（存量由启动迁移搬运，见 ConfigStore.migrateCredentialsToKeychain）。
// 结构：service 固定 = com.llitgq.shunshou.keys，account = 凭据名（与 AppConfig 旧字段同名，一一对应）。

enum KeychainStore {
    static let service = "com.llitgq.shunshou.keys"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// 写入（幂等：已存在则更新）。返回 false=Keychain 拒绝（调用方应保留原处数据不丢）
    @discardableResult
    static func set(_ account: String, value: String) -> Bool {
        let data = Data(value.utf8)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let st = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if st == errSecSuccess { return true }
        if st == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        Log.e("Keychain 写入失败 \(account)：\(st)")
        return false
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
