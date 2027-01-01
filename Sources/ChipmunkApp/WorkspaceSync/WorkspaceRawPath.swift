import Foundation

/// POSIX separators are bytes, not Swift extended grapheme clusters. A slash
/// followed by a combining scalar must still be a distinct path component;
/// otherwise openat(O_NOFOLLOW) could be passed an intermediate slash and
/// follow an unreviewed symlink. Never normalize opaque path bytes.
enum WorkspaceRawPath {
    static func starts(_ value: String, with prefix: String) -> Bool { value.utf8.starts(with: prefix.utf8) }
    static func hasExactValue(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }

    static func normalizedAbsolute(_ value: String) -> String? {
        guard value.utf8.first == 47 else { return nil }
        let parts = value.utf8.split(separator: 47)
        guard !parts.isEmpty, parts.count <= 128,
              parts.allSatisfy({ !$0.elementsEqual([46]) && !$0.elementsEqual([46, 46]) && !$0.contains(0) && $0.count <= 255 }) else { return nil }
        var path = "/" + parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
        if hasExactValue(path, "/var") || starts(path, with: "/var/") || hasExactValue(path, "/tmp") || starts(path, with: "/tmp/") {
            path = "/private" + path
        }
        return path
    }

    static func components(_ value: String, droppingPrefixBytes: Int = 0) -> [String] {
        value.utf8.dropFirst(droppingPrefixBytes).split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
    }

    static func safeVisibleRelative(_ path: String) -> Bool {
        let parts = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
        return !path.isEmpty && path.utf8.count < 4096 && parts.count <= 30 &&
            !parts.contains(where: { $0.isEmpty || $0.first == 46 }) &&
            !path.utf8.contains(92) && !path.utf8.contains(58) &&
            !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    static func safeBranch(_ branch: String) -> Bool {
        !branch.isEmpty && branch.utf8.count <= 256 && branch.utf8.first != 47 && !branch.utf8.contains(92) &&
        !branch.utf8.contains(58) && !branch.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) &&
        !branch.utf8.split(separator: 47, omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0.elementsEqual([46]) || $0.elementsEqual([46, 46]) })
    }
}
