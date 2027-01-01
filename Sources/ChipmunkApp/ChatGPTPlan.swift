import ChipmunkCore
import CryptoKit
import Foundation
import Security

/// Native, public-client sign-in. Only the opaque host and issued client
/// identifiers survive quit. ID, refresh and access tokens stay in memory.
struct ChatGPTPlan: Sendable {
    static let hostKey = "chatGPT.host.v1"
    static let clientKey = "chatGPT.client.v1"
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let dynamic = "dynamic_agent_client"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    let clientID: String
    let identity: String
    let display: String
    let access: String
    let refresh: String
    let expiry: Date

    static func authorization(host: String, existing: String?, state: String, nonce: String, verifier: String) throws -> URL {
        var fields = ["response_type": "code", "client_id": existing ?? dynamic, "ext_agent_host_id": host,
                      "redirect_uri": PluginSignIn.redirect, "state": state, "nonce": nonce, "scope": scope,
                      "code_challenge_method": "S256", "resource": resource,
                      "code_challenge": PluginOAuth.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))]
        if existing == nil { fields["agent_name_hint"] = "Chipmunk" }
        guard let url = URL(string: issuer + "/api/accounts/authorize?" + PluginHTTP.encode(fields)) else {
            throw CloudIssue.identity
        }
        return url
    }

    @MainActor static func signIn(preferences: UserDefaults) async throws -> Self {
        let host = preferences.string(forKey: hostKey) ?? ("urn:uuid:" + UUID().uuidString.lowercased())
        preferences.set(host, forKey: hostKey)
        let existing = preferences.string(forKey: clientKey)
        let state = PluginOAuth.nonce(), nonce = PluginOAuth.nonce(), verifier = PluginOAuth.nonce()
        let url = try authorization(host: host, existing: existing, state: state, nonce: nonce, verifier: verifier)
        let grant = try await PluginSignIn.grant(for: url, state: state)
        try Task.checkCancellation()
        guard let client = grant.clientID ?? existing, client != dynamic, !client.isEmpty,
              validClientID(client), existing == nil || existing?.utf8.elementsEqual(client.utf8)==true
        else { throw CloudIssue.identity }
        let data = try await post("token", ["client_id": client, "grant_type": "authorization_code",
                            "code": grant.code, "code_verifier": verifier, "redirect_uri": PluginSignIn.redirect,
                            "resource": resource])
        let set = try JSONDecoder().decode(TokenSet.self, from: data)
        guard let token = set.id_token else { throw CloudIssue.identity }
        let response = try await PluginHTTP.send(URLRequest(url: URL(string: issuer + "/.well-known/jwks.json")!))
        let identity = try PlanIdentity.verify(token, keys: response.data, client: client, nonce: nonce)
        let verified = try from(set, client: client, identity: identity.sub, display: identity.email ?? "ChatGPT", prior: nil)
        // A callback is not a registered working client. Persist the opaque
        // identifier only after exchange, verified identity and granted
        // permissions all succeed, and never overwrite another sign-in.
        try Task.checkCancellation()
        try commitVerifiedRegistration(verified, preferences: preferences, host: host, previous: existing)
        return verified
    }

    static func validClientID(_ client: String) -> Bool {
        (1...256).contains(client.utf8.count) && client != dynamic && client.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 0x5f || $0 == 0x2d
        }
    }

    private static func exactClient(_ lhs:String?,_ rhs:String?)->Bool {
        switch(lhs,rhs) {
        case(.none,.none):return true
        case let(.some(a),.some(b)):return a.utf8.elementsEqual(b.utf8)
        default:return false
        }
    }

    @MainActor static func commitVerifiedRegistration(_ verified: Self, preferences: UserDefaults,
                                                      host: String, previous: String?) throws {
        guard validClientID(verified.clientID), preferences.string(forKey: hostKey)?.utf8.elementsEqual(host.utf8)==true,
              exactClient(preferences.string(forKey: clientKey), previous),
              previous == nil || previous?.utf8.elementsEqual(verified.clientID.utf8)==true else { throw CloudIssue.identity }
        preferences.set(verified.clientID, forKey: clientKey)
    }

    private struct TokenSet: Decodable {
        let id_token: String?
        let access_token: String
        let refresh_token: String?
        let expires_in: Int
        let scope: String?
        let token_type: String?
    }

    private static func from(_ set: TokenSet, client: String, identity: String, display: String, prior: Self?) throws -> Self {
        guard let refresh = set.refresh_token ?? prior?.refresh, !refresh.isEmpty, !set.access_token.isEmpty,
              set.expires_in > 0, set.token_type?.lowercased() == "bearer",
              (prior != nil && set.scope == nil) || hasPlanPermission(set.scope) else { throw CloudIssue.identity }
        return Self(clientID: client, identity: identity, display: display, access: set.access_token, refresh: refresh,
                    expiry: Date().addingTimeInterval(TimeInterval(set.expires_in)))
    }

    static func hasPlanPermission(_ scope: String?) -> Bool {
        let entries = Set((scope ?? "").split(separator: " "))
        return entries.contains("chatgpt.tokens.use.direct") && entries.contains("resource.invoke")
    }

    func renew() async throws -> Self {
        let data = try await Self.post("token", ["client_id": clientID, "grant_type": "refresh_token",
                                                 "refresh_token": refresh, "resource": Self.resource])
        let tokens = try JSONDecoder().decode(TokenSet.self, from: data)
        return try Self.from(tokens, client: clientID, identity: identity, display: display, prior: self)
    }

    func revoke() async throws {
        _ = try await Self.post("revoke", ["client_id": clientID, "token_type_hint": "refresh_token", "token": refresh])
    }

    private static func post(_ name: String, _ fields: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: issuer + "/api/accounts/oauth/" + name)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(PluginHTTP.encode(fields).utf8)
        return try await PluginHTTP.send(request).data
    }
}

