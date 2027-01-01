import Foundation
import CryptoKit
import Darwin
import UniformTypeIdentifiers

/// Data-only reusable prompt/skill text. Never loads code, sibling files,
/// tool definitions, variable values, account identity or permissions.
struct PromptRecipePack: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let name: String
        let body: String
        var template: PromptTemplate { .init(id: UUID(), name: name, body: body) }
        var valid: Bool {
            template.valid && !body.unicodeScalars.contains { scalar in
                CharacterSet.controlCharacters.contains(scalar) && scalar != "\t" && scalar != "\n" && scalar != "\r"
            }
        }
    }
    enum Issue: String, LocalizedError {
        case format = "This isn't a valid, data-only Chipmunk prompt pack or a UTF-8 SKILL.md file."
        case size = "Choose up to 20 prompts, each up to 16 KiB."
        case changed = "The saved prompt collection changed. Close and review a fresh collection."
        case duplicate = "Use a unique valid name for every selected prompt; existing prompts are never overwritten."
        case destination = "Choose a new, ordinary .chipprompt file outside the active library. Existing files are not overwritten."
        var errorDescription: String? { rawValue }
    }
    static let maximumEntries = 20
    static let maximumBytes = 384 * 1024
    private static let header = Data("CHIPMUNK-PROMPT-PACK-1\n".utf8)
    static let contentType = UTType(filenameExtension: "chipprompt") ?? .data
    let entries: [Entry]

    init(entries: [Entry]) throws {
        self.entries = entries
        try validate()
    }
    init(templates: [PromptTemplate]) throws {
        try self.init(entries: templates.map { Entry(name: $0.name, body: $0.body) })
    }

    private func validate() throws {
        guard (1...Self.maximumEntries).contains(entries.count), entries.allSatisfy(\.valid) else { throw Issue.size }
        let keys = entries.map { $0.template.key }
        guard Set(keys).count == keys.count else { throw Issue.duplicate }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        var bytes = Self.header
        bytes.append(contentsOf: SHA256.hash(data: data))
        bytes.append(data)
        guard bytes.count <= Self.maximumBytes else { throw Issue.size }
        return bytes
    }
    static func decode(_ data: Data) throws -> Self {
        let start = Self.header.count + SHA256.byteCount
        guard data.count <= maximumBytes, data.count > start, data.starts(with: header) else { throw Issue.format }
        let payload = Data(data.dropFirst(start))
        guard SHA256.hash(data: payload).elementsEqual(data[header.count..<start]),
              let value = try? PropertyListDecoder().decode(Self.self, from: payload) else { throw Issue.format }
        try value.validate()
        return value
    }

    /// The user explicitly chooses one file. Accept only ordinary regular
    /// files with no symlink ancestors or hard links. Recognizable secret
    /// directories are never used as recipe sources.
    private static func safePath(_ url: URL) throws -> RawExternalPath {
        let blocked = Set([".ssh", ".aws", ".gnupg", ".kube", ".azure", ".git", ".env", "keychains"])
        guard let path = RawExternalPath(url), !path.containsBlocked(blocked) else { throw Issue.format }
        return path
    }
    static func read(_ url: URL) throws -> Self {
        let path = try safePath(url)
        let skill = path.leaf == "SKILL.md"
        guard skill || path.pathExtension == "chipprompt" else { throw Issue.format }
        let fd = open(path.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Issue.format }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = skill ? PromptTemplate.maxBodyBytes : maximumBytes
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit else { throw Issue.size }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Issue.size }
        if skill {
            // No frontmatter or script interpretation. The complete source
            // is explicitly presented as ordinary editable draft text.
            guard let body = String(data: data, encoding: .utf8) else { throw Issue.format }
            let seed = path.parts.dropLast().last ?? ""
            let name = seed.isEmpty ? "Imported skill" : String(seed.prefix(40))
            let candidate = Entry(name: "Skill: " + name, body: body)
            return try .init(entries: [candidate.valid ? candidate : .init(name: "Imported skill", body: body)])
        }
        return try decode(data)
    }

    /// Publish a new file only; the final rename is descriptor-relative and
    /// exclusive, so a concurrent destination or link is never overwritten.
    func write(to url: URL) throws {
        let path = try Self.safePath(url)
        guard path.pathExtension == "chipprompt" else { throw Issue.destination }
        let parentPath = path.parentPath, leaf = path.leaf
        let parent = open(parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard parent >= 0 else { throw Issue.destination }
        defer { close(parent) }
        let bytes = try encoded()
        let temporary = ".chip-prompt-\(UUID().uuidString).tmp"
        let fd = openat(parent, temporary, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Issue.destination }
        defer { _ = unlinkat(parent, temporary, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard renameatx_np(parent, temporary, parent, leaf, UInt32(RENAME_EXCL)) == 0 else { throw Issue.destination }
    }

    static func exact(_ lhs: [PromptTemplate], _ rhs: [PromptTemplate]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { a, b in
            a.id == b.id && a.name.utf8.elementsEqual(b.name.utf8) && a.body.utf8.elementsEqual(b.body.utf8)
        }
    }
}

/// Captured exact local collection and reviewed imported names/text. All
/// entries are appended with fresh IDs in one transaction, or none are.
struct PromptRecipeImportPlan {
    let baseline: [PromptTemplate]
    let entries: [PromptRecipePack.Entry]
    func additions(current: [PromptTemplate]) throws -> [PromptTemplate] {
        guard PromptRecipePack.exact(baseline, current) else { throw PromptRecipePack.Issue.changed }
        let pack = try PromptRecipePack(entries: entries)
        guard current.count + pack.entries.count <= PromptTemplate.maxCount else { throw PromptRecipePack.Issue.size }
        let additions = pack.entries.map(\.template)
        let keys = (current + additions).map(\.key)
        guard Set(keys).count == keys.count else { throw PromptRecipePack.Issue.duplicate }
        return additions
    }
}
