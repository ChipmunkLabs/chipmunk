import CryptoKit
import Foundation
import Network

/// One exchange per TCP connection. Even a retried request must answer a
/// new challenge. Only the public keys, random challenges, routing ID and
/// protocol version travel outside the encrypted frames.
enum DeviceLinkWire {
    typealias Identity = Curve25519.KeyAgreement.PrivateKey
    static let limit = 4 * 1024 * 1024
    static let metadataLimit = 2048
    static let defaultPort: UInt16 = 52783
    private static let context = Data("Chipmunk/DeviceLink/1/".utf8)

    struct Hello: Codable {
        let version: Int
        let identity: Data
        let nonce: Data
        init(_ key: Identity) {
            version = 1
            identity = key.publicKey.rawRepresentation
            nonce = randomKey()
        }
    }

    struct ClientHello: Codable {
        let device: Hello
        let id: UUID
        let pairing: Bool
    }

    struct Offer: Codable {
        let name: String
        let peer: DeviceLinkPeer
    }

    enum Step: UInt8 {
        case name, ready, decision, confirm, paired, request, reply
    }

    enum Command: UInt8 {
        case exchange, leave
    }

    struct Channel {
        private let key: SymmetricKey
        let verification: String

        /// Authenticate the exact bytes of both introductions. The invitation
        /// is a high-entropy, out-of-band secret used only during enrollment.
        init(local: Identity, remote: Hello, server: Data, client: Data, invitation: Data?) throws {
            guard remote.version == 1, remote.identity.count == 32, remote.nonce.count == 32,
                  let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remote.identity),
                  let agreement = try? local.sharedSecretFromKeyAgreement(with: publicKey) else {
                throw DeviceLinkError.invalid
            }
            let transcript = Data(SHA256.hash(data: server)) + Data(SHA256.hash(data: client))
            let salt = (invitation ?? Data()) + transcript
            key = agreement.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                   sharedInfo: context + Data("frames".utf8), outputByteCount: 32)
            let match = agreement.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                         sharedInfo: context + Data("match".utf8), outputByteCount: 6)
            verification = match.withUnsafeBytes { format(Data($0)) }
        }

        func seal(_ data: Data, step: Step) throws -> Data {
            guard let box = try AES.GCM.seal(data, using: key, authenticating: context + [step.rawValue]).combined
            else { throw DeviceLinkError.invalid }
            return box
        }

        func open(_ data: Data, step: Step) throws -> Data {
            guard let box = try? AES.GCM.SealedBox(combined: data),
                  let bytes = try? AES.GCM.open(box, using: key, authenticating: context + [step.rawValue])
            else { throw DeviceLinkError.invalid }
            return bytes
        }

        func send(_ payload: Data = Data(), step: Step, on connection: DeviceLinkConnection) async throws {
            try await write(seal(payload, step: step), to: connection)
        }

        func receive(_ step: Step, on connection: DeviceLinkConnection) async throws -> Data {
            let maxSize = step == .request || step == .reply ? limit + 1 : metadataLimit
            let sealed = try await read(from: connection, maximum: maxSize + 28)
            return try open(sealed, step: step)
        }
    }

    static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func fingerprint(_ identity: Data) -> String {
        format(Data(SHA256.hash(data: identity).prefix(12)))
    }

    static func format(_ data: Data) -> String {
        data.enumerated().map { index, byte in
            (index > 0 && index % 2 == 0 ? "-" : "") + String(format: "%02X", byte)
        }.joined()
    }

    static func invitationKey(_ input: String) throws -> Data {
        let digits = input.utf8.filter { ![9, 10, 13, 32, 45].contains($0) }
        guard digits.count == 32 else { throw DeviceLinkError.denied }
        var key = Data()
        for start in stride(from: 0, to: 32, by: 2) {
            let group = String(decoding: digits[start...start + 1], as: UTF8.self)
            guard group.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let byte = UInt8(group, radix: 16) else { throw DeviceLinkError.denied }
            key.append(byte)
        }
        return key
    }

    static func label(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40, name.utf8.count <= 160,
              name.allSatisfy({ $0.isLetter || $0.isNumber || " -_.‘’'".contains($0) })
        else { throw DeviceLinkError.invalid }
        return name
    }

    /// No DNS lookup, service discovery or public address. Support literal
    /// RFC 1918 and CGNAT addresses for user-managed private tunnel endpoints.
    static func address(_ text: String) throws -> IPv4Address {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ip = IPv4Address(input), ip.rawValue.map({ String($0) }).joined(separator: ".") == input
        else { throw DeviceLinkError.invalid }
        let bytes = ip.rawValue
        guard bytes == IPv4Address.loopback.rawValue || bytes[0] == 10 ||
                (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
                (bytes[0] == 192 && bytes[1] == 168) ||
                (bytes[0] == 100 && (64...127).contains(bytes[1])) else { throw DeviceLinkError.invalid }
        return ip
    }

    static func parameters(loopback: Bool) -> NWParameters {
        let parameters = NWParameters.tcp
        if loopback { parameters.requiredInterfaceType = .loopback }
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        return parameters
    }

    static func timeout(_ connection: DeviceLinkConnection, seconds: Int = 15) -> DeviceLinkCallbackBridge.Deadline {
        connection.bridge.deadline(after: .seconds(seconds))
    }

    static func write(_ bytes: Data, to connection: DeviceLinkConnection) async throws {
        try Task.checkCancellation()
        guard bytes.count <= limit + 29 else { throw DeviceLinkError.large }
        let frame = withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes
        let _: Void = try await connection.bridge.wait { finish in
            connection.raw.send(content: frame, completion: .contentProcessed { error in
                finish(error == nil ? .success(()) : .failure(DeviceLinkError.offline))
            })
        }
    }

    static func read(from connection: DeviceLinkConnection, maximum: Int = metadataLimit) async throws -> Data {
        let header = try await readExactly(4, from: connection)
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard count <= maximum else { throw DeviceLinkError.large }
        guard count > 0 else { throw DeviceLinkError.invalid }
        return try await readExactly(count, from: connection)
    }

    private static func readExactly(_ count: Int, from connection: DeviceLinkConnection) async throws -> Data {
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            let remaining = count - data.count
            let piece: Data = try await connection.bridge.wait { finish in
                connection.raw.receive(minimumIncompleteLength: 1, maximumLength: remaining) { chunk, _, _, error in
                    guard error == nil, let chunk, !chunk.isEmpty else {
                        finish(.failure(DeviceLinkError.offline)); return
                    }
                    finish(.success(chunk))
                }
            }
            data.append(piece)
        }
        return data
    }
}
