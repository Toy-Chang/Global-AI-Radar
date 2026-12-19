import Foundation
import Security

public protocol SecretStore: Sendable {
    func get(_ account: String) -> String?
    func set(_ account: String, _ value: String) throws
    func delete(_ account: String) throws
}

/// API keys in the macOS login Keychain (generic password, this-device-only, accessible after first unlock).
public struct KeychainStore: SecretStore {
    public let service: String
    public init(service: String = "io.github.globalairadar.provider-key") { self.service = service }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func get(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func set(_ account: String, _ value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = base(account)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            q[kSecAttrLabel as String] = "Global AI Radar API Key (\(account))"
            let s = SecItemAdd(q as CFDictionary, nil)
            guard s == errSecSuccess else { throw RadarError.config("Keychain 写入失败 (\(s))") }
        } else if status != errSecSuccess {
            throw RadarError.config("Keychain 更新失败 (\(status))")
        }
    }

    public func delete(_ account: String) throws {
        let s = SecItemDelete(base(account) as CFDictionary)
        guard s == errSecSuccess || s == errSecItemNotFound else { throw RadarError.config("Keychain 删除失败 (\(s))") }
    }
}

/// In-memory store for tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var dict: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func get(_ a: String) -> String? { lock.lock(); defer { lock.unlock() }; return dict[a] }
    public func set(_ a: String, _ v: String) throws { lock.lock(); dict[a] = v; lock.unlock() }
    public func delete(_ a: String) throws { lock.lock(); dict[a] = nil; lock.unlock() }
}
