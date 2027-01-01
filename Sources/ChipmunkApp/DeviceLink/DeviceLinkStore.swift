import Foundation
import Security

enum DeviceLinkAccess: String, Codable, Sendable {
    // Persist a distinct raw access for restricted monitor grants. An older
    // Mac binary must fail to decode that roster, never silently grant its
    // saved monitor the old broad read role.
    case read, control, codingMonitor
}
enum DeviceLinkPeerScope: String, Codable, Sendable {
    // Only the encrypted offer to clients contains this optional marker.
    case codingMonitor
}

struct DeviceLinkPeer: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let access: DeviceLinkAccess
    let expires: Date
    var lastSeen: Date
    // The host rotates this on resume so old suspended handlers cannot
    // regain permission after Stop → Resume with the same saved device.
    var generation = UUID()
    // The host stores its true .codingMonitor access and no optional
    // projection marker. A legacy phone sees .read on the encrypted offer,
    // but the host never relies on the phone's understanding of the scope.
    var scope: DeviceLinkPeerScope? = nil
    var isCodingMonitor: Bool { access == .codingMonitor || scope == .codingMonitor }
    var hostGrantValid: Bool { scope == nil }
    var clientGrantValid: Bool { access != .codingMonitor && (scope == nil || access == .read) }
    var permissionLabel: String {
        isCodingMonitor ? "Coding monitor (read only)" : access == .control ? "Control" : "Read only"
    }

    func clientProjection() -> Self? {
        guard hostGrantValid else { return nil }
        if access == .codingMonitor {
            return Self(id: id, name: name, access: .read, expires: expires, lastSeen: lastSeen,
                        generation: generation, scope: .codingMonitor)
        }
        return self
    }
}

enum DeviceLinkError: UInt8, Error, LocalizedError {
    case offline = 1, denied, expired, invalid, busy, large, storage, unavailable

    var errorDescription: String? {
        switch self {
        case .offline: return "Can’t reach the Mac. Check that it’s awake, hosting and reachable through your tunnel."
        case .denied: return "The Mac didn’t grant access. Request a new invitation."
        case .expired: return "Access expired. Pair again on the Mac."
        case .invalid: return "Couldn’t verify the connection. Check the address, Mac identity and app versions."
        case .busy: return "Another connection is in progress. Try again shortly."
        case .large: return "This update exceeds the 4 MiB limit."
        case .storage: return "Couldn’t access the saved pairing. Check Keychain access and try again."
        case .unavailable: return "The Mac couldn’t complete the request. Check Chipmunk on the Mac."
        }
    }
}

/// Each role gets its own Keychain item. Nothing is read or created on launch.
/// The memory store has no fallback to Security.framework or user preferences.
final class DeviceLinkStore {
    enum Slot: Hashable {
        case host(String), client

        var account: String {
            switch self {
            case .client: return "client"
            case .host(let scope): return "host." + scope
            }
        }
    }
    static var keychain: DeviceLinkStore { DeviceLinkStore(persistent: true) }
    static func memory() -> DeviceLinkStore { DeviceLinkStore(persistent: false) }
    /// Synthetic memory-only failure seam. Production Keychain operations
    /// cannot be overridden or bypassed by this fixture.
    static func memory(rejectRemoval: @escaping () -> Bool) -> DeviceLinkStore {
        DeviceLinkStore(persistent: false, rejectRemoval: rejectRemoval)
    }

    private let persistent: Bool
    private let rejectRemoval: (() -> Bool)?
    private var records = [Slot: Data]()
    private init(persistent: Bool, rejectRemoval: (() -> Bool)? = nil) {
        self.persistent = persistent; self.rejectRemoval = rejectRemoval
    }

    private func query(_ slot: Slot) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Chipmunk.DeviceLink.v1",
         kSecAttrAccount as String: slot.account,
         kSecAttrSynchronizable as String: false]
    }

    func load<T: Decodable>(_ type: T.Type, from slot: Slot) throws -> T? {
        let data: Data
        if persistent {
            var item = query(slot)
            item[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(item as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let value = result as? Data else { throw DeviceLinkError.storage }
            data = value
        } else {
            guard let value = records[slot] else { return nil }
            data = value
        }
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw DeviceLinkError.storage }
        return value
    }

    func save<T: Encodable>(_ value: T, to slot: Slot) throws {
        let data = try JSONEncoder().encode(value)
        guard persistent else { records[slot] = data; return }
        var item = query(slot)
        let fields = [kSecValueData as String: data]
        var status = SecItemUpdate(item as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrLabel as String] = "Chipmunk workspace pairing (\(slot.account))"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DeviceLinkError.storage }
    }

    func remove(_ slot: Slot) throws {
        guard persistent else {
            if rejectRemoval?() == true { throw DeviceLinkError.storage }
            records[slot] = nil; return
        }
        let status = SecItemDelete(query(slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DeviceLinkError.storage }
    }
}
