import CryptoKit
import Foundation
import Network
import ChipmunkCore

/// One length-delimited, authenticated request and response per loopback
/// connection. No HTTP handler, URL parameters, discovery or LAN listener.
enum MacWire {
    static let limit = 2 * 1024 * 1024
    static let requestLimit = 384 * 1024
    static let promptLimit = 16 * 1024

    enum Issue: String, Error, LocalizedError, Codable {
        case offline, denied, invalid, busy, stale, unavailable, large, unsaved
        var errorDescription: String? {
            switch self {
            case .offline: return "Can’t reach the host. Check that the Mac is awake and the tunnel is open."
            case .denied: return "Access ended or the pairing code is invalid. Get a new code from the host."
            case .invalid: return "The response didn’t match this request. Check the Chipmunk version on both Macs."
            case .busy: return "The host is busy. Wait for it to finish, then try again."
            case .stale: return "The host changed. Review the latest version before trying again."
            case .unavailable: return "The host’s chat, model or artifact is unavailable. Check the host before retrying."
            case .large: return "This item exceeds the size limit for Mac Link."
            case .unsaved: return "The host couldn’t save the change. Check available storage and try again."
            }
        }
    }

    struct Request: Codable {
        enum Action: String, Codable {
            case pair = "/api/v1/pair", read = "/api/v1/read", write = "/api/v1/write"
            case leave = "/api/v1/leave", pause = "/api/v1/plugins/pause"
            case decide = "/api/v1/edits/decision"
        }
        var id = UUID()
        var action: Action
        var name: String?
        var cursor = 0
        var expected: Int?
        var change: UUID?
        var text: String?
        var plugin: WorkspacePlugin?
        var approve: Bool?
    }

    struct EditOffer: Codable, Identifiable, Equatable {
        let id: UUID
        let project: String
        let filename: String
        let patch: String
        let expires: Date
    }

    struct EditOutcome: Codable, Identifiable, Equatable {
        enum Status: String, Codable {
            case applied = "Edit applied and verified on the host."
            case declined = "Edit declined. The file was left alone."
            case closed = "The host closed this review."
            case expired = "This review expired."
            case inspect = "The host couldn’t confirm the edit. Check Code on the host before retrying."
        }
        let id: UUID
        let status: Status
    }

    struct Snapshot: Codable {
        enum Kind: String, Codable { case chat, artifact }
        let kind: Kind
        let title: String
        let host: String
        let model: String
        let writable: Bool
        let revision: Int
        var canWrite = true
        var messages: [ChatMessage] = []
        var more = false
        var streaming: String?
        var document: String?
        var plugins: [WorkspacePlugin]?
        var edit: EditOffer?
        var outcome: EditOutcome?
    }

    struct Reply: Codable {
        let id: UUID
        var error: Issue?
        var sessionKey: Data?
        var snapshot: Snapshot?
        var acknowledged: UUID?
    }

    /// Only the one-time invitation or a fresh per-device secret can open
    /// these frames. The random session key also acts as its own capability.
    /// Header binds the direction and the non-secret connection identifier.
    struct Packet {
        private static let magic = "Chipmunk/MacLink/1"
        let recipient: String
        let box: Data

        init(_ data: Data) throws {
            guard let split = data.firstIndex(of: 10), split - data.startIndex <= 36,
                  let label = String(data: data[..<split], encoding: .ascii),
                  label == "invite" || UUID(uuidString: label) != nil else { throw Issue.invalid }
            recipient = label
            box = Data(data.dropFirst(split - data.startIndex + 1))
        }

        static func seal<T: Encodable>(_ value: T, recipient: String, key: SymmetricKey, reply: Bool) throws -> Data {
            let data = try JSONEncoder().encode(value)
            let auth = Data("\(magic)/\(reply ? "reply" : "request")/\(recipient)".utf8)
            guard let sealed = try AES.GCM.seal(data, using: key, authenticating: auth).combined else {
                throw Issue.invalid
            }
            return Data((recipient + "\n").utf8) + sealed
        }

        func open<T: Decodable>(_ type: T.Type, key: SymmetricKey, reply: Bool) throws -> T {
            let auth = Data("\(Self.magic)/\(reply ? "reply" : "request")/\(recipient)".utf8)
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: auth)
            return try JSONDecoder().decode(type, from: data)
        }
    }

    static func code(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { raw in
            raw.enumerated().map { index, byte in
                (index > 0 && index % 2 == 0 ? "-" : "") + String(format: "%02X", byte)
            }.joined()
        }
    }

    static func key(_ code: String) throws -> SymmetricKey {
        let digits = code.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.utf8.count == 32, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Issue.denied }
        var data = Data()
        var rest = digits[...]
        while !rest.isEmpty {
            guard let value = UInt8(rest.prefix(2), radix: 16) else { throw Issue.denied }
            data.append(value)
            rest = rest.dropFirst(2)
        }
        return SymmetricKey(data: data)
    }

    static func parameters() -> NWParameters {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        return params
    }

    private static func read(_ count: Int, from connection: NWConnection) async throws -> Data {
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            let remaining = count - data.count
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { piece, _, _, error in
                    if error == nil, let piece, !piece.isEmpty { continuation.resume(returning: piece) }
                    else { continuation.resume(throwing: Issue.offline) }
                }
            }
            data.append(chunk)
        }
        return data
    }

    static func readFrame(_ connection: NWConnection, limit: Int) async throws -> Data {
        let header = try await read(4, from: connection)
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard count <= limit else { throw Issue.large }
        guard count > 0 else { throw Issue.denied }
        return try await read(count, from: connection)
    }

    static func writeFrame(_ data: Data, to connection: NWConnection, limit: Int) async throws {
        guard data.count <= limit else { throw Issue.large }
        let frame = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: Issue.offline) }
                else { continuation.resume() }
            })
        }
    }

    static func expire(_ connection: NWConnection) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
    }

    static func exchange(_ message: Request, port: UInt16, recipient: String, key: SymmetricKey) async throws -> Reply {
        guard port > 0, let port = NWEndpoint.Port(rawValue: port) else { throw Issue.offline }
        let data = try Packet.seal(message, recipient: recipient, key: key, reply: false)
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: parameters())
        connection.start(queue: .global(qos: .userInitiated))
        expire(connection)
        defer { connection.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await writeFrame(data, to: connection, limit: requestLimit)
            let packet = try Packet(try await readFrame(connection, limit: limit))
            guard let reply = try? packet.open(Reply.self, key: key, reply: true),
                  reply.id == message.id, message.action == .pair || packet.recipient == recipient else { throw Issue.invalid }
            return reply
        } onCancel: { connection.cancel() }
    }
}
