import ChipmunkCore
import CryptoKit
import Foundation
import Security

/// Only this reference goes into defaults. Neither the token nor the random
/// key used to seal it is part of a chat, project, or session backup.
struct APIKeyFile: Codable, Equatable, Sendable {
    let directory: URL
    let id: UUID
    let digest: Data

    var url: URL { directory.appendingPathComponent("Chipmunk-\(id.uuidString).key") }
}

enum CredentialError: LocalizedError {
    case invalid, directory, unavailable, keychain, file

    var errorDescription: String? {
        switch self {
        case .invalid: return "Enter an API key without spaces or control characters."
        case .directory: return "Choose a writable folder on this Mac."
        case .unavailable: return "Couldn’t open the saved key. Reconnect its drive, or replace or forget the key in Settings."
        case .keychain: return "Couldn’t access the Chipmunk key in macOS Keychain. Unlock it and try again."
        case .file: return "Couldn’t update the encrypted key file. Check folder access and try again."
        }
    }
}

protocol WrappingKeyStore: Sendable {
    func put(_ key: Data, id: UUID) throws
    func get(_ id: UUID) throws -> Data
    func remove(_ id: UUID) throws
}

struct MacWrappingKeys: WrappingKeyStore {
    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Chipmunk.LocalAPI.wrapping-key.v1",
         kSecAttrAccount as String: id.uuidString]
    }

    func put(_ key: Data, id: UUID) throws {
        var item = query(id)
        item[kSecAttrLabel as String] = "Chipmunk local API encryption key"
        item[kSecValueData as String] = key
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CredentialError.keychain }
    }

    func get(_ id: UUID) throws -> Data {
        var item = query(id)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let key = result as? Data, key.count == 32 else { throw CredentialError.keychain }
        return key
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError.keychain }
    }
}

/// Keychain operations can prompt or block, so keep them off the main actor.
actor LocalCredentials {
    private let keys: any WrappingKeyStore
    init(keys: any WrappingKeyStore = MacWrappingKeys()) { self.keys = keys }

    static func validate(_ token: String) throws {
        guard !token.isEmpty, token.utf8.count <= 8192,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CredentialError.invalid }
    }

    func save(_ token: String, for endpoint: LocalAPIEndpoint, in folder: URL) throws -> APIKeyFile {
        try Self.validate(token)
        let directory = folder.resolvingSymlinksInPath()
        guard directory.isFileURL,
              let info = try? directory.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]),
              info.isDirectory == true, info.volumeIsLocal == true else { throw CredentialError.directory }

        let key = SymmetricKey(size: .bits256)
        let aad = Data(endpoint.url.absoluteString.utf8)
        guard let bytes = try AES.GCM.seal(Data(token.utf8), using: key, authenticating: aad).combined
        else { throw CredentialError.file }
        let file = APIKeyFile(directory: directory, id: UUID(), digest: Data(SHA256.hash(data: bytes)))
        try keys.put(key.withUnsafeBytes { Data($0) }, id: file.id)
        do {
            try bytes.write(to: file.url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path)
            return file
        } catch {
            try? forget(file)
            throw CredentialError.file
        }
    }

    private func contents(_ file: APIKeyFile) -> Data? {
        guard file.directory.isFileURL,
              let info = try? file.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .volumeIsLocalKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, info.volumeIsLocal == true,
              let size = info.fileSize, size <= 8192 + 28,
              let data = try? Data(contentsOf: file.url),
              Data(SHA256.hash(data: data)) == file.digest else { return nil }
        return data
    }

    func load(_ file: APIKeyFile, for endpoint: LocalAPIEndpoint) throws -> String {
        guard let data = contents(file) else { throw CredentialError.unavailable }
        let key = SymmetricKey(data: try keys.get(file.id))
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let token = try? AES.GCM.open(box, using: key, authenticating: Data(endpoint.url.absoluteString.utf8)),
              let value = String(data: token, encoding: .utf8) else { throw CredentialError.unavailable }
        return value
    }

    func forget(_ file: APIKeyFile) throws {
        // Never remove an unrelated replacement or recurse into a directory.
        // Removing the wrapping key also works when the volume is offline.
        if contents(file) != nil, unlink(file.url.path) != 0, errno != ENOENT {
            throw CredentialError.file
        }
        try keys.remove(file.id)
    }
}
