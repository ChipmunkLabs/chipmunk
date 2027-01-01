import Foundation

/// Small conservative lexical brace map for the supported conventional
/// source identities. It skips comments and ordinary/triple strings and
/// declines unsupported raw string constructs rather than guessing scope.
private struct CatalogLexicalScope {
    let braces: [(offset: Int, opens: Bool)]
    let ignored: [Range<Int>]
    init?(text: String) {
        let bytes = Array(text.utf8)
        guard !text.contains("#\""), !text.contains("r#") else { return nil }
        var braces: [(Int, Bool)] = [], ignored: [Range<Int>] = [], i = 0
        func pair(_ a: UInt8, _ b: UInt8) -> Bool { i+1 < bytes.count && bytes[i] == a && bytes[i+1] == b }
        func word(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 }
        while i < bytes.count {
            let start = i, c = bytes[i]
            if pair(47,47) {
                i += 2; while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 }
                ignored.append(start..<i); continue
            }
            if pair(47,42) {
                i += 2; var depth = 1
                while i < bytes.count && depth > 0 {
                    if pair(47,42) { depth += 1; if depth > 32 { return nil }; i += 2 }
                    else if pair(42,47) { depth -= 1; i += 2 }
                    else { i += 1 }
                }
                guard depth == 0 else { return nil }
                ignored.append(start..<i); continue
            }
            // Rust lifetimes are not char literals.
            if c == 39, i+1 < bytes.count, word(bytes[i+1]) {
                var j = i+2; while j < bytes.count && word(bytes[j]) { j += 1 }
                if j >= bytes.count || bytes[j] != 39 { i += 1; continue }
            }
            if c == 34 || c == 39 {
                let width = c == 34 && i+2 < bytes.count && bytes[i+1] == c && bytes[i+2] == c ? 3 : 1
                i += width; var closed = false
                while i < bytes.count {
                    if bytes[i] == 92 { i = min(bytes.count, i+2); continue }
                    if i+width <= bytes.count && bytes[i..<i+width].allSatisfy({ $0 == c }) { i += width; closed = true; break }
                    i += 1
                }
                guard closed else { return nil }
                ignored.append(start..<i); continue
            }
            if c == 123 { braces.append((i,true)) }
            else if c == 125 { braces.append((i,false)) }
            i += 1
        }
        self.braces = braces; self.ignored = ignored
    }
    static func byteOffset(_ range: NSRange, in text: String, end: Bool = false) -> Int? {
        guard let r = Range(range, in: text) else { return nil }
        return text.utf8.distance(from: text.utf8.startIndex, to: end ? r.upperBound : r.lowerBound)
    }
    func topLevel(_ member: Int) -> Bool {
        guard !ignored.contains(where: { $0.contains(member) }) else { return false }
        var depth = 0
        for brace in braces where brace.offset < member { depth += brace.opens ? 1 : -1; if depth < 0 { return false } }
        return depth == 0
    }
    func directMember(_ member: Int, after header: Int) -> Bool {
        guard !ignored.contains(where: { $0.contains(header) || $0.contains(member) }),
              let opening = braces.first(where: { $0.offset >= header }),
              opening.opens, opening.offset < member else { return false }
        var depth = 0
        for brace in braces where brace.offset >= opening.offset && brace.offset < member {
            depth += brace.opens ? 1 : -1
            if depth <= 0 { return false }
        }
        return depth == 1
    }
}

