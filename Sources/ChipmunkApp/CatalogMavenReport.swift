import Foundation
import CryptoKit
import Darwin

/// One conventional class-specific Surefire report, derived only from the
/// owner-reviewed Java declaration and the exact fixed Maven selector.
/// No directory glob, report recursion, model disclosure or external XML
/// entity resolution. Test evidence is still observational, not attestation.
struct CatalogMavenReportPlan: Equatable, Sendable {
    let relativePath: String
    let className: String
    let method: String
    private let directories: [String]
    private let leaf: String
    static let maxBytes = 256 * 1024

    init?(source: ProjectFile, method: String) {
        guard let qualified = CatalogJavaType.qualifiedClass(in: source),
              (1...128).contains(method.utf8.count),
              method.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil,
              ProjectFolderScope.permitted(source.id) else { return nil }
        let parts = ProjectFolderScope.rawPathParts(source.id)
        let matches = parts.indices.filter { i in
            i + 3 < parts.count && Array(parts[i...i+2]) == ["src", "test", "java"]
        }
        guard matches.count == 1, let start = matches.first else { return nil }
        let folders = Array(parts.prefix(start)) + ["target", "surefire-reports"]
        let file = "TEST-" + qualified + ".xml"
        guard file.utf8.count <= 255 else { return nil }
        directories = folders; leaf = file
        relativePath = (folders + [file]).joined(separator: "/")
        className = qualified; self.method = method
    }

    fileprivate struct Stamp: Equatable, Sendable {
        let device: dev_t, inode: ino_t, size: off_t
        let modifiedSeconds: Int, modifiedNanos: Int, changedSeconds: Int, changedNanos: Int
        let mode: mode_t
        let digest: Data
        init(_ info: stat, data: Data) {
            device = info.st_dev; inode = info.st_ino; size = info.st_size; mode = info.st_mode
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec; changedNanos = info.st_ctimespec.tv_nsec
            digest = Data(SHA256.hash(data: data))
        }
    }
    struct Before: Sendable {
        fileprivate let state: Baseline
    }
    fileprivate enum Baseline: Sendable {
        case missing, unavailable, present(Stamp)
    }
    fileprivate enum Snapshot: Sendable {
        case missing, unavailable, present(Stamp, Data)
    }
    private enum Absent: Error { case missing }

    private func parent(in scope: ProjectFolderScope) throws -> Int32 {
        var fd = try scope.openRoot()
        var rootInfo = stat()
        guard fstat(fd, &rootInfo) == 0 else { close(fd); throw ProjectProblem("Could not pin test report root.") }
        for name in directories {
            let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let failure = errno
            close(fd)
            if next < 0 {
                if failure == ENOENT { throw Absent.missing }
                throw ProjectProblem("Test report path is not a stable local directory.")
            }
            var info = stat()
            guard fstat(next, &info) == 0, info.st_dev == rootInfo.st_dev,
                  info.st_mode & S_IFMT == S_IFDIR else { close(next); throw ProjectProblem("Test report directory changed.") }
            fd = next
        }
        return fd
    }
    private func sameMetadata(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode &&
        a.st_nlink == b.st_nlink && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
    private func snapshot(in scope: ProjectFolderScope) -> Snapshot {
        do {
            let folder = try parent(in: scope)
            defer { close(folder) }
            let fd = openat(folder, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 { return errno == ENOENT ? .missing : .unavailable }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var initial = stat(), folderInfo = stat()
            guard fstat(folder, &folderInfo) == 0, fstat(fd, &initial) == 0,
                  initial.st_mode & S_IFMT == S_IFREG, initial.st_nlink == 1,
                  initial.st_dev == folderInfo.st_dev, initial.st_size > 0,
                  initial.st_size <= Self.maxBytes else { return .unavailable }
            let bytes = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
            var after = stat(), current = stat(), newFolder = stat()
            let reachable = try parent(in: scope)
            defer { close(reachable) }
            guard fstat(reachable, &newFolder) == 0, newFolder.st_dev == folderInfo.st_dev,
                  newFolder.st_ino == folderInfo.st_ino, fstat(fd, &after) == 0,
                  fstatat(reachable, leaf, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  sameMetadata(initial, after), sameMetadata(after, current), bytes.count == initial.st_size else { return .unavailable }
            return .present(Stamp(after, data: bytes), bytes)
        } catch Absent.missing { return .missing }
        catch { return .unavailable }
    }
    func before(in scope: ProjectFolderScope) -> Before {
        // Retain only the stamp, not the previous report's raw bytes.
        switch snapshot(in: scope) {
        case .missing: return .init(state: .missing)
        case .unavailable: return .init(state: .unavailable)
        case .present(let stamp, _): return .init(state: .present(stamp))
        }
    }
    func freshNamedCount(after before: Before, in scope: ProjectFolderScope, actualExit: Int32) -> Int? {
        guard case .present(let afterStamp, let bytes) = snapshot(in: scope) else { return nil }
        switch before.state {
        case .unavailable: return nil
        case .present(let old): guard old != afterStamp else { return nil }
        case .missing: break
        }
        guard let evidence = Self.parse(bytes, className: className, method: method),
              evidence.count > 0, actualExit != 0 || evidence.failures == 0 else { return nil }
        return evidence.count
    }

    private final class ReportDelegate: NSObject, XMLParserDelegate {
        let expectedClass: String, method: String
        var depth = 0, rootSeen = false, rootClosed = false, invalid = false
        var matching = false, skipped = false, failed = false, count = 0, failures = 0
        init(className: String, method: String) { self.expectedClass = className; self.method = method }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String : String] = [:]) {
            depth += 1
            if depth == 1 {
                guard !rootSeen, name == "testsuite" else { invalid = true; parser.abortParsing(); return }
                rootSeen = true
            } else if depth == 2 && name == "testcase" {
                matching = attributes["classname"] == expectedClass && attributes["name"] == method
                skipped = false; failed = false
            } else if depth == 3 && matching {
                if name == "skipped" { skipped = true }
                if name == "failure" || name == "error" { failed = true }
            }
            if depth > 32 { invalid = true; parser.abortParsing() }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if depth == 2 && name == "testcase" {
                if matching && !skipped { count += 1; if failed { failures += 1 } }
                matching = false; skipped = false; failed = false
            }
            if depth == 1 && name == "testsuite" { rootClosed = true }
            depth -= 1
        }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
            invalid = true; parser.abortParsing(); return nil
        }
    }
    static func parse(_ data: Data, className: String, method: String) -> (count: Int, failures: Int)? {
        guard (1...maxBytes).contains(data.count), let text = String(data: data, encoding: .utf8),
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        let delegate = ReportDelegate(className: className, method: method)
        parser.delegate = delegate
        guard parser.parse(), delegate.rootSeen, delegate.rootClosed, !delegate.invalid, delegate.depth == 0,
              delegate.count <= 1000 else { return nil }
        return (delegate.count, delegate.failures)
    }
}

extension ProjectProcess {
    var reviewedMavenReport: CatalogMavenReportPlan? {
        guard let source = reviewedCheckSource, let method = reviewedCheckName,
              let plan = CatalogMavenReportPlan(source: source, method: method),
              arguments.last == "-Dtest=" + plan.className + "#" + method else { return nil }
        return plan
    }
}
