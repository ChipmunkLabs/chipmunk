import Foundation
import CryptoKit

enum SyncCodec {
    static let maxRequest = 1024 * 1024
    static let maxReply = 3 * 1024 * 1024
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func fingerprint<T: Encodable>(_ value: T) throws -> String {
        let data = try encode(value)
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    static func request(_ incoming: Data) throws -> SyncRequest {
        guard incoming.count <= maxRequest else { throw SyncProblem.large }
        guard let req = try? JSONDecoder().decode(SyncRequest.self, from: incoming),
              (req.ref?.id.utf8.count ?? 0) <= 256, (req.since?.utf8.count ?? 0) <= 128,
              (req.cursor?.utf8.count ?? 0) <= 256, (req.query?.utf8.count ?? 0) <= 512 else { throw SyncProblem.invalid }
        return req
    }

    static func response(_ incoming: Data, for request: SyncRequest) throws -> SyncResponse {
        guard incoming.count <= maxReply else { throw SyncProblem.large }
        guard let reply = try? JSONDecoder().decode(SyncResponse.self, from: incoming),
              reply.id == request.id else { throw SyncProblem.invalid }
        guard reply.version == SyncRequest.current else { throw SyncProblem.incompatible }
        if let claimed = reply.notDispatched {
            guard request.outboxProofV2 == true, request.operation == .perform,
                  request.command?.id == claimed, let problem = reply.problem,
                  SyncVerifiedNonDispatch.eligible(problem), reply.receipt == nil,
                  reply.catalog == nil, reply.document == nil, reply.matches == nil,
                  reply.next == nil, !reply.unchanged else { throw SyncProblem.invalid }
            throw SyncVerifiedNonDispatch(commandID: claimed, problem: problem)
        }
        if let problem = reply.problem { throw problem }
        return reply
    }
}
