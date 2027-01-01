import Darwin
import Foundation

/// The three cleanup operations have independent evidence. No path, key,
/// remote address, draft body, peer ID or receipt ID enters the UI result.
struct WorkspaceForgetReceipt: Equatable {
    enum Remote: Equatable { case confirmedRemoved, notContacted, unconfirmed, accessEnded }
    enum Credential: Equatable { case confirmedRemoved, notSaved, unconfirmed }
    enum Cache: Equatable { case removed, absent, notExpected, unsafeRetained, unconfirmed }
    let remote: Remote
    let credential: Credential
    let cache: Cache
    let hadPending: Bool

    var summary: String {
        let host: String
        switch remote {
        case .confirmedRemoved: host = "The Mac confirmed revocation."
        case .notContacted: host = "The Mac was not contacted; revoke this device on the Mac if it is still listed."
        case .unconfirmed: host = "Remote revocation could not be confirmed; check Mac Link on the Mac."
        case .accessEnded: host = "Access ended; the Mac's saved device list was not independently checked."
        }
        let key: String
        switch credential {
        case .confirmedRemoved: key = "The device's saved pairing was removed."
        case .notSaved: key = "This pairing had no saved credential."
        case .unconfirmed: key = "Removal of the saved pairing could not be confirmed; check Keychain before reconnecting."
        }
        let local: String
        switch cache {
        case .removed: local = "The exact encrypted device cache was removed."
        case .absent: local = "No encrypted cache was present for this pairing."
        case .notExpected: local = "This temporary pairing did not have a saved device cache."
        case .unsafeRetained: local = "A linked or otherwise unsafe cache entry was left untouched; check local storage."
        case .unconfirmed: local = "Removal of the encrypted cache could not be confirmed; check local storage."
        }
        let pending = hadPending ? " An unresolved action may already have reached the Mac. Inspect it there before repeating it." : ""
        return "\(host) \(key) \(local)\(pending)"
    }
}

/// Remove only the exact app-owned UUID.sealed regular, single-linked entry
/// within the configured private cache folder. Never recurse or follow a
/// symlink, and never enumerate, remove or read another peer's cache.
enum WorkspaceDeviceCacheCleanup {
    static func remove(peerID: UUID, directory: URL?) -> WorkspaceForgetReceipt.Cache {
        DeviceSealedCache.removeOwned(peerID: peerID, directory: directory)
    }
}