/// Conservative supported catalog identities. A broad visible name is not
/// enough to certify a declaration in a different module or test target.
enum CatalogRustIdentity {
    struct Target {
        let package: String
        let targetArguments: [String]
        let qualifiedTest: String
    }
    private static func identifier(_ value: String, dash: Bool = false) -> Bool {
        guard (1...128).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || (dash && $0 == 45) }
    }
    private static func matches(_ pattern: String, text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }
    static func qualifiedTest(in source: ProjectFile, method: String) -> String? {
        guard identifier(method), (source.id as NSString).pathExtension == "rs",
              source.byteCount <= ProjectTestCatalog.maxFileBytes else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: method), text = source.text
        // A single literal function name and conventional #[test] declaration
        // are necessary. Unsupported macro-generated/alternate module paths
        // remain unconfirmed, rather than accepting some other namesake.
        let functionHits = matches(#"\bfn[ \t]+"# + escaped + #"\s*\("#, text: text)
        guard functionHits.count == 1, let function = functionHits.first,
              let member = CatalogLexicalScope.byteOffset(function.range, in: text), let scope = CatalogLexicalScope(text: text),
              matches(#"(?m)^[ \t]*#\[test\][ \t]*(?:\r?\n[ \t]*|[ \t]+)(?:pub[ \t]+)?fn[ \t]+"# + escaped + #"\s*\("#, text: text).count == 1,
              !text.contains("include!"), !text.contains("#[path"), !text.contains("macro_rules!") else { return nil }
        let parts = ProjectFolderScope.rawPathParts(source.id)
        let moduleOccurrences = matches(#"\bmod\b"#, text: text)
        if parts.count == 2, parts[0] == "tests", identifier(((parts[1] as NSString).deletingPathExtension), dash: true),
           moduleOccurrences.isEmpty, scope.topLevel(member) { return method }
        if source.id == "src/lib.rs", moduleOccurrences.count == 1,
           let module = matches(#"\bmod[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\{"#, text: text).first,
           let name = Range(module.range(at: 1), in: text),
           let header = CatalogLexicalScope.byteOffset(module.range(at: 1), in: text, end: true),
           scope.directMember(member, after: header) {
            // Only one simple inline module in this conventional library.
            // The runner must additionally report the exact qualified name.
            return String(text[name]) + "::" + method
        }
        return nil
    }
    static func target(in root: ProjectFolderScope, source: ProjectFile, method: String) -> Target? {
        guard let identity = qualifiedTest(in: source, method: method),
              let manifest = try? root.read("Cargo.toml"), manifest.byteCount <= ProjectTestCatalog.maxFileBytes else { return nil }
        let text = manifest.text
        // Do not guess custom test targets, library paths or workspace package
        // names from a partial TOML parser. Manual named checks still exist.
        guard !text.contains("[[test]]"), !text.contains("[lib]"), !text.contains("[workspace]"),
              !text.contains("autotests"), !text.contains("autobins") else { return nil }
        var inside = false, packages: [String] = []
        let regex = try? NSRegularExpression(pattern: #"^[ \t]*name[ \t]*=[ \t]*["']([A-Za-z0-9_-]+)["'][ \t]*(?:#.*)?$"#)
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw), clean = line.trimmingCharacters(in: .whitespaces)
            if clean.hasPrefix("[") { inside = clean == "[package]"; continue }
            guard inside, let regex, let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)),
                  let range = Range(match.range(at: 1), in: line) else { continue }
            packages.append(String(line[range]))
        }
        guard packages.count == 1, let package = packages.first, identifier(package, dash: true) else { return nil }
        if source.id == "src/lib.rs" {
            return Target(package: package, targetArguments: ["--lib"], qualifiedTest: identity)
        }
        let name = ((source.id as NSString).lastPathComponent as NSString).deletingPathExtension
        return Target(package: package, targetArguments: ["--test", name], qualifiedTest: identity)
    }
}

enum CatalogSwiftIdentity {
    private static func identifier(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) &&
        value.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil
    }
    static func suite(in source: ProjectFile, method: String) -> String? {
        let parts = ProjectFolderScope.rawPathParts(source.id)
        guard parts.count >= 3, parts[0].lowercased() == "tests", identifier(parts[1]), identifier(method),
              (source.id as NSString).pathExtension == "swift", source.byteCount <= ProjectTestCatalog.maxFileBytes else { return nil }
        let name = ((parts.last! as NSString).deletingPathExtension)
        guard identifier(name) else { return nil }
        let text = source.text, range = NSRange(text.startIndex..<text.endIndex, in: text)
        let type = NSRegularExpression.escapedPattern(for: name), test = NSRegularExpression.escapedPattern(for: method)
        guard let classes = try? NSRegularExpression(pattern: #"(?m)^[ \t]*(?:(?:final|public|internal|private|open)[ \t]+)*class[ \t]+"# + type + #"[ \t]*:[ \t]*(?:XCTest\.)?XCTestCase\b"#),
              classes.numberOfMatches(in: text, range: range) == 1,
              let typeMatch = classes.firstMatch(in: text, range: range),
              let methods = try? NSRegularExpression(pattern: #"\bfunc[ \t]+"# + test + #"\s*\("#),
              methods.numberOfMatches(in: text, range: range) == 1,
              let methodMatch = methods.firstMatch(in: text, range: range),
              let header = CatalogLexicalScope.byteOffset(typeMatch.range, in: text, end: true),
              let member = CatalogLexicalScope.byteOffset(methodMatch.range, in: text),
              let scope = CatalogLexicalScope(text: text), scope.directMember(member, after: header) else { return nil }
        return parts[1] + "." + name
    }
}
