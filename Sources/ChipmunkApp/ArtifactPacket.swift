import Foundation
import CryptoKit
import Darwin
import UniformTypeIdentifiers

/// A reviewed local document collection, not a project/account export.
/// The only identities in the envelope are packet-local ordinal numbers.
struct ArtifactPacket: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        var id: Int { number }
        let number: Int
        let document: ArtifactPortableCopy
        let related: [Int]
    }

    enum Issue: String, LocalizedError {
        case count = "Choose two to twenty distinct artifacts for this packet."
        case format = "This packet is damaged, unsupported, or contains invalid document references."
        case size = "This packet exceeds 16 MB. Choose fewer artifacts or omit saved versions/source notes."
        case changed = "A selected artifact changed after this preview. Reopen the packet editor before exporting."
        case busy = "Finish saving artifact changes and reviewing pending suggestions before importing."
        case storage = "Couldn’t import the packet. No existing or new artifacts were changed."
        var errorDescription: String? { rawValue }
    }

    static let maximum = 16 * 1024 * 1024
    static let maximumItems = 20
    static let contentType = UTType(filenameExtension: "chippacket") ?? .data
    private static let header = Data("ChipmunkPacket1\n".utf8)
    let version: Int
    let entries: [Entry]

    init(items: [Artifact], includeHistory: Bool, includeSources: Bool, includeLinks: Bool) throws {
        guard (2...Self.maximumItems).contains(items.count), Set(items.map(\.id)).count == items.count else { throw Issue.count }
        guard items.allSatisfy(\.validForStorage) else { throw Issue.format }
        version = 1
        let numbers = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset + 1) })
        entries = items.enumerated().map { index, item in
            Entry(number: index + 1,
                  document: ArtifactPortableCopy(item, includeHistory: includeHistory, includeSources: includeSources),
                  related: includeLinks ? item.relatedIDs.compactMap { numbers[$0] } : [])
        }
        try validate()
    }

    var revisionCount: Int { entries.reduce(0) { $0 + $1.document.revisions.count } }
    var sourceCount: Int { entries.reduce(0) { $0 + $1.document.sources.count } }
    var linkCount: Int { entries.reduce(0) { $0 + $1.related.count } }

    var summary: String {
        "\(entries.count) artifacts · \(revisionCount) \(revisionCount == 1 ? "version" : "versions") · \(sourceCount) source \(sourceCount == 1 ? "copy" : "copies") · \(linkCount) internal \(linkCount == 1 ? "link" : "links")"
    }

    /// Cap logical text bytes before encoding an archive, then enforce actual
    /// serialized bytes too. No unbounded nested files or decompression.
    func validate() throws {
        guard version == 1, (2...Self.maximumItems).contains(entries.count),
              entries.map(\.number) == Array(1...entries.count) else { throw Issue.format }
        var logicalBytes = 0
        for entry in entries {
            do { try entry.document.validate() }
            catch { throw Issue.format }
            guard entry.related.count <= ArtifactMetadata.maxLinks,
                  Set(entry.related).count == entry.related.count,
                  entry.related.allSatisfy({ (1...entries.count).contains($0) && $0 != entry.number }) else { throw Issue.format }
            let copy = entry.document
            logicalBytes += copy.title.utf8.count + copy.body.utf8.count + copy.language.utf8.count
            for version in copy.revisions {
                logicalBytes += version.title.utf8.count + version.body.utf8.count + version.label.utf8.count
            }
            for source in copy.sources { logicalBytes += source.title.utf8.count + source.text.utf8.count }
            guard logicalBytes <= Self.maximum else { throw Issue.size }
        }
    }

    func newArtifacts() throws -> [Artifact] {
        try validate()
        var items = try entries.map { try $0.document.newArtifact() }
        let numbers = Dictionary(uniqueKeysWithValues: zip(entries.map(\.number), items.map(\.id)))
        for index in items.indices where !entries[index].related.isEmpty {
            let links = entries[index].related.compactMap { numbers[$0] }
            guard links.count == entries[index].related.count else { throw Issue.format }
            items[index].metadata = ArtifactMetadata(related: links)
        }
        guard Set(items.map(\.id)).count == items.count, items.allSatisfy(\.validForStorage) else { throw Issue.format }
        return items
    }

    /// Integrity is for accidental corruption, not a signature or origin
    /// guarantee. Every imported field remains data and cannot run actions.
    func write(to url: URL) throws {
        guard url.isFileURL else { throw Issue.format }
        try validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = try encoder.encode(self)
        var bytes = Self.header
        bytes.append(contentsOf: SHA256.hash(data: payload))
        guard payload.count + bytes.count <= Self.maximum else { throw Issue.size }
        bytes.append(payload)
        try PrivateFile.write(bytes, to: url)
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Issue.format }
        // Accept only the system /var and /tmp aliases, not arbitrary symlink
        // traversal in a packet path selected by the owner.
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Issue.format }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw Issue.format }
        guard info.st_size <= maximum else { throw Issue.size }
        let bytes = try file.read(upToCount: maximum + 1) ?? Data()
        let offset = header.count + SHA256.byteCount
        guard bytes.count <= maximum else { throw Issue.size }
        guard bytes.count > offset, bytes.starts(with: header) else { throw Issue.format }
        let payload = Data(bytes.dropFirst(offset))
        guard SHA256.hash(data: payload).elementsEqual(bytes[header.count..<offset]),
              let packet = try? PropertyListDecoder().decode(Self.self, from: payload) else { throw Issue.format }
        try packet.validate()
        return packet
    }
}
