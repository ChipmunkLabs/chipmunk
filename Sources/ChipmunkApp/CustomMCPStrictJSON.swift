import Foundation

/// A bounded syntax gate before Foundation's semantic JSON parsing.
/// Foundation accepts duplicate object keys; a reviewed action must not
/// silently drop one. Reject duplicate decoded keys (including escaped
/// spellings) at every depth, trailing prose, non-JSON numbers, and BOM.
enum CustomMCPStrictJSON {
    enum Issue: Error { case malformed, oversized }

    static func validateObject(_ data: Data, maxBytes: Int, maxDepth: Int = 20, maxNodes: Int = 16_384) throws {
        guard !data.isEmpty, data.count <= maxBytes else { throw Issue.oversized }
        var parser = Parser(bytes: Array(data), maxDepth: maxDepth, maxNodes: maxNodes)
        try parser.scan()
    }

    private struct Parser {
        let bytes: [UInt8]
        let maxDepth: Int
        let maxNodes: Int
        var offset = 0
        var nodes = 0

        mutating func scan() throws {
            space()
            guard offset < bytes.count, bytes[offset] == 123 else { throw Issue.malformed }
            try object(depth: 0)
            space()
            guard offset == bytes.count else { throw Issue.malformed }
        }

        mutating func value(depth: Int) throws {
            nodes += 1; space()
            guard nodes <= maxNodes, depth <= maxDepth else { throw Issue.oversized }
            guard offset < bytes.count else { throw Issue.malformed }
            switch bytes[offset] {
            case 123: try object(depth: depth)
            case 91: try array(depth: depth)
            case 34: _ = try string()
            case 116: try literal([116, 114, 117, 101])
            case 102: try literal([102, 97, 108, 115, 101])
            case 110: try literal([110, 117, 108, 108])
            case 45, 48...57: try number()
            default: throw Issue.malformed
            }
        }

        mutating func literal(_ literal: [UInt8]) throws {
            for byte in literal { guard take(byte) else { throw Issue.malformed } }
        }

        mutating func number() throws {
            _ = take(45) // optional minus
            if !take(48) {
                guard offset < bytes.count, (49...57).contains(bytes[offset]) else { throw Issue.malformed }
                offset += 1; digits()
            }
            if take(46) {
                guard offset < bytes.count, (48...57).contains(bytes[offset]) else { throw Issue.malformed }
                digits()
            }
            if take(101) || take(69) {
                if !take(43) { _ = take(45) }
                guard offset < bytes.count, (48...57).contains(bytes[offset]) else { throw Issue.malformed }
                digits()
            }
        }
        mutating func digits() {
            while offset < bytes.count, (48...57).contains(bytes[offset]) { offset += 1 }
        }

        mutating func object(depth: Int) throws {
            try consume(123); space()
            if take(125) { return }
            var keys = Set<String>()
            while true {
                let key = try string()
                guard keys.insert(key).inserted else { throw Issue.malformed }
                try consume(58); try value(depth: depth + 1); space()
                if take(125) { return }
                try consume(44)
            }
        }

        mutating func array(depth: Int) throws {
            try consume(91); space()
            if take(93) { return }
            while true {
                try value(depth: depth + 1); space()
                if take(93) { return }
                try consume(44)
            }
        }

        mutating func string() throws -> String {
            space()
            let start = offset
            guard take(34) else { throw Issue.malformed }
            while offset < bytes.count {
                let byte = bytes[offset]; offset += 1
                if byte == 34 {
                    guard let text = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<offset])) else { throw Issue.malformed }
                    return text
                }
                if byte == 92 {
                    guard offset < bytes.count else { throw Issue.malformed }
                    offset += 1
                } else if byte < 32 { throw Issue.malformed }
            }
            throw Issue.malformed
        }

        mutating func space() { while offset < bytes.count, [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            guard offset < bytes.count, bytes[offset] == byte else { return false }
            offset += 1; return true
        }
        mutating func consume(_ byte: UInt8) throws {
            space(); guard take(byte) else { throw Issue.malformed }
        }
    }
}
