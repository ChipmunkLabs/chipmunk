import Foundation
import SwiftUI

/// Numeric references identify immutable source copies. A well-formed
/// number is not proof that the source supports the claim.
struct MemoCitationReport {
    struct Claim: Identifiable, Equatable {
        enum Status: String {
            case missing = "Missing reference"
            case invalid = "Invalid reference"
            case numbered = "Numbered references"
        }
        var id: Int { line }
        let line: Int
        let text: String
        let references: [Int]
        let invalid: [String]
        var status: Status {
            if !invalid.isEmpty { return .invalid }
            return references.isEmpty ? .missing : .numbered
        }
    }

    static func claims(in source: String, count: Int) -> [Claim] {
        let regex = try! NSRegularExpression(pattern: #"\[([0-9]+)\]"#)
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n").enumerated().compactMap { offset, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
            var seen = Set<Int>()
            var refs: [Int] = []
            var invalid: [String] = []
            for match in regex.matches(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) {
                guard let span = Range(match.range(at: 1), in: line) else { continue }
                let token = String(line[span])
                guard let number = Int(token), number > 0, number <= count else {
                    invalid.append(String(token.prefix(24)))
                    continue
                }
                if seen.insert(number).inserted { refs.append(number) }
            }
            return Claim(line: offset + 1, text: line, references: refs, invalid: invalid)
        }
    }
}
