import Foundation

/// Bounded JSON value decoder for untrusted model tool proposals. Foundation
/// decoders may collapse duplicate object keys or accept mathematically
/// integral decimals as Int. Preserve exact numeric syntax and reject key
/// duplicates at every depth before any semantic action is constructed.
indirect enum CodingStrictJSON {
    case object([String: Self])
    case array([Self])
    case string(String)
    case number(String)
    case boolean(Bool)
    case null

    var object: [String: Self]? { if case .object(let value) = self { return value }; return nil }
    var array: [Self]? { if case .array(let value) = self { return value }; return nil }
    var string: String? { if case .string(let value) = self { return value }; return nil }
    var integer: Int? {
        guard case .number(let raw) = self, !raw.contains("."), !raw.contains("e"), !raw.contains("E") else { return nil }
        return Int(raw)
    }
    var integers: [Int]? {
        guard let array, array.allSatisfy({ $0.integer != nil }) else { return nil }
        return array.compactMap(\.integer)
    }

    static func decode(_ data: Data, maxBytes: Int = 256 * 1024, maxDepth: Int = 12, maxValues: Int = 4096) throws -> Self {
        guard !data.isEmpty, data.count <= maxBytes, (1...32).contains(maxDepth), (1...16_384).contains(maxValues) else { throw invalid }
        var parser = Parser(bytes: Array(data), maxDepth: maxDepth, remaining: maxValues)
        let result = try parser.value(depth: 0)
        parser.whitespace()
        guard parser.position == parser.bytes.count else { throw invalid }
        return result
    }

    private static var invalid: ProjectProblem {
        ProjectProblem("The model returned malformed, ambiguous or unbounded JSON. No proposal or tool action was accepted.")
    }

    private struct Parser {
        let bytes: [UInt8]
        let maxDepth: Int
        var remaining: Int
        var position = 0
        var current: UInt8? { position < bytes.count ? bytes[position] : nil }

        mutating func whitespace() {
            while let current, current == 32 || current == 9 || current == 13 || current == 10 { position += 1 }
        }
        mutating func take(_ expected: UInt8) -> Bool {
            whitespace()
            guard current == expected else { return false }
            position += 1
            return true
        }

        mutating func value(depth: Int) throws -> CodingStrictJSON {
            whitespace()
            guard depth <= maxDepth, remaining > 0, let current else { throw invalid }
            remaining -= 1
            switch current {
            case 123: // {
                position += 1
                var object: [String: CodingStrictJSON] = [:]
                if take(125) { return .object(object) }
                repeat {
                    whitespace()
                    let key = try stringToken()
                    guard object[key] == nil, take(58) else { throw invalid }
                    object[key] = try value(depth: depth + 1)
                    if take(125) { return .object(object) }
                    guard take(44) else { throw invalid }
                } while true
            case 91: // [
                position += 1
                var array: [CodingStrictJSON] = []
                if take(93) { return .array(array) }
                repeat {
                    array.append(try value(depth: depth + 1))
                    if take(93) { return .array(array) }
                    guard take(44) else { throw invalid }
                } while true
            case 34: return .string(try stringToken())
            case 45, 48...57: return .number(try numberToken())
            case 116: try literal([116,114,117,101]); return .boolean(true)
            case 102: try literal([102,97,108,115,101]); return .boolean(false)
            case 110: try literal([110,117,108,108]); return .null
            default: throw invalid
            }
        }

        mutating func literal(_ value: [UInt8]) throws {
            guard position + value.count <= bytes.count,
                  bytes[position..<(position + value.count)].elementsEqual(value) else { throw invalid }
            position += value.count
        }

        mutating func stringToken() throws -> String {
            guard current == 34 else { throw invalid }
            let start = position
            position += 1
            while let byte = current {
                if byte == 34 {
                    position += 1
                    guard let decoded = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<position])) else { throw invalid }
                    return decoded
                }
                if byte < 32 { throw invalid }
                position += 1
                if byte == 92 {
                    guard let escaped = current, [34,47,92,98,102,110,114,116,117].contains(escaped) else { throw invalid }
                    position += 1
                    if escaped == 117 {
                        guard position + 4 <= bytes.count,
                              bytes[position..<(position + 4)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw invalid }
                        position += 4
                    }
                }
            }
            throw invalid
        }

        mutating func numberToken() throws -> String {
            let start = position
            if current == 45 { position += 1 }
            guard let digit = current, (48...57).contains(digit) else { throw invalid }
            if digit == 48 { position += 1 }
            else { consumeDigits() }
            if current == 46 {
                position += 1
                guard let digit = current, (48...57).contains(digit) else { throw invalid }
                consumeDigits()
            }
            if current == 101 || current == 69 {
                position += 1
                if current == 43 || current == 45 { position += 1 }
                guard let digit = current, (48...57).contains(digit) else { throw invalid }
                consumeDigits()
            }
            guard position - start <= 128 else { throw invalid }
            return String(decoding: bytes[start..<position], as: UTF8.self)
        }

        mutating func consumeDigits() {
            while let current, (48...57).contains(current) { position += 1 }
        }
    }
}

extension CodingStrictJSON {
    /// Complete-file model replacement format: exactly one genuine integer
    /// file number and one text value per reviewed file. Unknown/duplicate
    /// keys, duplicate IDs, unsafe text and excess aggregate bytes fail closed.
    static func completeReplacements(_ payload: Data, expectedCount: Int, maxTextBytes: Int) throws -> [Int: String] {
        guard expectedCount > 0, expectedCount <= ProjectBatchSelection.maxFiles,
              let rows = try decode(payload).array, rows.count == expectedCount else { throw invalid }
        var result: [Int: String] = [:], bytes = 0
        for row in rows {
            guard let object = row.object, Set(object.keys) == ["number", "text"],
                  let number = object["number"]?.integer, (1...expectedCount).contains(number), result[number] == nil,
                  let text = object["text"]?.string, let readable = ProjectFolderScope.text(Data(text.utf8)), readable.utf8.elementsEqual(text.utf8) else { throw invalid }
            bytes += text.utf8.count
            guard bytes <= maxTextBytes else { throw invalid }
            result[number] = text
        }
        return result
    }
}
