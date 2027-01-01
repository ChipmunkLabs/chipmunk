import Foundation
import Security

/// No reads or writes on initialization. The provider participates in the
/// service name, so a swapped reference cannot send a key to another host.
@MainActor
final class CloudKeyVault {
    private struct Slot: Hashable {
        let provider: CloudProvider
        let id: UUID
    }
    private let persistent: Bool
    private var keys: [Slot: String] = [:]
    private init(persistent: Bool) { self.persistent = persistent }
    static func keychain() -> CloudKeyVault { CloudKeyVault(persistent: true) }
    static func memory() -> CloudKeyVault { CloudKeyVault(persistent: false) }

    private func query(_ provider: CloudProvider, _ id: UUID) throws -> [String: Any] {
        guard provider != .plan else { throw CloudIssue.denied }
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Chipmunk.CloudAPI.\(provider.host).v1",
                kSecAttrAccount as String: id.uuidString,
                kSecAttrSynchronizable as String: false]
    }

    func save(_ token: String, for provider: CloudProvider, id: UUID) throws {
        try LocalCredentials.validate(token)
        var item = try query(provider, id)
        if !persistent { keys[Slot(provider: provider, id: id)] = token; return }
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrLabel as String] = "Chipmunk · \(provider.rawValue)"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CredentialError.keychain }
    }

    func load(_ provider: CloudProvider, id: UUID) throws -> String {
        var item = try query(provider, id)
        if !persistent {
            guard let token = keys[Slot(provider: provider, id: id)] else { throw CredentialError.keychain }
            return token
        }
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8)
        else { throw CredentialError.keychain }
        try LocalCredentials.validate(token)
        return token
    }

    func forget(_ provider: CloudProvider, id: UUID) throws {
        let item = try query(provider, id)
        if !persistent { keys.removeValue(forKey: Slot(provider: provider, id: id)); return }
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError.keychain }
    }
}
