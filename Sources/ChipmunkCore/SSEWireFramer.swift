import Foundation

/// Bounded SSE data-field assembly shared by local and reviewed cloud
/// transports. The payload is not interpreted until a full framed event.
/// SSE permits LF, CRLF and CR; comments and non-data fields are inert.
public struct SSEDataEventFramer: Sendable {
    public enum Issue: Error, Sendable { case tooLarge }
    private var fields: [String] = []
    private var bytes = 0
    private var firstLine = true
    public let maximumEventBytes: Int
    public init(maximumEventBytes: Int) { self.maximumEventBytes = maximumEventBytes }

    public mutating func feed(_ raw: String) throws -> String? {
        var line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if firstLine {
            firstLine = false
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        }
        if line.isEmpty { return finish() }
        guard line == "data" || line.hasPrefix("data:") else { return nil }
        var value = line == "data" ? "" : String(line.dropFirst(5))
        if value.hasPrefix(" ") { value.removeFirst() }
        guard maximumEventBytes > 0, value.utf8.count < maximumEventBytes,
              bytes <= maximumEventBytes - value.utf8.count - 1 else { throw Issue.tooLarge }
        bytes += value.utf8.count + 1
        fields.append(value)
        return nil
    }
    public mutating func finish() -> String? {
        guard !fields.isEmpty else { return nil }
        defer { fields.removeAll(keepingCapacity: true); bytes = 0 }
        return "data:" + fields.joined(separator: "\n")
    }
    mutating func discard() { fields.removeAll(keepingCapacity: true); bytes = 0 }
}

/// The byte framer never decodes partial UTF8. CR ends a line immediately;
/// the optional following LF is consumed once, including across chunks.
/// A non-line-terminated trailing fragment is malformed, never a finish.
public struct SSEWireFramer: Sendable {
    public enum Output: Equatable, Sendable { case event(String), malformed }
    public enum Issue: Error, Sendable { case tooLarge }
    private let maximumLineBytes: Int
    private let maximumStreamBytes: Int
    private var assembler: SSEDataEventFramer
    private var line = Data()
    private var total = 0
    private var skipLF = false
    public init(maximumLineBytes: Int, maximumEventBytes: Int, maximumStreamBytes: Int) {
        self.maximumLineBytes = maximumLineBytes; self.maximumStreamBytes = maximumStreamBytes
        assembler = SSEDataEventFramer(maximumEventBytes: maximumEventBytes)
    }
    public mutating func feed(_ byte: UInt8) throws -> Output? {
        guard total < maximumStreamBytes else { throw Issue.tooLarge }
        total += 1
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        if byte == 13 || byte == 10 {
            skipLF = byte == 13
            defer { line.removeAll(keepingCapacity: true) }
            guard let text = String(data: line, encoding: .utf8) else {
                assembler.discard()
                return .malformed
            }
            do { return try assembler.feed(text).map(Output.event) }
            catch { throw Issue.tooLarge }
        }
        guard line.count < maximumLineBytes else { throw Issue.tooLarge }
        line.append(byte)
        return nil
    }
    public mutating func finish() -> Output? {
        guard line.isEmpty else {
            line.removeAll(keepingCapacity: true); assembler.discard()
            return .malformed
        }
        // A line-terminated final record may be dispatched; completion
        // still requires the typed provider-specific terminal marker.
        return assembler.finish().map(Output.event)
    }
}
