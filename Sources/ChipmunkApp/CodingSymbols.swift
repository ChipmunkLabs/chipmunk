import CryptoKit
import Foundation

/// Exact read version for a location returned by local text/symbol search.
struct CodingSourceVersion: Equatable, Sendable {
    let path: String
    let digest: Data
    init(_ file: ProjectFile) {
        path = file.id
        var bytes = Data("\(file.device):\(file.inode):\(file.mode):\(file.modifiedSeconds):\(file.modifiedNanos):".utf8)
        bytes.append(contentsOf: file.text.utf8)
        digest = Data(SHA256.hash(data: bytes))
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        CodingExactPath.same(lhs.path, rhs.path) && lhs.digest == rhs.digest
    }
}

struct CodingSymbol: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable, CaseIterable {
        case type = "Type", function = "Function", initializer = "Initializer", property = "Property", module = "Module"
        var icon: String {
            switch self {
            case .type: return "square.stack.3d.up"
            case .function: return "function"
            case .initializer: return "hammer"
            case .property: return "variable"
            case .module: return "folder"
            }
        }
    }
    let name: String
    let kind: Kind
    let line: Int
    let signature: String
    var id: String { "\(line):\(kind.rawValue):\(name)" }
}

/// Deliberately lexical, not a language server or semantic index. Match
/// declaration-shaped lines after masking comments and common string forms;
/// never execute source, invoke a parser plugin, or download a language server.
enum CodingSymbols {
    enum Language: Equatable {
        case swift, python, javascript, java, rust, go
        static func from(path: String) -> Self? {
            switch (path as NSString).pathExtension.lowercased() {
            case "swift": return .swift
            case "py", "pyi": return .python
            case "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts": return .javascript
            case "java": return .java
            case "rs": return .rust
            case "go": return .go
            default: return nil
            }
        }
    }
    struct Outline: Sendable {
        let symbols: [CodingSymbol]
        let partial: Bool
    }
    static let maxSymbols = 500
    static let maxLineBytes = 8 * 1024

