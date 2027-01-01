import Foundation
import CryptoKit

/// Relative path identity is not human-oriented String comparison. Preserve
/// the original UTF-8 spelling across history, tabs, selection and archive.
enum CodingExactPath {
    static func key(_ path: String) -> Data { Data(path.utf8) }
    static func optionalKey(_ path: String?) -> Data? { path.map(key) }
    static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }
    static func contains(_ names: Set<String>, _ path: String) -> Bool {
        names.contains { $0.utf8.elementsEqual(path.utf8) }
    }
    static func detail(_ path: String) -> String {
        SHA256.hash(data: key(path)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

extension ProjectIndex.Match {
    var codingPathKey: Data { CodingExactPath.key(entry.id) }
}

extension ProjectEntry {
    var codingPathKey: Data { CodingExactPath.key(id) }
}
