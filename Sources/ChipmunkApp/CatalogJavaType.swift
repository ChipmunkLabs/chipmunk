import Foundation

/// Conservative Java filename/package selector for reviewed catalog checks.
/// This is a bounded declaration heuristic, not a Java parser. Refuse absent
/// or ambiguous type/package lines instead of substituting a broad filter.
enum CatalogJavaType {
    static func className(from path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard (path as NSString).pathExtension.lowercased() == "java",
              (1...128).contains(name.utf8.count),
              name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil else { return nil }
        return name
    }
    static func qualifiedClass(in source: ProjectFile) -> String? {
        guard let basename = className(from: source.id), source.byteCount <= ProjectTestCatalog.maxFileBytes else { return nil }
        let text = source.text
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let classPattern = #"(?m)^[ \t]*(?:(?:public|final|abstract|sealed|non-sealed|strictfp)[ \t]+)*class[ \t]+"#
            + NSRegularExpression.escapedPattern(for: basename) + #"\b"#
        guard let classRegex = try? NSRegularExpression(pattern: classPattern), classRegex.numberOfMatches(in: text, range: range) == 1,
              let packageRegex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*package[ \t]+([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*;"#),
              let packageStart = try? NSRegularExpression(pattern: #"(?m)^[ \t]*package\b"#) else { return nil }
        let packages = packageRegex.matches(in: text, range: range)
        guard packages.count <= 1, packageStart.numberOfMatches(in: text, range: range) == packages.count else { return nil }
        if let first = packages.first, let name = Range(first.range(at: 1), in: text) {
            let full = String(text[name]) + "." + basename
            return full.utf8.count <= 256 ? full : nil
        }
        return basename
    }
}
