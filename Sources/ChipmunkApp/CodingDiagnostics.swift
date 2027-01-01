import Foundation

/// Compiler output is untrusted text. This parser never opens a path, executes
/// a command, decodes a URL, or resolves a symlink. The only navigable targets
/// are exact IDs drawn from the current, already authorized project index.
struct CodingDiagnostic: Identifiable, Equatable, Sendable {
    enum Severity: String, CaseIterable, Hashable, Sendable {
        case error = "Error", warning = "Warning", note = "Note"
    }

    enum Format: String, Hashable, Sendable {
        case compiler = "Compiler location", typescript = "TypeScript", python = "Python", maven = "Maven", rust = "Rust", go = "Go", eslint = "ESLint"
    }

    let id: Int // Source output line, independent of the reported source line.
    let reportedPath: String
    let entryID: String?
    let line: Int
    let column: Int?
    let severity: Severity
    let message: String
    var format: Format = .compiler
    var context: [String] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && CodingExactPath.same(lhs.reportedPath, rhs.reportedPath) &&
            CodingExactPath.same(lhs.entryID, rhs.entryID) && lhs.line == rhs.line &&
            lhs.column == rhs.column && lhs.severity == rhs.severity && lhs.message == rhs.message &&
            lhs.format == rhs.format && lhs.context == rhs.context
    }

    var location: String { "\(entryID ?? reportedPath):\(line)" + (column.map { ":\($0)" } ?? "") }
    var copyText: String {
        "\(severity.rawValue) · \(format.rawValue) · \(location)\n" + message
            + (context.isEmpty ? "" : "\n" + context.joined(separator: "\n"))
    }
}

/// Deduplicate display rows only. The raw source locations and counts remain
/// available, and unresolved paths never collapse into a different file.
struct CodingDiagnosticGroup: Identifiable, Equatable, Sendable {
    let diagnostic: CodingDiagnostic
    var occurrences: [Int]
    var id: Int { diagnostic.id }
}

private struct DiagnosticKey: Hashable {
    let path: Data
    let mapped: Bool
    let line: Int
    let column: Int?
    let severity: CodingDiagnostic.Severity
    let format: CodingDiagnostic.Format
    let message: String
    let context: [String]

    init(_ item: CodingDiagnostic) {
        path = CodingExactPath.key(item.entryID ?? item.reportedPath); mapped = item.entryID != nil
        line = item.line; column = item.column; severity = item.severity
        format = item.format; message = item.message; context = item.context
    }
}

struct CodingDiagnosticsReport: Identifiable, Sendable {
    let id = UUID()
    let diagnostics: [CodingDiagnostic]
    let rawOutput: String
    let truncated: Bool

    var errors: Int { diagnostics.filter { $0.severity == .error }.count }
    var warnings: Int { diagnostics.filter { $0.severity == .warning }.count }
    var unresolved: Int { diagnostics.filter { $0.entryID == nil }.count }
    var grouped: [CodingDiagnosticGroup] {
        var groups: [CodingDiagnosticGroup] = []
        var positions: [DiagnosticKey: Int] = [:]
        for item in diagnostics {
            let key = DiagnosticKey(item)
            if let position = positions[key] {
                groups[position].occurrences.append(item.id)
            } else {
                positions[key] = groups.count
                groups.append(CodingDiagnosticGroup(diagnostic: item, occurrences: [item.id]))
            }
        }
        return groups
    }

    /// A small reviewed text artifact. Keep exact location/message tuples for
    /// as many groups as fit, explicitly mark omitted groups, and never add
    /// unrelated raw output unless the user chooses it.
    func export(status: String, groups: [CodingDiagnosticGroup], includeRaw: Bool) -> String {
        var text = "Project check diagnostics\n" + Self.bounded(status, limit: 4096)
            + "\n\(errors) captured errors, \(warnings) warnings, \(unresolved) unmapped. "
            + "\(groups.count) selected diagnostic groups.\n"
            + "Historical untrusted tool output; locations are not new file permissions.\n"
        if truncated { text += "Some diagnostic rows were omitted by the parser limits.\n" }
        var omitted = 0
        for group in groups {
            let line = "\n" + group.diagnostic.copyText + "\nOccurrences in captured log: \(group.occurrences.count)\n"
            if text.utf8.count + line.utf8.count > 128 * 1024 { omitted += 1; continue }
            text += line
        }
        if omitted > 0 { text += "\n\(omitted) diagnostic groups omitted to fit the report.\n" }
        if includeRaw {
            text += "\nBEGIN CAPTURED RAW OUTPUT (untrusted)\n"
                + Self.bounded(rawOutput, limit: 96 * 1024)
                + "\nEND CAPTURED RAW OUTPUT"
        }
        return text
    }

