import Foundation
import SwiftUI

/// A lightweight bounded lexical preview, not a language server, parser,
/// formatter, source transformation, or semantic validation. Original lines
/// and byte ranges remain the only source for copying, review and editing.
enum CodingSyntaxColor {
    static let storageKey = "codingSyntaxColors.v1"
    static let maximumTokens = 12_000
    enum Language: Equatable, Sendable {
        case swift, python, java, javascript, rust, go, cFamily, json, yaml, shell, plain
        init(path: String) {
            switch (path as NSString).pathExtension.lowercased() {
            case "swift": self = .swift
            case "py", "pyw": self = .python
            case "java", "kt", "kts": self = .java
            case "js", "jsx", "mjs", "cjs", "ts", "tsx": self = .javascript
            case "rs": self = .rust
            case "go": self = .go
            case "c", "h", "cpp", "cc", "hpp", "cs", "m", "mm": self = .cFamily
            case "json", "jsonc": self = .json
            case "yaml", "yml", "toml": self = .yaml
            case "sh", "bash", "zsh": self = .shell
            default: self = .plain
            }
        }
        var cComments: Bool {
            switch self { case .swift, .java, .javascript, .rust, .go, .cFamily: return true; default: return false }
        }
        var hashComments: Bool { self == .python || self == .yaml || self == .shell }
        var tripleQuotes: Bool { self == .python || self == .swift }
        var nestedComments: Bool { self == .swift || self == .rust }
        var backticks: Bool { self == .javascript || self == .go || self == .shell }
        var keywords: Set<String> {
            let common: Set<String> = ["if","else","for","while","return","break","continue","true","false","null","switch","case","default","try","catch","throw","import","class","struct","enum","static","public","private","const","new","var","let","func","void"]
            switch self {
            case .swift: return common.union(["guard","defer","extension","protocol","actor","async","await","throws","rethrows","in","where","some","any","nil","self","Self","init","mutating","nonisolated","override","final","weak","unowned","associatedtype","typealias"])
            case .python: return ["def","class","if","elif","else","while","for","in","return","break","continue","True","False","None","try","except","finally","raise","with","as","import","from","lambda","yield","async","await","pass","match","case","and","or","not","is","global","nonlocal","assert","del"]
            case .java: return common.union(["package","protected","final","abstract","implements","extends","instanceof","synchronized","super","this","int","long","boolean","double","char","byte","short","record","sealed","fun","val","object"])
            case .javascript: return common.union(["function","async","await","export","from","interface","type","extends","implements","undefined","of","this","super","delete","typeof","instanceof","yield","readonly","namespace"])
            case .rust: return common.union(["fn","mut","pub","impl","trait","match","use","mod","crate","self","Self","unsafe","move","async","await","loop","where","dyn","ref","as","return","type","extern"])
            case .go: return common.union(["package","interface","go","defer","select","chan","range","map","make","nil","fallthrough","type"])
            case .cFamily: return common.union(["include","define","int","float","double","char","long","short","bool","namespace","template","using","nullptr","operator","sizeof","typedef","union","protected","virtual"])
            case .json: return ["true","false","null"]
            case .yaml: return ["true","false","null","yes","no"]
            case .shell: return ["if","then","elif","else","fi","for","in","do","done","case","esac","function","export","local","return","exit"]
            case .plain: return []
            }
        }
    }
    enum Kind: String, Equatable, Sendable {
        case keyword, string, number, comment
        func accent(dark: Bool) -> WorkspaceCustomAccent {
            let value: WorkspaceCustomAccent
            switch (self, dark) {
            case (.keyword, true): value = .init(red: 215, green: 169, blue: 246)
            case (.keyword, false): value = .init(red: 109, green: 47, blue: 140)
            case (.string, true): value = .init(red: 165, green: 217, blue: 150)
            case (.string, false): value = .init(red: 23, green: 101, blue: 59)
            case (.number, true): value = .init(red: 232, green: 190, blue: 136)
            case (.number, false): value = .init(red: 140, green: 88, blue: 16)
            case (.comment, true): value = .init(red: 158, green: 163, blue: 168)
            case (.comment, false): value = .init(red: 104, green: 104, blue: 104)
            }
            return value.readable(dark: dark)
        }
    }
    struct Token: Equatable, Sendable {
        let range: NSRange
        let kind: Kind
    }
    struct Document: Sendable {
        let lines: [Int: [Token]]
        let partial: Bool
        static let empty = Self(lines: [:], partial: false)
    }

