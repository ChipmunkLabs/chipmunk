import Foundation
import Darwin
import CryptoKit

struct ProjectFile: Equatable, Sendable, Identifiable {
    let id: String
    let text: String
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let modifiedSeconds: Int
    let modifiedNanos: Int
    var byteCount: Int { text.utf8.count }

    /// File identity and source versions are raw UTF-8, not Swift's
    /// canonical-equivalence String identity. The same inode/mtime after a
    /// normalization-only rename is not permission to use the old path.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.text.utf8.elementsEqual(rhs.text.utf8) &&
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.mode == rhs.mode &&
            lhs.modifiedSeconds == rhs.modifiedSeconds && lhs.modifiedNanos == rhs.modifiedNanos
    }

    func sameVersion(as other: Self) -> Bool { self == other }
}

struct ProjectFolderScope: Sendable, Equatable {
    static let maxBytes = 256 * 1024
    static let maxFiles = 12_000
    let url: URL
    private let device: dev_t
    private let inode: ino_t

    init(_ selected: URL) throws {
        guard selected.isFileURL else { throw ProjectProblem("Choose a local project folder.") }
        // Foundation can shorten /private/var to /var, which contains a
        // symlink. Use the physical spelling before enforcing O_NOFOLLOW_ANY.
        guard let canonical = realpath(selected.path, nil) else {
            throw ProjectProblem("Choose a folder that still exists on this Mac.")
        }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        guard root.path != "/", root.path != NSHomeDirectory(),
              !root.pathComponents.contains(where: { Self.privateFolders.contains($0.lowercased()) }) else {
            throw ProjectProblem("Choose a specific project folder outside private configuration directories.")
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ProjectProblem("Couldn’t open this folder. \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ProjectProblem("Check the project folder’s permissions.") }
        url = root
        device = info.st_dev
        inode = info.st_ino
    }

    private static let privateFolders: Set<String> = [
        ".git", ".ssh", ".aws", ".gnupg", ".kube", ".azure", ".config", "keychains"
    ]
    private static let skipped: Set<String> = [
        "node_modules", "build", "target", "deriveddata", "vendor", "dist", "__pycache__",
        "credentials", "credentials.json", "auth.json", "secrets.json", "secrets.yml", "secrets.yaml"
    ]
    private static let excluded: Set<String> = [
        "key", "pem", "p12", "pfx", "der", "keychain", "kdbx", "mobileprovision", "app", "bundle",
        "framework", "dmg", "ipa", "zip", "tar", "gz", "pdf", "svgz", "o", "png", "webp", "jpg", "jpeg",
        "icns", "mov", "mp4", "gif", "mp3", "a", "dylib", "db", "sqlite", "woff", "ttf", "otf", "chipbackup", "chipgitreview"
    ]

    /// Darwin treats byte 0x2f as a path separator, even when Unicode
    /// grapheme segmentation joins it to a combining scalar. Never pass
    /// such an embedded slash as one supposedly no-follow component.
    static func rawPathParts(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2f, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    static func permitted(_ path: String) -> Bool {
        let parts = Self.rawPathParts(path)
        guard parts.count <= 30, path.utf8.count < 4096 else { return false }
        for raw in parts {
            let name = raw.lowercased()
            guard !name.isEmpty, name.utf8.first != 0x2e,
                  !name.utf8.starts(with: "id_rsa".utf8), !name.utf8.starts(with: "id_ed25519".utf8),
                  !name.utf8.contains(0x5c), !name.utf8.contains(0x3a),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !skipped.contains(name), !privateFolders.contains(name),
                  !excluded.contains((name as NSString).pathExtension) else { return false }
        }
        return true
    }

    // Persist only an identity check. The project link remains the sole
    // source of a folder path when a scheduled file is reopened.
    var identity: Data {
        Data(SHA256.hash(data: Data("\(device):\(inode):\(url.path)".utf8)))
    }

    /// macOS APFS can open a different raw spelling (case or Unicode
    /// normalization) as the same inode. Verify the stored pathname from the
    /// opened descriptor, not just the String supplied to openat(). The
    /// selected root was resolved physically once at initialization.
    static func descriptorMatchesPath(_ fd: Int32, absolute: String) -> Bool {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBytes { bytes -> Int32 in
            guard let base = bytes.baseAddress else { return -1 }
            return fcntl(fd, F_GETPATH, base)
        }
        guard result == 0, let end = buffer.firstIndex(of: 0), end > 0 else { return false }
        func physicalAlias<C: Collection>(_ raw: C) -> Data where C.Element == UInt8 {
            let bytes = Data(raw)
            let temp = Data("/tmp".utf8), varPath = Data("/var".utf8)
            if bytes == temp || bytes == varPath || bytes.starts(with: Data("/tmp/".utf8)) || bytes.starts(with: Data("/var/".utf8)) {
                return Data("/private".utf8) + bytes
            }
            return bytes
        }
        return physicalAlias(buffer.prefix(end)) == physicalAlias(absolute.utf8)
    }

    func absoluteSourcePath(_ relative: String) -> String { url.path + "/" + relative }
    func absoluteParentPath(_ relative: String) -> String {
        let parent = Self.rawPathParts(relative).dropLast().joined(separator: "/")
        return parent.isEmpty ? url.path : absoluteSourcePath(parent)
    }

    func openRoot() throws -> Int32 {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, device == info.st_dev, inode == info.st_ino else {
            if fd >= 0 { close(fd) }
            throw ProjectProblem("The selected folder changed or was moved. Choose it again.")
        }
        return fd
    }

    func withParent<T>(_ path: String, _ work: (Int32, String) throws -> T) throws -> T {
        guard Self.permitted(path), let name = Self.rawPathParts(path).last else {
            throw ProjectProblem("Choose a supported source or text file in this project.")
        }
        var fd = try openRoot()
        defer { close(fd) }
        for component in Self.rawPathParts(path).dropLast() {
            let child = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            var info = stat()
            guard child >= 0, fstat(child, &info) == 0, info.st_dev == device else {
                if child >= 0 { close(child) }
                throw ProjectProblem("A parent folder changed or is a link.")
            }
            close(fd)
            fd = child
        }
        return try work(fd, String(name))
    }

    func missing(_ path: String) -> Bool {
        guard Self.permitted(path), var fd = try? openRoot() else { return false }
        defer { close(fd) }
        let parts = Self.rawPathParts(path)
        for (i, part) in parts.enumerated() {
            if i == parts.count - 1 {
                var info = stat()
                return fstatat(fd, String(part), &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
            }
            let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 { return errno == ENOENT }
            close(fd)
            fd = next
        }
        return false
    }

    func read(_ path: String) throws -> ProjectFile {
        try read(path, afterPreview: nil)
    }

    /// Explicitly bounded source preview for paged local discovery.
    func read(_ path: String, byteLimit: Int) throws -> ProjectFile {
        try read(path, byteLimit: byteLimit, afterPreview: nil)
    }

    /// Verify the actual reachable parent/leaf again after the pinned read,
    /// so a directory moved out of the selected root cannot supply a stale
    /// source preview. The test seam is never passed by production callers.
    func read(_ path: String, byteLimit: Int = Self.maxBytes, afterPreview: (() throws -> Void)?) throws -> ProjectFile {
        let captured = try withParent(path) { parent, name -> (ProjectFile, stat, stat) in
            let file = try read(parent: parent, name: name, path: path, byteLimit: byteLimit)
            var parentInfo = stat(), leafInfo = stat()
            guard fstat(parent, &parentInfo) == 0,
                  fstatat(parent, name, &leafInfo, AT_SYMLINK_NOFOLLOW) == 0,
                  leafInfo.st_dev == file.device, leafInfo.st_ino == file.inode,
                  leafInfo.st_nlink == 1, leafInfo.st_mode == file.mode, leafInfo.st_size == file.byteCount,
                  leafInfo.st_mtimespec.tv_sec == file.modifiedSeconds,
                  leafInfo.st_mtimespec.tv_nsec == file.modifiedNanos else {
                throw ProjectProblem("The source location changed during preview.")
            }
            return (file, parentInfo, leafInfo)
        }
        try afterPreview?()
        let valid = try withParent(path) { parent, name -> Bool in
            var p = stat(), leaf = stat()
            guard fstat(parent, &p) == 0, p.st_dev == captured.1.st_dev, p.st_ino == captured.1.st_ino,
                  fstatat(parent, name, &leaf, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
            let old = captured.2
            return leaf.st_dev == old.st_dev && leaf.st_ino == old.st_ino &&
                leaf.st_mode == old.st_mode && leaf.st_nlink == old.st_nlink && leaf.st_size == old.st_size &&
                leaf.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec && leaf.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec &&
                leaf.st_ctimespec.tv_sec == old.st_ctimespec.tv_sec && leaf.st_ctimespec.tv_nsec == old.st_ctimespec.tv_nsec
        }
        guard valid else { throw ProjectProblem("The source parent or file changed after the preview. Review a fresh source.") }
        return captured.0
    }

    func read(parent: Int32, name: String, path: String, byteLimit: Int = Self.maxBytes, afterRead: (() throws -> Void)? = nil) throws -> ProjectFile {
        guard (1...Self.maxBytes).contains(byteLimit) else { throw ProjectProblem("Invalid local text read limit.") }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ProjectProblem("The file is missing or is a link. Refresh the project.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_dev == device, info.st_size >= 0, info.st_size <= byteLimit else {
            throw ProjectProblem("Choose a regular text file up to \(byteLimit) bytes, without links.")
        }
        // Default previews retain the existing extra-byte guard. A small
        // explicit discovery budget never reads beyond the requested cap.
        // The descriptor and reachable leaf are still checked below.
        let bytes = try handle.read(upToCount: byteLimit == Self.maxBytes ? byteLimit + 1 : byteLimit) ?? Data()
        try afterRead?()
        // Recheck both the open descriptor and currently reachable leaf.
        // This catches same-size in-place writes, replacement/rename and
        // permission/link changes during the preview. atime is intentionally
        // excluded; reading the file itself may update it.
        var after = stat(), reachable = stat()
        func matches(_ current: stat) -> Bool {
            current.st_dev == info.st_dev && current.st_ino == info.st_ino &&
            current.st_size == info.st_size && current.st_mode == info.st_mode &&
            current.st_uid == info.st_uid && current.st_gid == info.st_gid &&
            current.st_nlink == info.st_nlink && current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec &&
            current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec &&
            current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec &&
            current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec
        }
        guard fstat(fd, &after) == 0, matches(after),
              fstatat(parent, name, &reachable, AT_SYMLINK_NOFOLLOW) == 0, matches(reachable),
              bytes.count == info.st_size, let text = Self.text(bytes) else {
            throw ProjectProblem("This file changed during the preview, contains a private key or isn’t UTF-8 text.")
        }
        return ProjectFile(id: path, text: text, device: info.st_dev, inode: info.st_ino, mode: info.st_mode,
                           modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec)
    }

    /// Foundation's failable UTF-8 initializers strip an initial BOM.
    /// For filesystem/Git names this could alias a different physical path.
    /// Preserve the raw bytes exactly and reject every invalid sequence.
    static func exactUTF8<C: Collection>(_ bytes: C) -> String? where C.Element == UInt8 {
        let value = String(decoding: bytes, as: UTF8.self)
        guard value.utf8.elementsEqual(bytes) else { return nil }
        return value
    }

    static func text(_ data: Data) -> String? {
        guard data.count <= maxBytes, !data.contains(0), let value = exactUTF8(data),
              Data(value.utf8) == data, !value.contains("PRIVATE KEY-----") else { return nil }
        return value
    }

    /// Bounded descriptor-based root manifest discovery; never traverses
    /// nested directories or accepts links, hidden files or private paths.
    func topLevelTextCandidates(extensions: Set<String>) throws -> [String] {
        let fd = try openRoot()
        guard let listing = fdopendir(fd) else { close(fd); throw ProjectProblem("Couldn’t inspect root manifests.") }
        defer { closedir(listing) }
        var result = [String](), seen = 0
        while true {
            errno = 0
            guard let entry = readdir(listing) else {
                if errno != 0 { throw ProjectProblem("Couldn’t finish inspecting root manifests.") }
                break
            }
            seen += 1
            guard seen <= 4_096 else { throw ProjectProblem("Too many root entries to select a manifest safely.") }
            let count = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: entry.pointee.d_name, { bytes in
                Self.exactUTF8(bytes.prefix(count))
            }), Self.permitted(name), extensions.contains((name as NSString).pathExtension.lowercased()) else { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_dev == device,
                  info.st_size <= Self.maxBytes else { continue }
            if (try? read(parent: fd, name: name, path: name)) != nil { result.append(name) }
        }
        return result.sorted()
    }

    struct Listing: Sendable {
        var paths = [String]()
        var partial = false
        var nestedRepositories = 0
    }

    func list(excludingNestedRepositories: Bool = false) throws -> Listing {
        var output = Listing()
        var seen = 0
        func walk(_ fd: Int32, _ prefix: String) throws {
            guard let dir = fdopendir(fd) else { close(fd); output.partial = true; return }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                try Task.checkCancellation()
                seen += 1
                if seen > 40_000 || output.paths.count >= Self.maxFiles { output.partial = true; break }
                let count = Int(entry.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: entry.pointee.d_name, { bytes in
                    Self.exactUTF8(bytes.prefix(count))
                }), Self.permitted(prefix + name) else { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == device else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if child >= 0 {
                        if excludingNestedRepositories {
                            var marker = stat()
                            if fstatat(child, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 {
                                output.nestedRepositories += 1; close(child); continue
                            }
                            if errno != ENOENT { output.partial = true; close(child); continue }
                        }
                        try walk(child, prefix + name + "/")
                    } else { output.partial = true }
                case S_IFREG:
                    if info.st_nlink == 1 && info.st_size <= Self.maxBytes { output.paths.append(prefix + name) }
                default: continue
                }
            }
        }
        try walk(openRoot(), "")
        output.paths.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return output
    }
}