struct PlanIdentity: Decodable {
    let sub: String
    let email: String?
    let iss: String
    let aud: [String]
    let azp: String?
    let exp: Double
    let iat: Double
    let nbf: Double?
    let nonce: String

    init(from decoder: Decoder) throws {
        enum Key: CodingKey { case sub, email, iss, aud, azp, exp, iat, nbf, nonce }
        let values = try decoder.container(keyedBy: Key.self)
        sub = try values.decode(String.self, forKey: .sub)
        email = try values.decodeIfPresent(String.self, forKey: .email)
        iss = try values.decode(String.self, forKey: .iss)
        if let one = try? values.decode(String.self, forKey: .aud) { aud = [one] }
        else { aud = try values.decode([String].self, forKey: .aud) }
        azp = try values.decodeIfPresent(String.self, forKey: .azp)
        exp = try values.decode(Double.self, forKey: .exp)
        iat = try values.decode(Double.self, forKey: .iat)
        nbf = try values.decodeIfPresent(Double.self, forKey: .nbf)
        nonce = try values.decode(String.self, forKey: .nonce)
    }

    private struct Header: Decodable { let alg: String; let kid: String; let crit: [String]? }
    private struct JWKS: Decodable {
        struct Key: Decodable { let kid: String; let alg: String?; let use: String?; let kty: String; let n: String?; let e: String? }
        let keys: [Key]
    }

    static func verify(_ token: String, keys: Data, client: String, nonce: String, now: Date = Date()) throws -> Self {
        let parts = token.components(separatedBy: ".")
        let decoder = JSONDecoder()
        guard parts.count == 3, token.utf8.count < 65536, !nonce.isEmpty,
              let header = try? decoder.decode(Header.self, from: decode(parts[0])),
              header.alg == "RS256", header.crit == nil, !header.kid.isEmpty,
              let jwks = try? decoder.decode(JWKS.self, from: keys) else { throw CloudIssue.identity }
        let matches = jwks.keys.filter { $0.kid == header.kid }
        guard matches.count == 1, let jwk = matches.first, jwk.kty == "RSA",
              jwk.use == nil || jwk.use == "sig", jwk.alg == nil || jwk.alg == "RS256",
              let n = jwk.n, let e = jwk.e else { throw CloudIssue.identity }
        let pkcs1 = try tagged(0x30, integer(decode(n)) + integer(decode(e)))
        let attrs = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        let input = Data((parts[0] + "." + parts[1]).utf8)
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attrs, nil), SecKeyGetBlockSize(key) >= 256,
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, input as CFData,
                                    try decode(parts[2]) as CFData, nil),
              let claims = try? decoder.decode(Self.self, from: decode(parts[1])),
              claims.valid(client: client, nonce: nonce, now: now.timeIntervalSince1970) else { throw CloudIssue.identity }
        return claims
    }

    func valid(client: String, nonce: String, now: Double) -> Bool {
        iss == ChatGPTPlan.issuer && !sub.isEmpty && aud.contains(client) && self.nonce == nonce &&
        (azp == client || (azp == nil && aud.count == 1)) && exp > now && iat <= now + 60 && (nbf ?? 0) <= now
    }

    private static func decode(_ value: String) throws -> Data {
        let text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4)),
              !data.isEmpty else { throw CloudIssue.identity }
        return data
    }

    // Adapt published JWK components to the public key format SecKey imports.
    private static func integer(_ bytes: Data) throws -> Data {
        try tagged(0x02, bytes[0] & 0x80 == 0 ? bytes : Data([0]) + bytes)
    }
    private static func tagged(_ tag: UInt8, _ data: Data) throws -> Data {
        guard data.count <= 4096 else { throw CloudIssue.identity }
        if data.count < 128 { return Data([tag, UInt8(data.count)]) + data }
        if data.count < 256 { return Data([tag, 0x81, UInt8(data.count)]) + data }
        return Data([tag, 0x82, UInt8(data.count >> 8), UInt8(data.count & 255)]) + data
    }
}