    private static let swift = try! NSRegularExpression(pattern: #"^\s*(?:(?:@[A-Za-z_][\w.]*(?:\([^)]*\))?\s+)|(?:(?:open|public|internal|private|fileprivate|package|final|static|class|override|mutating|nonmutating|required|convenience|indirect|nonisolated|distributed|lazy|weak|unowned)\s+))*(actor|class|struct|enum|protocol|extension|typealias|func|var|let)\s+([\p{L}_][\p{L}\p{N}_]*)"#)
    private static let swiftInitializer = try! NSRegularExpression(pattern: #"^\s*(?:(?:public|internal|private|fileprivate|required|convenience|override|nonisolated)\s+)*(init|deinit)\b"#)
    private static let python = try! NSRegularExpression(pattern: #"^\s*(?:async\s+)?(def|class)\s+([\p{L}_][\p{L}\p{N}_]*)"#)
    private static let javascript = try! NSRegularExpression(pattern: #"^\s*(?:(?:export|default|declare|abstract|async|public|private|protected|static|readonly)\s+)*(function|class|interface|type|enum|namespace|const|let|var)\s+([\w$]+)"#)
    private static let javaType = try! NSRegularExpression(pattern: #"^\s*(?:(?:public|protected|private|abstract|static|final|sealed|non-sealed|strictfp)\s+)*(class|interface|enum|record)\s+([\w$]+)"#)
    private static let javaMethod = try! NSRegularExpression(pattern: #"^\s*(?:(?:public|protected|private|static|final|abstract|synchronized|native|default|strictfp)\s+)*(?:[\w.$<>?,\[\]]+\s+)+([\w$]+)\s*\([^;]*\)\s*(?:throws\s+[\w.$, ]+)?\s*[;{]?"#)
    private static let javaConstructor = try! NSRegularExpression(pattern: #"^\s*(?:public|protected|private)\s+([\w$]+)\s*\([^;]*\)\s*(?:throws\s+[\w.$, ]+)?\s*\{"#)
    private static let rust = try! NSRegularExpression(pattern: #"^\s*(?:(?:pub(?:\([^)]*\))?|async|unsafe|const|extern)\s+)*(fn|struct|enum|trait|type|mod|const|static)\s+([\p{L}_][\p{L}\p{N}_]*)"#)
    private static let rustImpl = try! NSRegularExpression(pattern: #"^\s*(?:unsafe\s+)?impl(?:<[^>]+>)?\s+([\p{L}_][\p{L}\p{N}_]*)"#)
    private static let goFunc = try! NSRegularExpression(pattern: #"^\s*func\s+(?:\([^)]*\)\s*)?([\p{L}_][\p{L}\p{N}_]*)\s*(?:\[[^]]*\])?\s*\("#)
    private static let goOther = try! NSRegularExpression(pattern: #"^\s*(type|var|const)\s+([\p{L}_][\p{L}\p{N}_]*)"#)
    private static let excludedJavaStarts: Set<String> = ["return", "throw", "new", "if", "for", "while", "switch", "catch", "assert", "else"]

    static func supports(_ path: String) -> Bool { Language.from(path: path) != nil }

    /// A leading UTF-8 BOM belongs to the exact source bytes. It is not
    /// syntax, so mask only that first scalar for lexical recognition.
    private static func lexicalLine(_ raw: Substring, first: Bool) -> String {
        var value = String(raw)
        if first, value.unicodeScalars.first?.value == 0xFEFF { value.unicodeScalars.removeFirst() }
        return value
    }

    static func outline(_ file: ProjectFile) -> Outline {
        guard let language = Language.from(path: file.id) else { return Outline(symbols: [], partial: false) }
        var scanner = LexicalScanner(language: language)
        var output: [CodingSymbol] = []
        var partial = false
        for (offset, raw) in file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if Task.isCancelled { return Outline(symbols: output, partial: true) }
            if raw.utf8.count > maxLineBytes {
                // An oversized line can begin a multiline comment or literal;
                // stop rather than invent declarations in its unseen body.
                partial = true; break
            }
            let line = scanner.mask(lexicalLine(raw, first: offset == 0))
            if let (name, kind) = declaration(line, language: language) {
                guard output.count < maxSymbols else { partial = true; break }
                let signature = String(raw.trimmingCharacters(in: .whitespaces).prefix(200))
                output.append(CodingSymbol(name: name, kind: kind, line: offset + 1, signature: signature))
            }
        }
        return Outline(symbols: output, partial: partial)
    }

    /// Query-first lexical paging. All preceding lines are masked to preserve
    /// comment/string state; only matching declarations consume result slots.
    /// The source itself remains bounded by the project reader.
    struct SearchPage: Sendable {
        let symbols: [CodingSymbol]
        let more: Bool
        let incomplete: Bool
    }
    static func matching(_ file: ProjectFile, query: String, afterLine: Int, limit: Int) -> SearchPage {
        guard let language = Language.from(path: file.id), limit > 0, afterLine >= 0 else {
            return .init(symbols: [], more: false, incomplete: false)
        }
        var scanner = LexicalScanner(language: language)
        var output: [CodingSymbol] = []
        for (offset, raw) in file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if Task.isCancelled || raw.utf8.count > maxLineBytes {
                return .init(symbols: output, more: false, incomplete: true)
            }
            let line = scanner.mask(lexicalLine(raw, first: offset == 0))
            guard offset + 1 > afterLine, let (name, kind) = declaration(line, language: language),
                  query.isEmpty || name.localizedStandardContains(query) || kind.rawValue.localizedStandardContains(query) else { continue }
            guard output.count < limit else { return .init(symbols: output, more: true, incomplete: false) }
            output.append(.init(name: name, kind: kind, line: offset + 1,
                                signature: String(raw.trimmingCharacters(in: .whitespaces).prefix(200))))
        }
        return .init(symbols: output, more: false, incomplete: false)
    }

    private static func fields(_ regex: NSRegularExpression, line: String) -> [String]? {
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        return (1..<match.numberOfRanges).compactMap {
            Range(match.range(at: $0), in: line).map { String(line[$0]) }
        }
    }

    private static func kind(_ word: String, line: String) -> CodingSymbol.Kind {
        switch word {
        case "func", "fn", "def", "function": return .function
        case "var", "let", "const", "static":
            return line.contains("=>") ? .function : .property
        case "namespace", "mod": return .module
        default: return .type
        }
    }

    private static func declaration(_ line: String, language: Language) -> (String, CodingSymbol.Kind)? {
        switch language {
        case .swift:
            if let pair = fields(swift, line: line), pair.count == 2 { return (pair[1], kind(pair[0], line: line)) }
            if let initName = fields(swiftInitializer, line: line)?.first { return (initName, .initializer) }
        case .python:
            if let pair = fields(python, line: line), pair.count == 2 { return (pair[1], kind(pair[0], line: line)) }
        case .javascript:
            if let pair = fields(javascript, line: line), pair.count == 2 { return (pair[1], kind(pair[0], line: line)) }
        case .java:
            if let pair = fields(javaType, line: line), pair.count == 2 { return (pair[1], .type) }
            if let name = fields(javaConstructor, line: line)?.first { return (name, .initializer) }
            let first = line.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if !excludedJavaStarts.contains(first),
               let name = fields(javaMethod, line: line)?.first, !excludedJavaStarts.contains(name) { return (name, .function) }
        case .rust:
            if let pair = fields(rust, line: line), pair.count == 2 { return (pair[1], kind(pair[0], line: line)) }
            if let name = fields(rustImpl, line: line)?.first { return (name, .type) }
        case .go:
            if let name = fields(goFunc, line: line)?.first { return (name, .function) }
            if let pair = fields(goOther, line: line), pair.count == 2 { return (pair[1], kind(pair[0], line: line)) }
        }
        return nil
    }

    private struct LexicalScanner {
        let language: Language
        var blockDepth = 0
        var quoteEnd: [Character] = []
        var multilineQuote = false
        var quoteEscapes = true

        mutating func mask(_ line: String) -> String {
            let input = Array(line)
            var output = [Character]()
            var i = 0
            func matches(_ token: [Character]) -> Bool {
                !token.isEmpty && i + token.count <= input.count && input[i..<(i + token.count)].elementsEqual(token)
            }
            func spaces(_ count: Int) { output.append(contentsOf: repeatElement(" ", count: count)); i += count }
            while i < input.count {
                if blockDepth > 0 {
                    if matches(Array("/*")) { blockDepth += 1; spaces(2) }
                    else if matches(Array("*/")) { blockDepth -= 1; spaces(2) }
                    else { spaces(1) }
                    continue
                }
                if !quoteEnd.isEmpty {
                    if quoteEscapes && input[i] == "\\" && i + 1 < input.count { spaces(2) }
                    else if matches(quoteEnd) { spaces(quoteEnd.count); quoteEnd = []; multilineQuote = false }
                    else { spaces(1) }
                    continue
                }
                if language == .python && input[i] == "#" { spaces(input.count - i); break }
                if language != .python && matches(Array("//")) { spaces(input.count - i); break }
                if language != .python && matches(Array("/*")) { blockDepth = 1; spaces(2); continue }
                if language == .rust && input[i] == "r" {
                    var j = i + 1
                    while j < input.count && input[j] == "#" { j += 1 }
                    if j < input.count, input[j] == "\"" {
                        quoteEnd = ["\""] + Array(repeating: "#", count: j - i - 1)
                        multilineQuote = true; quoteEscapes = false; spaces(j - i + 1); continue
                    }
                }
                if matches(Array("\"\"\"")) || (language == .python && matches(Array("'''"))) {
                    quoteEnd = Array(repeating: input[i], count: 3)
                    multilineQuote = true; quoteEscapes = true; spaces(3); continue
                }
                if input[i] == "\"" || input[i] == "'" || input[i] == "`" {
                    // Swift backticks surround identifiers, not strings.
                    if language == .swift && input[i] == "`" { output.append(input[i]); i += 1; continue }
                    quoteEnd = [input[i]]
                    multilineQuote = input[i] == "`" && (language == .javascript || language == .go)
                    quoteEscapes = language != .go || input[i] != "`"
                    spaces(1); continue
                }
                output.append(input[i]); i += 1
            }
            if !multilineQuote { quoteEnd = [] }
            return String(output)
        }
    }
}

enum ProjectNavigationSearch {
    enum Mode: String, CaseIterable, Hashable, Sendable { case symbols = "Symbols", text = "Text matches" }
    struct Hit: Identifiable, Sendable {
        let entry: ProjectEntry
        let line: Int
        let title: String
        let sample: String
        let symbol: CodingSymbol?
        let version: CodingSourceVersion
        var id: String { "\(entry.id):\(line):\(symbol?.id ?? "")" }
        struct Identity: Hashable, Sendable {
            let path: Data
            let line: Int
            let symbol: Data?
        }
        var identityKey: Identity { .init(path: CodingExactPath.key(entry.id), line: line, symbol: symbol.map { Data($0.id.utf8) }) }

    }
    struct Scope: Equatable, Sendable {
        let query: String
        let path: String
        let mode: Mode
        let changedOnly: Bool
        init(query: String, path: String = "", mode: Mode, changedOnly: Bool) {
            self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
            self.path = path.trimmingCharacters(in: .whitespacesAndNewlines)
            self.mode = mode; self.changedOnly = changedOnly
        }
        var valid: Bool { !query.isEmpty && query.utf8.count <= 512 && path.utf8.count <= 512 }
    }
    struct Cursor: Equatable, Sendable {
        fileprivate let root: ProjectFolderScope
        fileprivate let indexID: UUID
        fileprivate let scope: Scope
        fileprivate let scopeDigest: Data
        fileprivate let fileOffset: Int
        fileprivate let afterLine: Int
        fileprivate let sourceVersion: CodingSourceVersion?
        fileprivate let skippedBefore: Int
    }
    struct Results: Sendable {
        let indexID: UUID
        let root: ProjectFolderScope
        let hits: [Hit]
        let scannedFiles: Int
        let partial: Bool
        let scope: Scope
        let startFile: Int
        let endFile: Int
        let totalFiles: Int
        let readBudgetBytes: Int
        let skippedFiles: Int
        let skippedBefore: Int
        let indexPartial: Bool
        let continuation: Cursor?
        var accumulatedSkippedFiles: Int { skippedBefore + skippedFiles }
        var coverageLabel: String {
            guard totalFiles > 0 else { return "No indexed files match the chosen scope" }
            return "Indexed files \(min(totalFiles, startFile + 1))–\(max(startFile + 1, endFile)) of \(totalFiles)"
        }
    }
    static let maxFiles = 2000
    static let maxBytes = 32 * 1024 * 1024
    static let maxHits = 500
    static let maxPerFile = 40

    static func search(_ supplied: String, mode: Mode, changedOnly: Bool, index: ProjectIndex,
                       path: String = "", cursor: Cursor? = nil) async throws -> Results {
        let scope = Scope(query: supplied, path: path, mode: mode, changedOnly: changedOnly)
        guard scope.valid else {
            guard cursor == nil else { throw ProjectProblem("Search filters changed. Start a new search.") }
            return Results(indexID: index.snapshot, root: index.root, hits: [], scannedFiles: 0, partial: false,
                           scope: scope, startFile: 0, endFile: 0, totalFiles: 0, readBudgetBytes: 0,
                           skippedFiles: 0, skippedBefore: 0, indexPartial: index.partial, continuation: nil)
        }
        try Task.checkCancellation()
        let fd = try index.root.openRoot(); close(fd)
        let available = index.entries.filter {
            !$0.missing && ProjectFolderScope.permitted($0.id) &&
            (!scope.changedOnly || $0.change != nil) &&
            (scope.mode != .symbols || CodingSymbols.supports($0.id)) &&
            (scope.path.isEmpty || $0.id.localizedCaseInsensitiveContains(scope.path))
        }
        // This explicit search rechecks Git/physical eligibility for its
        // scope before opening source text. Stale paths require Refresh.
        try await index.validateCurrentEligibility(available)
        try Task.checkCancellation()
        var metadata = Data()
        for entry in available {
            metadata.append(contentsOf: entry.id.utf8); metadata.append(0)
            metadata.append(contentsOf: (entry.change?.rawValue ?? "").utf8); metadata.append(0)
            metadata.append(contentsOf: (entry.base ?? "").utf8); metadata.append(0)
            metadata.append(entry.staged ? 1 : 0)
        }
        let digest = Data(SHA256.hash(data: metadata))
        if let cursor {
            guard cursor.root == index.root, cursor.indexID == index.snapshot,
                  cursor.scope == scope, cursor.scopeDigest == digest,
                  available.indices.contains(cursor.fileOffset), cursor.afterLine >= 0,
                  (cursor.afterLine == 0) == (cursor.sourceVersion == nil) else {
                throw ProjectProblem("This search scope or project index changed. Start a new search.")
            }
        }
        let starting = cursor?.fileOffset ?? 0
        let skippedBefore = cursor?.skippedBefore ?? 0
        var offset = starting, afterLine = cursor?.afterLine ?? 0, pinned = cursor?.sourceVersion
        var hits: [Hit] = [], scanned = 0, bytes = 0, skipped = 0
        // Default secure source reads can inspect one additional sentinel
        // byte in a raced file. Reserve and charge that full upper bound.
        let readBound = ProjectFolderScope.maxBytes + 1
        while offset < available.count, scanned < maxFiles, hits.count < maxHits, maxBytes - bytes >= readBound {
            try Task.checkCancellation()
            let entry = available[offset]
            scanned += 1
            guard let file = try? index.root.read(entry.id) else {
                if pinned != nil { throw ProjectProblem("The partially searched file changed. Start a new search.") }
                bytes += readBound; skipped += 1; offset += 1; afterLine = 0; continue
            }
            bytes += file.byteCount
            let version = CodingSourceVersion(file)
            if let pinned, pinned != version { throw ProjectProblem("The partially searched file changed. Start a new search.") }
            let limit = min(maxPerFile, maxHits - hits.count)
            var found: [Hit] = [], more = false
            if mode == .symbols {
                let page = CodingSymbols.matching(file, query: scope.query, afterLine: afterLine, limit: limit)
                try Task.checkCancellation()
                if page.incomplete { skipped += 1 }
                more = page.more
                found = page.symbols.map { symbol in
                    Hit(entry: entry, line: symbol.line, title: symbol.name, sample: symbol.signature,
                        symbol: symbol, version: version)
                }
            } else {
                for (lineIndex, line) in file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                    try Task.checkCancellation()
                    guard lineIndex + 1 > afterLine, let range = line.localizedStandardRange(of: scope.query) else { continue }
                    if found.count >= limit { more = true; break }
                    let start = line.index(range.lowerBound, offsetBy: -min(70, line.distance(from: line.startIndex, to: range.lowerBound)))
                    let snippet = String(line[start...].prefix(220))
                    found.append(Hit(entry: entry, line: lineIndex + 1, title: entry.name, sample: snippet, symbol: nil, version: version))
                }
            }
            hits += found
            if more, let last = found.last {
                afterLine = last.line; pinned = version; break
            }
            offset += 1; afterLine = 0; pinned = nil
        }
        // Do not present a location that became ineligible while a bounded
        // local page was being read.
        let usedPaths = Set(hits.map { CodingExactPath.key($0.entry.id) })
        try await index.validateCurrentEligibility(available.filter { usedPaths.contains(CodingExactPath.key($0.id)) })
        try Task.checkCancellation()
        let next: Cursor? = offset < available.count
            ? Cursor(root: index.root, indexID: index.snapshot, scope: scope, scopeDigest: digest,
                     fileOffset: offset, afterLine: afterLine, sourceVersion: pinned,
                     skippedBefore: skippedBefore + skipped) : nil
        return Results(indexID: index.snapshot, root: index.root, hits: hits, scannedFiles: scanned,
                       partial: next != nil || skippedBefore + skipped > 0 || index.partial, scope: scope,
                       startFile: starting, endFile: min(available.count, offset + (afterLine > 0 ? 1 : 0)),
                       totalFiles: available.count, readBudgetBytes: bytes, skippedFiles: skipped,
                       skippedBefore: skippedBefore, indexPartial: index.partial, continuation: next)
    }

    static func permitted(_ hit: Hit, in results: Results, current: ProjectIndex) -> Bool {
        results.root == current.root && results.indexID == current.snapshot &&
            current.entries.contains(where: { CodingExactPath.same($0.id, hit.entry.id) && $0 == hit.entry }) && !hit.entry.missing &&
            results.hits.contains(where: { $0.identityKey == hit.identityKey && $0.version == hit.version }) &&
            ProjectFolderScope.permitted(hit.entry.id)
    }
}
