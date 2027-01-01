import Foundation
import Security

/// Nothing in this type is written to preferences or to a conversation.
/// Browser credentials are supplied by the owner of a registered OAuth app.
struct PluginAccount: Codable, Sendable {
    let plugin: WorkspacePlugin
    var method: PluginMethod
    var token = ""
    var clientID = ""
    var clientSecret = ""
    var refreshToken = ""
    var expiresAt: Date?
    var allowsPrivateSlack = false
    var organization = ""
    var cliLogin = ""
    var cliUserID: Int64?

    var boundGitHubWriteActor: GitHubWriteActor? {
        guard plugin == .github, method == .cli, let cliUserID else { return nil }
        let actor = GitHubWriteActor(login: cliLogin, id: cliUserID)
        return actor.valid ? actor : nil
    }

    init(_ plugin: WorkspacePlugin) {
        self.plugin = plugin
        self.method = plugin.methods[0]
    }

    var label: String {
        switch method {
        case .cli: return "GitHub CLI · @\(cliLogin)"
        case .browser: return "Browser sign-in"
        case .token: return plugin == .sentry ? organization : plugin.tokenLabel
        }
    }

    func validate() throws {
        guard plugin.methods.contains(method) else { throw PluginIssue("Choose a supported connection method.") }
        if method == .browser {
            try LocalCredentials.validate(clientID)
            try LocalCredentials.validate(clientSecret)
        } else if method == .token {
            try LocalCredentials.validate(token)
        }
        if plugin == .sentry {
            guard (1...128).contains(organization.utf8.count),
                  organization.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { throw PluginIssue("Enter your Sentry organization slug, such as my-team.") }
        }
    }

    func connecting() async throws -> PluginAccount {
        try validate()
        var account = self
        switch method {
        case .browser:
            account = try await PluginOAuth.signIn(self)
        case .cli:
            let actor = try await PluginTools.githubActor()
            account.cliLogin = actor.login
            account.cliUserID = actor.id
        case .token:
            account.clientID = ""
            account.clientSecret = ""
        }
        if let server = PluginMCP(account) { try await server.checkTools() }
        return account
    }
}

/// Each saved connection has its own opaque reference. The provider is
/// bound both to the Keychain service and to the decoded account, preventing
/// a swapped reference from forwarding a credential to another provider.
actor PluginVault {
    private func query(_ plugin: WorkspacePlugin, _ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Chipmunk.Plugins.\(plugin.rawValue).v1",
         kSecAttrAccount as String: id.uuidString]
    }

    func save(_ account: PluginAccount, id: UUID, updating: Bool = false) throws {
        let key = query(account.plugin, id)
        let value = [kSecValueData as String: try JSONEncoder().encode(account)]
        let status: OSStatus
        if updating {
            status = SecItemUpdate(key as CFDictionary, value as CFDictionary)
        } else {
            var item = key
            item[kSecAttrLabel as String] = "Chipmunk · \(account.plugin.name)"
            item[kSecValueData as String] = value[kSecValueData as String]
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CredentialError.keychain }
    }

    func load(_ plugin: WorkspacePlugin, id: UUID) throws -> PluginAccount {
        var item = query(plugin, id)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let account = try? JSONDecoder().decode(PluginAccount.self, from: data),
              account.plugin == plugin, account.method != .cli
        else { throw CredentialError.keychain }
        try account.validate()
        return account
    }

    func remove(_ plugin: WorkspacePlugin, id: UUID) throws {
        let status = SecItemDelete(query(plugin, id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError.keychain }
    }
}
