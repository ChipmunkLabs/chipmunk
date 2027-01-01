import Foundation
import CryptoKit

/// Non-executable append position returned only after the frame has been
/// written and synchronized. A stale cursor can never advance a journal.
public struct StreamingDraftCursor: Equatable, Sendable {
    public let nextOrdinal: UInt64
    public let utf8Count: Int
    init(nextOrdinal: UInt64, utf8Count: Int) {
        self.nextOrdinal = nextOrdinal
        self.utf8Count = utf8Count
    }
}

/// A bounded, forward-only log. Each frame is a deterministic big-endian
/// length, sequence number and kind, followed by payload and chained digest.
/// A valid but physically incomplete final frame is distinguishable from a
/// fully present corrupt frame. No framing bytes become reply text.
enum StreamingDraftFrames {
    static let magic = Data("CHIPMUNK-STREAMING-DRAFT-V3\n".utf8)
    static let maximumFrameBytes = 256 * 1024
    static let maximumFileBytes = 64 * 1024 * 1024
    static let maximumTextBytes = 32 * 1024 * 1024
    static let maximumFrames: UInt64 = 300_000
    static let framePrefixBytes = 4 + 8 + 1
    static let digestBytes = 32
    static var initialDigest: Data { Data(SHA256.hash(data: magic)) }

    enum Failure: Error, LocalizedError {
        case malformed, limit, staleCursor, unsafeFile
        var errorDescription: String? {
            switch self {
            case .malformed: return "The reply checkpoint has invalid or corrupted framing."
            case .limit: return "The reply checkpoint exceeds its bounded local storage limit."
            case .staleCursor: return "The reply checkpoint has changed since the last saved frame."
            case .unsafeFile: return "The reply checkpoint is not a safe regular file."
            }
        }
    }

    enum Kind: UInt8 { case header = 1, delta = 2, receipt = 3 }
    struct Header: Codable {
        let anchor: StreamingDraftAnchor
        let messageID: UUID
        let receipt: InferenceReceipt?
    }
    struct Receipt: Codable { let value: InferenceReceipt? }
    struct Encoded {
        var bytes: Data
        var digest: Data
        var cursor: StreamingDraftCursor
    }
    struct Decoded {
        let header: Header
        let content: String
        let receipt: InferenceReceipt?
        let cursor: StreamingDraftCursor
        let digest: Data
        let validFileBytes: Int
        let tornTail: Bool
    }

    private static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// Header frame is mandatory and has no prior generation content.
    static func begin(_ header: Header) throws -> Encoded {
        let frame = try encode(kind: .header, payload: json(header), ordinal: 0, previous: initialDigest)
        var bytes = magic
        bytes.append(frame.bytes)
        return Encoded(bytes: bytes, digest: frame.digest, cursor: .init(nextOrdinal: 1, utf8Count: 0))
    }

    /// Encode only the newly received UTF-8 bytes (and optional changed
    /// display receipt); no prior reply or transcript is copied into frames.
    static func append(delta: String, receipt: InferenceReceipt?, previousReceipt: InferenceReceipt?,
                       cursor: StreamingDraftCursor, previousDigest: Data) throws -> Encoded {
        var frames = Data(), digest = previousDigest, ordinal = cursor.nextOrdinal
        let text = Data(delta.utf8)
        guard cursor.utf8Count >= 0, cursor.utf8Count <= maximumTextBytes,
              text.count <= maximumTextBytes - cursor.utf8Count else { throw Failure.limit }
        var start = 0
        while start < text.count {
            var end = min(start + maximumFrameBytes, text.count)
            // Chunk only at scalar boundaries; each independent delta frame
            // remains valid UTF-8 even for long CJK/emoji responses.
            while end < text.count && text[end] & 0xC0 == 0x80 { end -= 1 }
            guard end > start else { throw Failure.malformed }
            let frame = try encode(kind: .delta, payload: text.subdata(in: start..<end), ordinal: ordinal, previous: digest)
            frames.append(frame.bytes)
            digest = frame.digest; ordinal += 1; start = end
        }
        if receipt != previousReceipt {
            let frame = try encode(kind: .receipt, payload: json(Receipt(value: receipt)), ordinal: ordinal, previous: digest)
            frames.append(frame.bytes)
            digest = frame.digest; ordinal += 1
        }
        return Encoded(bytes: frames, digest: digest,
                       cursor: .init(nextOrdinal: ordinal, utf8Count: cursor.utf8Count + text.count))
    }

    private static func encode(kind: Kind, payload: Data, ordinal: UInt64, previous: Data) throws -> (bytes: Data, digest: Data) {
        guard payload.count <= maximumFrameBytes, ordinal < maximumFrames, previous.count == digestBytes else { throw Failure.limit }
        var frame = Data()
        var length = UInt32(payload.count).bigEndian
        var sequence = ordinal.bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &sequence) { frame.append(contentsOf: $0) }
        frame.append(kind.rawValue)
        frame.append(payload)
        var hash = SHA256()
        hash.update(data: previous)
        hash.update(data: frame)
        let digest = Data(hash.finalize())
        frame.append(digest)
        return (frame, digest)
    }

    static func decode(_ data: Data) throws -> Decoded {
        guard data.count <= maximumFileBytes, data.starts(with: magic) else { throw Failure.malformed }
        var offset = magic.count, ordinal: UInt64 = 0, digest = initialDigest
        var header: Header?, receipt: InferenceReceipt?, text = Data(), tornTail = false
        let decoder = JSONDecoder()
        while offset < data.count {
            guard ordinal < maximumFrames else { throw Failure.limit }
            if data.count - offset < framePrefixBytes { tornTail = true; break }
            let length = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            let sequence = data[(offset + 4)..<(offset + 12)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard length <= maximumFrameBytes, sequence == ordinal,
                  let kind = Kind(rawValue: data[offset + 12]) else { throw Failure.malformed }
            let frameLength = framePrefixBytes + length + digestBytes
            if data.count - offset < frameLength { tornTail = true; break }
            let payloadStart = offset + framePrefixBytes, payloadEnd = payloadStart + length
            let payload = data.subdata(in: payloadStart..<payloadEnd)
            let expected = data.subdata(in: payloadEnd..<(payloadEnd + digestBytes))
            var hash = SHA256()
            hash.update(data: digest)
            hash.update(data: data.subdata(in: offset..<payloadEnd))
            let actual = Data(hash.finalize())
            guard actual == expected else { throw Failure.malformed }
            switch kind {
            case .header:
                guard ordinal == 0, header == nil else { throw Failure.malformed }
                header = try decoder.decode(Header.self, from: payload)
                receipt = header?.receipt
            case .delta:
                guard header != nil, !payload.isEmpty, String(data: payload, encoding: .utf8) != nil,
                      payload.count <= maximumTextBytes - text.count else { throw Failure.malformed }
                text.append(payload)
            case .receipt:
                guard header != nil else { throw Failure.malformed }
                receipt = try decoder.decode(Receipt.self, from: payload).value
            }
            digest = actual; ordinal += 1; offset += frameLength
        }
        // A torn/invalid first frame has no exact anchor to recover.
        guard let header, let content = String(data: text, encoding: .utf8) else { throw Failure.malformed }
        return Decoded(header: header, content: content, receipt: receipt,
                       cursor: .init(nextOrdinal: ordinal, utf8Count: text.count), digest: digest,
                       validFileBytes: offset, tornTail: tornTail)
    }
}
