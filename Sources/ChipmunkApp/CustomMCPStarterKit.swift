import ChipmunkCore
import CryptoKit
import Darwin
import Foundation

/// Exact portable starter files. The bundled script is exported as data;
/// Chipmunk never launches it or any user-supplied process.
struct CustomMCPStarterKit: Equatable, Sendable {
    enum Issue: LocalizedError, Equatable {
        case invalid, missingTemplate, unsafeDestination, exists, staging, changed, expired, needsInspection(String)
        var errorDescription: String? {
            switch self {
            case .invalid: return "Choose a valid local plugin name and an unprivileged port (1024–65535)."
            case .missingTemplate: return "The bundled synthetic starter source is missing or invalid."
            case .unsafeDestination: return "The selected parent folder is unavailable, changed or unsafe. Choose a new location."
            case .exists: return "That folder or file already exists. Choose a new folder name; nothing was overwritten."
            case .staging: return "Could not create the complete local starter kit. No existing folder was overwritten."
            case .changed: return "The reviewed starter files or selected destination changed. Prepare the export again."
            case .expired: return "The folder review expired. Choose the destination again."
            case .needsInspection(let path): return "Publication could not be verified. Nothing unknown was removed. Inspect this location before retrying: \(path)"
            }
        }
    }

    struct Entry: Equatable, Identifiable, Sendable {
        let name: String
        let bytes: Data
        var id: String { name }
        var fingerprint: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    }

    let manifest: CustomMCPManifest
    let port: Int
    let files: [Entry]
    var fingerprint: String {
        CustomMCPProfile.digest(files.map { "\($0.name):\($0.bytes.count):\($0.fingerprint)" }.joined(separator: "\n"))
    }

    static let serverName = "chipmunk-local-mcp-starter.py"
    static let manifestName = "starter.chipplugin"
    static let readmeName = "README.md"