    static func tokenize(lines: [String], path: String) throws -> Document {
        let language = Language(path: path)
        guard language != .plain else { return .empty }
        let keywords = language.keywords
        var rows: [Int: [Token]] = [:], total = 0
        var commentDepth = 0
        var continuingQuote: (UInt16, Int)?
        for (offset, line) in lines.enumerated() {
            try Task.checkCancellation()
            let units = Array(line.utf16)
            var tokens: [Token] = [], i = 0
            func matches(_ at: Int, _ values: [UInt16]) -> Bool {
                at >= 0 && at + values.count <= units.count && zip(units[at..<at+values.count], values).allSatisfy { $0.0 == $0.1 }
            }
            func add(_ start: Int, _ end: Int, _ kind: Kind) {
                guard end > start, total < maximumTokens else { return }
                let range = NSRange(location: start, length: end - start)
                // Never color a range that cuts a Unicode grapheme.
                guard Range(range, in: line) != nil else { return }
                tokens.append(.init(range: range, kind: kind)); total += 1
            }
            func alpha(_ value: UInt16) -> Bool {
                (65...90).contains(value) || (97...122).contains(value) || value == 95 || value >= 128
            }
            func digit(_ value: UInt16) -> Bool { (48...57).contains(value) }
            func scanQuote(start: Int, quote: UInt16, width: Int, opening: Bool) -> (Int, Bool) {
                var j = opening ? start + width : start
                let delimiter = Array(repeating: quote, count: width)
                while j < units.count {
                    if units[j] == 92 { j = min(units.count, j + 2); continue }
                    if matches(j, delimiter) { return (j + width, true) }
                    j += 1
                }
                return (units.count, false)
            }
            while i < units.count {
                if i % 1024 == 0 { try Task.checkCancellation() }
                if total >= maximumTokens { if !tokens.isEmpty { rows[offset+1] = tokens }; return .init(lines: rows, partial: true) }
                let start = i, value = units[i]
                if commentDepth > 0 || (language.cComments && matches(i, [47,42])) {
                    if commentDepth == 0 { commentDepth = 1; i += 2 }
                    while i < units.count {
                        if matches(i, [42,47]) { commentDepth -= 1; i += 2; if commentDepth == 0 { break }; continue }
                        if language.nestedComments && matches(i, [47,42]) {
                            guard commentDepth < 32 else { if !tokens.isEmpty { rows[offset+1] = tokens }; return .init(lines: rows, partial: true) }
                            commentDepth += 1; i += 2; continue
                        }
                        i += 1
                    }
                    add(start, i, .comment); continue
                }
                if let (quote, width) = continuingQuote {
                    let (end, closed) = scanQuote(start: i, quote: quote, width: width, opening: false)
                    i = end; add(start, end, .string)
                    if closed { continuingQuote = nil }
                    continue
                }
                if (language.cComments && matches(i, [47,47])) || (language.hashComments && value == 35) {
                    add(i, units.count, .comment); break
                }
                if language == .rust && value == 39 && i + 1 < units.count && alpha(units[i+1]) {
                    // Rust lifetime names are not single-quoted strings.
                    var j = i + 2
                    while j < units.count && (alpha(units[j]) || digit(units[j])) { j += 1 }
                    if j >= units.count || units[j] != 39 { i += 1; continue }
                }
                if value == 34 || value == 39 || (value == 96 && language.backticks) {
                    let width = language.tripleQuotes && matches(i, [value,value,value]) ? 3 : 1
                    let (end, closed) = scanQuote(start: i, quote: value, width: width, opening: true)
                    i = end; add(start, end, .string)
                    if !closed && (width == 3 || value == 96) { continuingQuote = (value, width) }
                    continue
                }
                if alpha(value) {
                    i += 1
                    while i < units.count && (alpha(units[i]) || digit(units[i])) { i += 1 }
                    if let range = Range(NSRange(location: start, length: i-start), in: line),
                       keywords.contains(String(line[range])) { add(start, i, .keyword) }
                    continue
                }
                if digit(value) {
                    i += 1
                    while i < units.count && (digit(units[i]) || units[i] == 95 || units[i] == 46 ||
                        (65...70).contains(units[i]) || (97...102).contains(units[i]) || units[i] == 120 || units[i] == 88) { i += 1 }
                    add(start, i, .number); continue
                }
                i += 1
            }
            if !tokens.isEmpty { rows[offset+1] = tokens }
        }
        return .init(lines: rows, partial: false)
    }

    @MainActor static func attributed(_ line: String, tokens: [Token], dark: Bool,
                                     find: [CodingSourceSearch.Match], selected: CodingSourceSearch.Match?) -> AttributedString {
        var output = AttributedString(line)
        for token in tokens {
            guard let range = Range(token.range, in: line),
                  let lower = AttributedString.Index(range.lowerBound, within: output),
                  let upper = AttributedString.Index(range.upperBound, within: output) else { continue }
            output[lower..<upper].foregroundColor = token.kind.accent(dark: dark).color
        }
        for match in find {
            guard let range = Range(match.range, in: line),
                  let lower = AttributedString.Index(range.lowerBound, within: output),
                  let upper = AttributedString.Index(range.upperBound, within: output) else { continue }
            output[lower..<upper].backgroundColor = Color.warmAccent.opacity(match == selected ? 0.48 : 0.22)
            // A search hit takes priority over token color for contrast.
            output[lower..<upper].foregroundColor = Color.primary
        }
        return output
    }
}
