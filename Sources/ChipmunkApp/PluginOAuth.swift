import CryptoKit
import Foundation

/// Google and Slack issue user grants for their registered MCP clients.
/// Only the provider's browser endpoint sees an authorization request.
/// The secret and the PKCE verifier go directly to its token endpoint.
enum PluginOAuth {
    static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func nonce() -> String {
        var random = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &random) }))
    }

    static func signIn(_ account: PluginAccount) async throws -> PluginAccount {
        let state = nonce(), verifier = nonce()
        var params = [
            "response_type": "code",
            "client_id": account.clientID,
            "state": state,
            "redirect_uri": PluginSignIn.redirect,
            "code_challenge_method": "S256",
            "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        ]
        let endpoint: String
        switch account.plugin {
        case .gmail:
            endpoint = "https://accounts.google.com/o/oauth2/v2/auth"
            params["scope"] = "https://www.googleapis.com/auth/gmail.readonly"
            params["access_type"] = "offline"
            params["prompt"] = "consent"
        case .slack:
            endpoint = "https://slack.com/oauth/v2_user/authorize"
            params["scope"] = account.allowsPrivateSlack
                ? "search:read.public,search:read.private,search:read.im,search:read.mpim"
                : "search:read.public"
        default: throw PluginIssue.invalidResponse
        }
        guard let url = URL(string: endpoint + "?" + PluginHTTP.encode(params)) else {
            throw PluginIssue("Check your OAuth client ID.")
        }
        let code = try await PluginSignIn.code(for: url, state: state)
        return try await exchange(account, grant: [
            "grant_type": "authorization_code", "code": code,
            "code_verifier": verifier, "redirect_uri": PluginSignIn.redirect
        ])
    }

    static func refresh(_ account: PluginAccount) async throws -> PluginAccount {
        guard account.method == .browser, !account.refreshToken.isEmpty else { throw PluginIssue.expired }
        return try await exchange(account, grant: [
            "grant_type": "refresh_token", "refresh_token": account.refreshToken
        ])
    }

    private static func exchange(_ account: PluginAccount, grant: [String: String]) async throws -> PluginAccount {
        let endpoint: URL
        switch account.plugin {
        case .gmail: endpoint = URL(string: "https://oauth2.googleapis.com/token")!
        case .slack: endpoint = URL(string: "https://slack.com/api/oauth.v2.user.access")!
        default: throw PluginIssue.invalidResponse
        }
        var params = grant
        params["client_id"] = account.clientID
        params["client_secret"] = account.clientSecret
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(PluginHTTP.encode(params).utf8)
        let response = try await PluginHTTP.send(request)
        guard let payload = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              payload["ok"] as? Bool != false, payload["error"] == nil,
              let token = payload["access_token"] as? String else {
            throw PluginIssue("Couldn’t sign in. Check the client ID, client secret, redirect URL and read permissions.")
        }
        try LocalCredentials.validate(token)
        var result = account
        result.token = token
        if let refresh = payload["refresh_token"] as? String, !refresh.isEmpty { result.refreshToken = refresh }
        result.expiresAt = (payload["expires_in"] as? NSNumber).map { Date().addingTimeInterval($0.doubleValue) }
        return result
    }
}