    static func bundled(name: String, port: Int, mode: CustomMCPProtocolMode) throws -> Self {
        guard let url = Bundle.module.url(forResource: "chipmunk-local-mcp-starter", withExtension: "py") else { throw Issue.missingTemplate }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.missingTemplate }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...(64 * 1024)).contains(info.st_size),
              let source = try handle.read(upToCount: Int(info.st_size) + 1), source.count == info.st_size
        else { throw Issue.missingTemplate }
        return try make(name: name, port: port, mode: mode, source: source)
    }

    static func make(name: String, port: Int, mode: CustomMCPProtocolMode, source: Data) throws -> Self {
        guard (1024...65535).contains(port) else { throw Issue.invalid }
        guard (1...(64 * 1024)).contains(source.count), String(data: source, encoding: .utf8) != nil else { throw Issue.missingTemplate }
        let manifest: CustomMCPManifest
        do { manifest = try .init(name: name, endpoint: "http://127.0.0.1:\(port)/mcp", profiles: [], mode: mode) }
        catch { throw Issue.invalid }
        let command = "python3 \(serverName) --port \(port)" + (mode == .stateless2026 ? " --modern" : "")
        let readme = """
        # Chipmunk local plugin developer starter

        This is a disposable standard-library Python example, not an installer or a production service. Chipmunk did not launch a process, contact an account, or grant a permission.

        1. Install or choose a trusted Python 3 interpreter if needed.
        2. In this exported directory, start the example yourself:

           \(command)

        3. In Chipmunk, open Plugins → Manage custom plugins → Import .chipplugin and select \(manifestName).
        4. Review the inert local definition. Its endpoint is \(manifest.endpoint) and its protocol is \(mode.label).
        5. Discover tools, select exact arguments, and separately review each call. Project usage requires its own explicit session grants. The manifest intentionally contains no profile templates, permissions, credentials or arguments; save profiles only after discovering the exact tools.
        6. Optional: browse the synthetic resource, resource template, or prompt catalog and separately approve a read/retrieval. Nothing is automatically inserted into a chat or model.
        7. Stop the terminal process with Control-C. All example notes disappear. No account data was accessed.

        The example binds numeric IPv4 loopback, checks the exact Host, rejects every Origin and credential header, and offers only synthetic echo, create/read notes, one help resource, a template for exact in-memory note reads, and one prompt. It stores at most 32 notes in process memory. It never opens files, runs shell commands, follows a resource URL or contacts a service. Do not add secrets, expose it on a public interface, or treat this instructional server as production authorization or OS sandboxing.

        For a real plugin, own and review its code, enforce its permissions and resource limits, validate all input, and run it separately. A general executable may have the permissions of the OS account running it. Chipmunk's explicit loopback approvals do not isolate an arbitrary server.
        """
        return .init(manifest: manifest, port: port, files: [
            .init(name: serverName, bytes: source),
            .init(name: manifestName, bytes: try manifest.encoded()),
            .init(name: readmeName, bytes: Data((readme + "\n").utf8))
        ])
    }

    struct Destination: Equatable, Sendable {
        let parentPath: String
        let folderName: String
        let parentDevice: Int32
        let parentInode: UInt64
        let kitFingerprint: String
        let expires = Date().addingTimeInterval(300)
        var path: String { URL(fileURLWithPath: parentPath).appendingPathComponent(folderName, isDirectory: true).path }
    }

    /// Resolve the explicitly selected parent once for display, then retain
    /// its exact dev/inode for revalidation under a pinned descriptor.
    func prepareDestination(_ url: URL) throws -> Destination {
        guard url.isFileURL else { throw Issue.unsafeDestination }
        let name = url.lastPathComponent
        guard (1...128).contains(name.utf8.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.utf8.first != 0x2e, !name.utf8.contains(where:{[0x2f,0x5c,0x3a,0].contains($0)}),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format })
        else { throw Issue.unsafeDestination }
        let parent = try Self.resolved(url.deletingLastPathComponent().path)
        let fd = Darwin.open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unsafeDestination }
        defer { _ = Darwin.close(fd) }
        let info = try Self.directoryInfo(fd)
        try Self.requireAbsent(parent: fd, name: name)
        return .init(parentPath: parent, folderName: name, parentDevice: info.st_dev, parentInode: info.st_ino, kitFingerprint: fingerprint)
    }

    /// Publish all three reviewed files atomically into a new directory.
    /// All operations are relative to pinned parent/staging descriptors;
    /// no existing destination is followed or overwritten.
    func publish(_ destination: Destination, beforePublish: (String, String) throws -> Void = { _, _ in },
                 afterPublish: (String) throws -> Void = { _ in }) throws -> URL {
        guard destination.kitFingerprint == fingerprint else { throw Issue.changed }
        guard destination.expires > Date() else { throw Issue.expired }
        let parent = Darwin.open(destination.parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw Issue.unsafeDestination }
        defer { _ = Darwin.close(parent) }
        try Self.verifyParent(parent, destination)
        try Self.requireAbsent(parent: parent, name: destination.folderName)

        let stageName = ".chipmunk-starter-" + UUID().uuidString.lowercased()
        let stagePath = URL(fileURLWithPath: destination.parentPath).appendingPathComponent(stageName, isDirectory: true).path
        guard mkdirat(parent, stageName, 0o700) == 0 else { throw Issue.staging }
        let stage = openat(parent, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stage >= 0 else { throw Issue.needsInspection(stagePath) }
        defer { _ = Darwin.close(stage) }
        guard let stageInfo = try? Self.directoryInfo(stage) else { throw Issue.needsInspection(stagePath) }
        var published = false

        do {
            // Inherited macOS ACLs can grant access despite mode 0700.
            // Strip and verify the newly owned empty stage before creating
            // either the executable source or any manifest/readme bytes.
            guard stageInfo.st_uid == geteuid(), Self.sameEntry(parent, stageName, stageInfo),
                  try Self.entries(stage).isEmpty else { throw Issue.changed }
            _ = try PrivateDescriptorACL.enforceOwnerOnly(stage, mode: 0o700)
            for file in files { try Self.write(file, stage: stage) }
            try Self.verifyFiles(files, stage: stage)
            guard Darwin.fsync(stage) == 0 else { throw Issue.staging }
            try beforePublish(stagePath, destination.path)
            try Self.verifyParent(parent, destination)
            guard Self.sameEntry(parent, stageName, stageInfo) else { throw Issue.changed }
            try Self.verifyFiles(files, stage: stage)
            try Self.requireAbsent(parent: parent, name: destination.folderName)
            guard Darwin.renameatx_np(parent, stageName, parent, destination.folderName, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST || errno == ENOTEMPTY { throw Issue.exists }
                throw Issue.staging
            }
            published = true
            try afterPublish(destination.path)
            guard Self.sameEntry(parent, destination.folderName, stageInfo) else { throw Issue.changed }
            try Self.verifyFiles(files, stage: stage)
            try Self.verifyParent(parent, destination)
            guard Darwin.fsync(parent) == 0 else { throw Issue.staging }
            try Self.verifyParent(parent, destination)
            guard Self.sameEntry(parent, destination.folderName, stageInfo) else { throw Issue.changed }
            try Self.verifyFiles(files, stage: stage)
            return URL(fileURLWithPath: destination.path, isDirectory: true)
        } catch {
            if published { throw Issue.needsInspection(destination.path) }
            // Remove only exact known files from the still-pinned stage.
            // Preserve any changed/unknown entry for inspection; never recurse.
            guard (try? Self.verifyParent(parent, destination)) != nil,
                  Self.sameEntry(parent, stageName, stageInfo),
                  Self.cleanKnownStage(files, stage: stage, stageInfo: stageInfo, parent: parent, stageName: stageName)
            else { throw Issue.needsInspection(stagePath) }
            throw error
        }
    }

    private static func resolved(_ path: String) throws -> String {
        guard let pointer = Darwin.realpath(path, nil) else { throw Issue.unsafeDestination }
        defer { Darwin.free(pointer) }
        guard let result = String(validatingUTF8: pointer) else { throw Issue.unsafeDestination }
        return result
    }

    private static func directoryInfo(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Issue.unsafeDestination }
        return info
    }

    private static func verifyParent(_ fd: Int32, _ destination: Destination) throws {
        let info = try directoryInfo(fd)
        guard info.st_dev == destination.parentDevice, info.st_ino == destination.parentInode,
              try resolved(destination.parentPath).utf8.elementsEqual(destination.parentPath.utf8) else { throw Issue.unsafeDestination }
        var pathInfo = stat()
        guard lstat(destination.parentPath, &pathInfo) == 0, pathInfo.st_mode & S_IFMT == S_IFDIR,
              pathInfo.st_dev == info.st_dev, pathInfo.st_ino == info.st_ino else { throw Issue.unsafeDestination }
    }

    private static func requireAbsent(parent: Int32, name: String) throws {
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw Issue.exists }
        guard errno == ENOENT else { throw Issue.unsafeDestination }
    }

    private static func sameEntry(_ parent: Int32, _ name: String, _ expected: stat) -> Bool {
        var info = stat()
        return fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_dev == expected.st_dev && info.st_ino == expected.st_ino
            && info.st_mode & S_IFMT == expected.st_mode & S_IFMT
    }

    private static func write(_ entry: Entry, stage: Int32) throws {
        let fd = openat(stage, entry.name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Issue.staging }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Issue.staging }
        _ = try PrivateDescriptorACL.enforceOwnerOnly(fd, mode:0o600)
        try handle.write(contentsOf: entry.bytes)
        try handle.synchronize()
    }

    private static func entries(_ directory: Int32) throws -> Set<String> {
        // Open a new directory stream; dup would share readdir's offset
        // and make a second exact verification accidentally see no entries.
        let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard copy >= 0 else { throw Issue.staging }
        guard let stream = fdopendir(copy) else { _ = Darwin.close(copy); throw Issue.staging }
        defer { closedir(stream) }
        var result = Set<String>()
        errno = 0
        while let item = readdir(stream) {
            let name = withUnsafePointer(to: &item.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            guard let name else { throw Issue.changed }
            if name != "." && name != ".." { result.insert(name) }
            errno = 0
        }
        guard errno == 0 else { throw Issue.staging }
        return result
    }

    private static func verifyFile(_ entry: Entry, stage: Int32) throws -> stat {
        let fd = openat(stage, entry.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Issue.changed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              before.st_mode & 0o777 == 0o600, before.st_size == entry.bytes.count else { throw Issue.changed }
        try PrivateDescriptorACL.verifyOwnerOnly(fd,mode:0o600)
        guard try handle.read(upToCount: entry.bytes.count + 1) == entry.bytes else { throw Issue.changed }
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_dev == before.st_dev, after.st_ino == before.st_ino,
              after.st_size == before.st_size, after.st_mode == before.st_mode, after.st_nlink == 1,
              sameEntry(stage, entry.name, after) else { throw Issue.changed }
        try PrivateDescriptorACL.verifyOwnerOnly(fd,mode:0o600)
        return after
    }

    private static func verifyFiles(_ files: [Entry], stage: Int32) throws {
        try PrivateDescriptorACL.verifyOwnerOnly(stage,mode:0o700)
        guard try entries(stage) == Set(files.map(\.name)) else { throw Issue.changed }
        for file in files { _ = try verifyFile(file, stage: stage) }
        try PrivateDescriptorACL.verifyOwnerOnly(stage,mode:0o700)
        guard try entries(stage) == Set(files.map(\.name)) else { throw Issue.changed }
    }

    private static func cleanKnownStage(_ files: [Entry], stage: Int32, stageInfo: stat, parent: Int32, stageName: String) -> Bool {
        guard (try? PrivateDescriptorACL.verifyOwnerOnly(stage,mode:0o700)) != nil,
              let names = try? entries(stage), names.isSubset(of: Set(files.map(\.name))) else { return false }
        for item in files where names.contains(item.name) {
            guard let info = try? verifyFile(item, stage: stage), sameEntry(stage, item.name, info),
                  unlinkat(stage, item.name, 0) == 0 else { return false }
        }
        guard (try? entries(stage)) == [], sameEntry(parent, stageName, stageInfo),
              unlinkat(parent, stageName, AT_REMOVEDIR) == 0 else { return false }
        return Darwin.fsync(parent) == 0
    }
}
