import Foundation

/// One user-selected absolute file path. Swift Character-based splitting
/// is unsuitable for descriptor walks: a slash followed by a combining mark
/// can be one grapheme while POSIX still treats its first byte as separator.
/// Keep every component exact and normalize only standard macOS aliases.
struct RawExternalPath: Sendable {
    let parts: [String]
    init?(_ url: URL) {
        guard url.isFileURL, let components = Self.absoluteParts(url.path), !components.isEmpty else { return nil }
        if components.first == "tmp" || components.first == "var" { parts = ["private"] + components }
        else { parts = components }
    }
    var path: String { "/" + parts.joined(separator: "/") }
    var leaf: String { parts[parts.count - 1] }
    var parentPath: String { "/" + parts.dropLast().joined(separator: "/") }
    var pathExtension: String { (leaf as NSString).pathExtension.lowercased() }
    func containsBlocked(_ names: Set<String>) -> Bool { parts.contains { names.contains($0.lowercased()) } }

    static func absoluteParts(_ path: String) -> [String]? {
        let words = ProjectFolderScope.rawPathParts(path)
        guard path.utf8.first == 47, !path.utf8.contains(0), words.first?.isEmpty == true,
              words.count >= 2, words.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return Array(words.dropFirst())
    }

    /// Lexical comparison of already-resolved mounted volume paths. A
    /// canonical Unicode alias must never match another recorded mount.
    static func exactContains(_ path: String, root: String) -> Bool {
        guard let chosen = absoluteParts(path), let enclosing = absoluteParts(root) else { return false }
        return chosen.map { Data($0.utf8) }.starts(with: enclosing.map { Data($0.utf8) })
    }
}