    private static func bounded(_ text: String, limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        return String(decoding: text.utf8.prefix(limit / 2), as: UTF8.self)
            + "\n[... excerpt truncated ...]\n" + String(decoding: text.utf8.suffix(limit / 2), as: UTF8.self)
    }
}

enum CodingDiagnostics {
    private static let maxDiagnostics = 1000
    private static let maxLineBytes = 8192
    // SGR codes only, for colored compiler output. Other controls stay in the
    // input and cannot become a navigable path.
    private static let sgr = try! NSRegularExpression(pattern: "\\u001B\\[[0-9;]*m")
    private static let colon = try! NSRegularExpression(
        pattern: #"^(.+?):([0-9]+)(?::([0-9]+))?\s*[:-]\s*(fatal error|error|warning|note|info)(?:\s+([A-Za-z]+[0-9]+))?\s*:\s*(.*)$"#,
        options: [.caseInsensitive])
    private static let parenthesized = try! NSRegularExpression(
        pattern: #"^(.+?)\(([0-9]+),\s*([0-9]+)\)\s*:\s*(fatal error|error|warning|note|info)(?:\s+([A-Za-z]+[0-9]+))?\s*:\s*(.*)$"#,
        options: [.caseInsensitive])
    private static let pythonCheck = try! NSRegularExpression(
        pattern: #"^(.+?\.py):([0-9]+)(?::([0-9]+))?\s*:\s*([A-Z][A-Za-z]*(?:Error|Exception)|[EFW][0-9]{3,4})(?::|\s|$)\s*(.*)$"#)
    private static let maven = try! NSRegularExpression(
        pattern: #"^\[(ERROR|WARNING)\]\s+(.+?\.java):\[([0-9]+),\s*([0-9]+)\]\s*(.*)$"#)
    private static let rustHeader = try! NSRegularExpression(
        pattern: #"^(error|warning|note)(?:\[([A-Z][0-9]+)\])?:\s*(.+)$"#)
    private static let rustSpan = try! NSRegularExpression(
        pattern: #"^\s*-->\s+(.+?\.rs):([0-9]+):([0-9]+)\s*$"#)
    private static let rustContext = try! NSRegularExpression(
        pattern: #"^\s*=\s*(help|note):\s*(.+)$"#)
    private static let go = try! NSRegularExpression(
        pattern: #"^(.+?\.go):([0-9]+)(?::([0-9]+))?:\s*(.+)$"#)
    private static let eslint = try! NSRegularExpression(
        pattern: #"^(.+?):\s+line ([0-9]+), col ([0-9]+), (Error|Warning)\s+-\s+(.+)$"#)
    private static let pytestFrame = try! NSRegularExpression(
        pattern: #"^(.+?\.py):([0-9]+):\s+in (.+)$"#)
    private static let pythonException = try! NSRegularExpression(
        pattern: #"^((?:[A-Za-z_][A-Za-z0-9_.]*)?(?:Error|Exception))(?::\s*(.*))?$"#)
    private static let traceback = try! NSRegularExpression(
        pattern: #"^\s*File "([^"\r\n]+)", line ([0-9]+)(?:, in (.*))?\s*$"#)

    static func parse(_ output: String, rootPath: String, entries: [ProjectEntry]) -> CodingDiagnosticsReport {
        let paths = entries.lazy.filter { !$0.missing && ProjectFolderScope.permitted($0.id) }.map(\.id)
        let allowed = Dictionary(paths.map { (CodingExactPath.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        // A basename emitted by a module-local tool is useful only if unique
        // and literally matches the original indexed spelling.
        let basenames = Dictionary(grouping: allowed.values, by: { path in
            Data((ProjectFolderScope.rawPathParts(path).last ?? "").utf8)
        })
        var diagnostics: [CodingDiagnostic] = []
        var limited = false
        var pendingRust: (position: Int, severity: CodingDiagnostic.Severity, message: String)?
        var rustDiagnostic: (position: Int, index: Int)?
        var pythonFrame: (position: Int, path: String, row: Int)?
        for (position, raw) in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            guard raw.utf8.count <= maxLineBytes else {
                limited = true; pendingRust = nil; rustDiagnostic = nil; pythonFrame = nil; continue
            }
            let rawLine = String(raw)
            let text = sgr.stringByReplacingMatches(in: rawLine, range: NSRange(rawLine.startIndex..., in: rawLine), withTemplate: "")
            let line = text
            let range = NSRange(line.startIndex..., in: line)
            // Rust's human-readable error header contains no path. Associate
            // only the immediately following primary arrow, never a distant
            // location or another diagnostic header.
            if let previous = pendingRust, previous.position == position - 1,
               let span = rustSpan.firstMatch(in: line, range: range),
               let path = group(1, span, line), let row = number(group(2, span, line)),
               let col = number(group(3, span, line)) {
                guard diagnostics.count < maxDiagnostics else { limited = true; break }
                diagnostics.append(CodingDiagnostic(id: position, reportedPath: path,
                    entryID: resolve(path, rootPath: rootPath, allowed: allowed, basenames: basenames),
                    line: row, column: col, severity: previous.severity, message: previous.message, format: .rust))
                rustDiagnostic = (position, diagnostics.count - 1)
                pendingRust = nil; pythonFrame = nil
                continue
            }
            pendingRust = nil
            if let header = rustHeader.firstMatch(in: line, range: range),
               let level = group(1, header, line), let message = group(3, header, line) {
                rustDiagnostic = nil; pythonFrame = nil
                let severity: CodingDiagnostic.Severity = level == "error" ? .error : level == "warning" ? .warning : .note
                let detail = [group(2, header, line), message].compactMap { $0 }.joined(separator: ": ")
                pendingRust = (position, severity, detail)
                continue
            }
            if let prior = rustDiagnostic, position - prior.position <= 16,
               let detail = rustContext.firstMatch(in: line, range: range),
               let kind = group(1, detail, line), let message = group(2, detail, line) {
                if diagnostics[prior.index].context.count < 4 {
                    diagnostics[prior.index].context.append(kind + ": " + message)
                }
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty || rustDiagnostic.map({ position - $0.position > 16 }) == true {
                rustDiagnostic = nil
            }

            var format: CodingDiagnostic.Format = .compiler
            var parsed: (String, Int, Int?, CodingDiagnostic.Severity, String)?
            if let hit = colon.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
                ?? parenthesized.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let path = group(1, hit, line), let row = number(group(2, hit, line)),
               let severity = group(4, hit, line)?.lowercased() {
                let column = group(3, hit, line)
                if column == nil || number(column) != nil {
                    let level: CodingDiagnostic.Severity = severity.contains("error") ? .error : severity == "warning" ? .warning : .note
                    if group(5, hit, line)?.hasPrefix("TS") == true { format = .typescript }
                    let message = [group(5, hit, line), group(6, hit, line)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
                    parsed = (path, row, number(column), level, message)
                }
            } else if let hit = maven.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let path = group(2, hit, line), let row = number(group(3, hit, line)),
                      let column = number(group(4, hit, line)) {
                format = .maven
                let level: CodingDiagnostic.Severity = group(1, hit, line) == "ERROR" ? .error : .warning
                parsed = (path, row, column, level, group(5, hit, line) ?? "Java compiler reported this location")
            } else if let hit = pythonCheck.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let path = group(1, hit, line), let row = number(group(2, hit, line)),
                      let code = group(4, hit, line) {
                format = .python
                let column = group(3, hit, line)
                if column == nil || number(column) != nil {
                    let level: CodingDiagnostic.Severity = code.first == "W" && code.dropFirst().allSatisfy(\.isNumber) ? .warning : .error
                    let message = [code, group(5, hit, line) ?? ""].filter { !$0.isEmpty }.joined(separator: ": ")
                    parsed = (path, row, number(column), level, message)
                }
            } else if let hit = traceback.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let path = group(1, hit, line), let row = number(group(2, hit, line)) {
                // Traceback frames are context rather than independent errors.
                format = .python
                pythonFrame = (position, path, row)
                parsed = (path, row, nil, .note, group(3, hit, line).map { "Python frame: \($0)" } ?? "Python reported this location")
            } else if let hit = pytestFrame.firstMatch(in: line, range: range),
                      let path = group(1, hit, line), let row = number(group(2, hit, line)), let context = group(3, hit, line) {
                format = .python
                parsed = (path, row, nil, .note, "Test frame: " + context)
            } else if let hit = go.firstMatch(in: line, range: range),
                      let path = group(1, hit, line), let row = number(group(2, hit, line)), let message = group(4, hit, line) {
                let column = group(3, hit, line)
                if column == nil || number(column) != nil {
                    format = .go
                    // Go compiler locations often omit the severity token.
                    parsed = (path, row, number(column), .error, message)
                }
            } else if let hit = eslint.firstMatch(in: line, range: range),
                      let path = group(1, hit, line), let row = number(group(2, hit, line)),
                      let column = number(group(3, hit, line)), let message = group(5, hit, line) {
                format = .eslint
                parsed = (path, row, column, group(4, hit, line) == "Error" ? .error : .warning, message)
            } else if let frame = pythonFrame, (1...4).contains(position - frame.position),
                      let hit = pythonException.firstMatch(in: line, range: range), let kind = group(1, hit, line) {
                format = .python
                parsed = (frame.path, frame.row, nil, .error,
                          [kind, group(2, hit, line) ?? ""].filter { !$0.isEmpty }.joined(separator: ": "))
                pythonFrame = nil
            }
            guard let (path, row, column, level, message) = parsed else {
                if line.trimmingCharacters(in: .whitespaces).isEmpty || pythonFrame.map({ position - $0.position > 4 }) == true { pythonFrame = nil }
                continue
            }
            if format != .rust { rustDiagnostic = nil }
            if pythonFrame?.position != position { pythonFrame = nil }
            guard diagnostics.count < maxDiagnostics else { limited = true; break }
            diagnostics.append(CodingDiagnostic(id: position, reportedPath: path,
                entryID: resolve(path, rootPath: rootPath, allowed: allowed, basenames: basenames),
                line: row, column: column, severity: level, message: message, format: format))
        }
        return CodingDiagnosticsReport(diagnostics: diagnostics, rawOutput: output, truncated: limited)
    }

    private static func group(_ index: Int, _ match: NSTextCheckingResult, _ string: String) -> String? {
        guard let range = Range(match.range(at: index), in: string) else { return nil }
        return String(string[range])
    }

    private static func number(_ value: String?) -> Int? {
        guard let value, let count = Int(value), (1...10_000_000).contains(count) else { return nil }
        return count
    }

    private static func resolve(_ supplied: String, rootPath: String, allowed: [Data: String], basenames: [Data: [String]]) -> String? {
        guard !supplied.isEmpty, supplied.utf8.count < 4096,
              !supplied.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        var path = supplied
        if path.utf8.first == 47 {
            let prefix = rootPath.utf8.last == 47 ? rootPath : rootPath + "/"
            let bytes = Data(path.utf8), exactPrefix = Data(prefix.utf8)
            guard bytes.starts(with: exactPrefix) else { return nil }
            let relative = bytes.dropFirst(exactPrefix.count)
            path = String(decoding: relative, as: UTF8.self)
            guard path.utf8.elementsEqual(relative), ProjectFolderScope.permitted(path) else { return nil }
            return allowed[Data(relative)]
        }
        if path.utf8.starts(with: [46, 47]) { path = String(decoding: path.utf8.dropFirst(2), as: UTF8.self) }
        guard ProjectFolderScope.permitted(path) else { return nil }
        // Relative paths with directories are interpreted from the approved
        // command's working directory (its project root). No suffix guessing.
        if path.utf8.contains(47) { return allowed[CodingExactPath.key(path)] }
        guard let options = basenames[CodingExactPath.key(path)], options.count == 1 else { return nil }
        return options[0]
    }
}
