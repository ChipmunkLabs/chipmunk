import ChipmunkCore
import Foundation

/// Conservative visual convenience only. The packaged harness independently
/// parses Python AST and checks the exact top-level class/direct method.
enum IsolatedPythonSuiteSuggestion {
    static func isSynchronousDeclaration(source file: ProjectFile, candidate: ProjectTestCatalog.Candidate) -> Bool {
        file.id == candidate.path && isSynchronousDeclaration(source: file, method: candidate.name, line: candidate.line)
    }

    static func isSynchronousDeclaration(source file: ProjectFile, method: String, line number: Int) -> Bool {
        guard number > 0, IsolatedPythonLimits.validIdentifier(method), method.hasPrefix("test") else { return false }
        let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.indices.contains(number - 1) else { return false }
        var line = String(lines[number - 1])
        if number == 1, line.unicodeScalars.first?.value == 0xFEFF { line.unicodeScalars.removeFirst() }
        let content = line.trimmingCharacters(in: .whitespaces)
        let pattern = #"^def[ \t]+"# + NSRegularExpression.escapedPattern(for: method) + #"[ \t]*\("#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: content, range: NSRange(content.startIndex..<content.endIndex, in: content)) != nil
    }

    static func suggest(source file: ProjectFile, candidate: ProjectTestCatalog.Candidate) -> String? {
        guard file.id == candidate.path else { return nil }
        return suggest(source: file, method: candidate.name, line: candidate.line)
    }

    /// Requires a unique matching synchronous declaration across the exact
    /// text. When present, the candidate's original physical line must match
    /// as well. A fixed worker/harness then verifies the actual Python AST.
    static func suggest(source file: ProjectFile, method: String, line number: Int? = nil) -> String? {
        guard IsolatedPythonLimits.validIdentifier(method), method.hasPrefix("test"),
              let pattern = try? NSRegularExpression(pattern: #"^def[ \t]+"# + NSRegularExpression.escapedPattern(for: method) + #"[ \t]*\("#) else { return nil }
        let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var matchingLine: Int?
        for (offset, raw) in lines.enumerated() {
            var text = String(raw)
            if offset == 0, text.unicodeScalars.first?.value == 0xFEFF { text.unicodeScalars.removeFirst() }
            let content = text.trimmingCharacters(in: .whitespaces)
            guard pattern.firstMatch(in: content, range: NSRange(content.startIndex..<content.endIndex, in: content)) != nil else { continue }
            guard matchingLine == nil else { return nil }
            matchingLine = offset + 1
        }
        guard let matchingLine, number == nil || number == matchingLine else { return nil }
        return suggestAtLine(source: file, method: method, number: matchingLine)
    }

    private static func suggestAtLine(source file: ProjectFile, method: String, number: Int) -> String? {
        guard isSynchronousDeclaration(source: file, method: method, line: number) else { return nil }
        let lines = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.indices.contains(number - 1),
              let classPattern = try? NSRegularExpression(pattern: #"^class[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*\([ \t]*(?:unittest\.)?TestCase[ \t]*\)[ \t]*:[ \t]*(?:#.*)?$"#),
              let methodPattern = try? NSRegularExpression(pattern: #"^def[ \t]+"# + NSRegularExpression.escapedPattern(for: method) + #"[ \t]*\("#) else { return nil }
        var active: String?, directIndent: String?
        for i in 0..<number {
            var line = String(lines[i])
            if i == 0, line.unicodeScalars.first?.value == 0xFEFF { line.unicodeScalars.removeFirst() }
            let indentation = String(line.prefix { $0 == " " || $0 == "\t" })
            let content = String(line.dropFirst(indentation.count))
            if content.isEmpty || content.hasPrefix("#") { continue }
            if indentation.isEmpty {
                let span = NSRange(content.startIndex..<content.endIndex, in: content)
                if let match = classPattern.firstMatch(in: content, range: span),
                   let nameRange = Range(match.range(at: 1), in: content) {
                    let name = String(content[nameRange])
                    active = IsolatedPythonLimits.validIdentifier(name) ? name : nil
                } else { active = nil }
                directIndent = nil
                continue
            }
            guard let active else { continue }
            if indentation.contains(" ") && indentation.contains("\t") { return nil }
            if directIndent == nil { directIndent = indentation }
            guard let directIndent, indentation.hasPrefix(directIndent) else { return nil }
            if i == number - 1 {
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                guard indentation == directIndent, methodPattern.firstMatch(in: content, range: range) != nil else { return nil }
                return active
            }
        }
        return nil
    }
}

