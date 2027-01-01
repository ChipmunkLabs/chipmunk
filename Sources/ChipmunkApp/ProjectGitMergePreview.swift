import CryptoKit
import Foundation

/// Read-only textual three-way merge-file simulation. All input and command
/// files live in a private disposable repository. The command uses fixed
/// labels, stdout only, no real project content or Git metadata writes.
struct ProjectGitMergePreview: Equatable, Sendable {
    struct Region: Identifiable, Equatable, Sendable {
        let firstLine: Int
        let baseLine: Int
        let separatorLine: Int
        let lastLine: Int
        var id: Int { firstLine }
    }

    static let maximumBytes = 1 << 20
    private static let markerSize = 16
    private static let markerCharacters: [UInt8] = [60, 124, 61, 62]
    let candidate: Data
    let regions: [Region]
    let sha256: String
    var text: String { String(decoding: candidate, as: UTF8.self) }
    var clean: Bool { regions.isEmpty }

    private static var unsupported: ProjectProblem {
        ProjectProblem("A bounded, unambiguous regular-text three-way preview could not be established. Use the individual conflict stage comparisons.")
    }

    static func generate(base: Data, ours: Data, theirs: Data) async throws -> Self {
        let versions = [base, ours, theirs]
        guard versions.allSatisfy({ ProjectFolderScope.text($0) != nil && !containsReservedMarkers($0) }) else { throw unsupported }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chipmunk-merge-preview-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let named = [("base", base), ("ours", ours), ("theirs", theirs)]
        for (name, bytes) in named {
            guard FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: bytes,
                                                 attributes: [.posixPermissions: 0o600]) else { throw unsupported }
        }
        let scope = try ProjectFolderScope(directory)
        let initialized = try await ProjectProcess(executable: "/usr/bin/git", arguments: ["init", "--quiet", "--initial-branch=fixture", "--template="],
            directory: scope.url, git: true, timeout: 15, byteLimit: 32 * 1024, projectScope: scope).run()
        guard initialized.status == 0 else { throw unsupported }
        _ = try ProjectGitMetadataIdentity(root: scope)
        let args = ["--no-pager", "--git-dir=.git", "--work-tree=.", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                    "-c", "merge.conflictStyle=diff3", "merge-file", "-p", "-q", "--diff3", "--marker-size=\(markerSize)",
                    "-L", "OURS", "-L", "BASE", "-L", "THEIRS", "--", "ours", "base", "theirs"]
        func run() async throws -> ProjectProcess.Result {
            try await ProjectProcess(executable: "/usr/bin/git", arguments: args, directory: scope.url,
                                      git: true, timeout: 15, byteLimit: maximumBytes, projectScope: scope).run()
        }
        let output = try await run()
        guard (0...127).contains(output.status), output.data.count <= maximumBytes,
              String(data: output.data, encoding: .utf8) != nil, !output.data.contains(0) else { throw unsupported }
        let regions = try parse(output.data, status: output.status)
        // The private inputs are never modified and the same fixed command
        // must reproduce both candidate bytes and reported conflict count.
        for (name, bytes) in named {
            let read = try scope.read(name)
            guard Data(read.text.utf8) == bytes else { throw unsupported }
        }
        let repeated = try await run()
        guard repeated.status == output.status, repeated.data == output.data else { throw unsupported }
        for (name, bytes) in named {
            let read = try scope.read(name)
            guard Data(read.text.utf8) == bytes else { throw unsupported }
        }
        try Task.checkCancellation()
        return Self(candidate: output.data, regions: regions, sha256: SHA256.hash(data: output.data).map { String(format: "%02x", $0) }.joined())
    }

    private static func containsReservedMarkers(_ data: Data) -> Bool {
        data.split(separator: 10, omittingEmptySubsequences: false).contains { line in
            markerCharacters.contains { line.starts(with: Data(repeating: $0, count: markerSize)) }
        }
    }

    /// Parse LF-byte boundaries and the fixed labels; existing reserved input
    /// marker prefixes were rejected above. The Git exit status must match
    /// the parsed conflict count (Git saturates the return code at 127).
    private static func parse(_ data: Data, status: Int32) throws -> [Region] {
        var regions: [Region] = [], first: Int?, base: Int?, separator: Int?
        let open = String(repeating: "<", count: markerSize) + " OURS"
        let common = String(repeating: "|", count: markerSize) + " BASE"
        let middle = String(repeating: "=", count: markerSize)
        let close = String(repeating: ">", count: markerSize) + " THEIRS"
        for (offset, raw) in data.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            let bytes = raw.last == 13 ? raw.dropLast() : raw
            let line = String(decoding: bytes, as: UTF8.self), number = offset + 1
            if line == open {
                guard first == nil, base == nil, separator == nil else { throw unsupported }
                first = number
            } else if line == common {
                guard first != nil, base == nil, separator == nil else { throw unsupported }
                base = number
            } else if line == middle {
                guard first != nil, base != nil, separator == nil else { throw unsupported }
                separator = number
            } else if line == close {
                guard let start = first, let common = base, let middle = separator else { throw unsupported }
                regions.append(Region(firstLine: start, baseLine: common, separatorLine: middle, lastLine: number))
                first = nil; base = nil; separator = nil
            } else if markerCharacters.contains(where: { bytes.starts(with: Data(repeating: $0, count: markerSize)) }) {
                throw unsupported
            }
        }
        guard first == nil, base == nil, separator == nil, Int(status) == min(127, regions.count) else { throw unsupported }
        return regions
    }

    /// Human inspection only: the outer candidate Data remains unchanged.
    /// A bounded context window around a chosen exact marker range avoids
    /// rendering every source line as its own SwiftUI element.
    func excerpt(_ region: Region) -> String {
        let lines = candidate.split(separator: 10, omittingEmptySubsequences: false)
        guard regions.contains(region), region.lastLine <= lines.count else { return "" }
        let lower = max(0, region.firstLine - 4), upper = min(lines.count, region.lastLine + 3)
        return (lower..<upper).map { index in
            String(index + 1) + "  " + String(decoding: lines[index], as: UTF8.self)
        }.joined(separator: "\n")
    }
}

extension ProjectGitChanges.Conflict {
    var permitsTextSimulation: Bool {
        guard let base, let ours, let theirs else { return false }
        return ["100644", "100755"].contains(base.mode) && base.mode == ours.mode && base.mode == theirs.mode
    }
}
