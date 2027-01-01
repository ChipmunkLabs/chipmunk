import Foundation

/// Conservative C# source-file/class/namespace heuristic for an exact
/// VSTest selector. Unsupported declarations remain unavailable rather than
/// silently broadening to a substring filter.
enum CatalogCSharpType {
    static func className(from path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard (path as NSString).pathExtension.lowercased() == "cs", (1...128).contains(name.utf8.count),
              name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil else { return nil }
        return name
    }
    static func qualifiedClass(in source: ProjectFile) -> String? {
        guard let basename = className(from: source.id), source.byteCount <= ProjectTestCatalog.maxFileBytes else { return nil }
        let text = source.text, range = NSRange(text.startIndex..<text.endIndex, in: text)
        let pattern = #"(?m)^[ \t]*(?:(?:public|internal|private|protected|partial|sealed|abstract|static|new)[ \t]+)*class[ \t]+"#
            + NSRegularExpression.escapedPattern(for: basename) + #"\b"#
        guard let classes = try? NSRegularExpression(pattern: pattern), classes.numberOfMatches(in: text, range: range) == 1,
              let namespaces = try? NSRegularExpression(pattern: #"(?m)^[ \t]*namespace[ \t]+([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)[ \t]*(?:[;{]|$)"#),
              let starts = try? NSRegularExpression(pattern: #"(?m)^[ \t]*namespace\b"#) else { return nil }
        let matches = namespaces.matches(in: text, range: range)
        guard matches.count <= 1, starts.numberOfMatches(in: text, range: range) == matches.count else { return nil }
        if let first = matches.first, let name = Range(first.range(at: 1), in: text) {
            let full = String(text[name]) + "." + basename
            return full.utf8.count <= 256 ? full : nil
        }
        return basename
    }
}
