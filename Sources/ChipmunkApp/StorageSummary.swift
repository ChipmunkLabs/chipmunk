import Foundation
import Darwin

/// Metadata only: never reads a conversation, a secret, a project folder or
/// external backup. Directory descriptors prevent traversal through symlinks.
struct StorageSummary: Equatable, Sendable {
    enum Category: String, CaseIterable, Sendable {
        case chats = "Chats and drafts", agents = "MiniChips", artifacts = "Artifacts"
        case schedules = "Schedule and results", activity = "Activity and device records"
        case restored = "Other restored libraries", other = "Other library files"
    }

    struct ChatFile: Equatable, Sendable, Identifiable {
        let id: String
        let bytes: Int64
    }
    static let largestChatLimit = 50
    var largestChats: [ChatFile] = []
    var measuredChatFiles = 0

    var bytes: [Category: Int64] = [:]
    var skipped = 0
    var partial = false
    var total: Int64 { bytes.values.reduce(0, +) }

    static func scan(_ root: URL) -> Self {
        var result = Self()
        // macOS uses /var and /tmp as system aliases to /private. Accept
        // only these known aliases; refuse all other redirected ancestors
        // as well as links at or below the app's library location.
        let path = (root.path.hasPrefix("/var/") || root.path.hasPrefix("/tmp/"))
            ? "/private" + root.path : root.path
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { result.partial = true; return result }
        defer { close(fd) }
        var budget = 50_000
        result.visit(fd, path: [], budget: &budget)
        return result
    }

    private mutating func visit(_ fd: Int32, path: [String], budget: inout Int) {
        guard path.count < 24, budget > 0 else { partial = true; return }
        let duplicate = dup(fd)
        guard duplicate >= 0 else { partial = true; return }
        guard let list = fdopendir(duplicate) else { close(duplicate); partial = true; return }
        defer { closedir(list) }
        while budget > 0 {
            errno = 0
            guard let item = readdir(list) else { if errno != 0 { partial = true }; return }
            let name = withUnsafePointer(to: item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            guard let name else { skipped += 1; continue }
            if name == "." || name == ".." { continue }
            budget -= 1
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { skipped += 1; continue }
            let child = path + [name]
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                let folder = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard folder >= 0 else { skipped += 1; continue }
                var opened = stat()
                if fstat(folder, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == info.st_dev {
                    visit(folder, path: child, budget: &budget)
                } else { skipped += 1 }
                close(folder)
            case S_IFREG:
                // Shared hard links do not have unambiguous reclaimable bytes.
                guard info.st_nlink == 1, info.st_size >= 0 else { skipped += 1; continue }
                // Empty app-owned advisory locks carry no reclaimable data.
                // Nonempty or uncertain metadata remains accounted for.
                if info.st_size == 0, name.hasPrefix("."), name.hasSuffix(".lock") { continue }
                bytes[Self.category(child), default: 0] += Int64(info.st_size)
                if child.count == 2, child[0] == "sessions", name.hasSuffix(".json") {
                    let id = String(name.dropLast(5))
                    if !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
                        measuredChatFiles += 1
                        let row = ChatFile(id: id, bytes: Int64(info.st_size))
                        largestChats.append(row)
                        largestChats.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
                        if largestChats.count > Self.largestChatLimit { largestChats.removeLast() }
                    }
                }
            default: skipped += 1
            }
        }
        partial = true
    }

    private static func category(_ path: [String]) -> Category {
        switch path.first {
        case "sessions": return .chats
        case "MiniChips": return .agents
        case "Libraries": return .restored
        case "Workspace":
            switch path.dropFirst().first {
            case "chats.json", "chip-history.json", "DeviceDrafts": return .chats
            case "artifacts.json": return .artifacts
            case "schedule.json", "schedule-notifications.json": return .schedules
            case "activity.json", "device-operations.json", "batch-recovery.json", "creation-recovery.json", "usage.json", "coding-workflows.json", "git-index-recovery.json", "coding-missions.json", "project-subagent-history.json", "code-subagents.json": return .activity
            default: return .other
            }
        default: return .other
        }
    }
}

/// Only completed, already-read scheduled results are eligible; preserve the
/// newest result for every task and all unread or interrupted work.
struct StorageCleanupPlan: Equatable {
    let before: ScheduleArchive
    let after: ScheduleArchive
    let count: Int
    let expectedBytes: Int64

    init(archive: ScheduleArchive, days: Int, now: Date = Date()) throws {
        before = archive
        var remaining = archive
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let newest = Dictionary(grouping: archive.runs, by: \.taskID).mapValues {
            $0.map(\.started).max()
        }
        remaining.runs.removeAll {
            newest[$0.taskID].flatMap { $0 } != $0.started && $0.state == .complete && !$0.unread &&
                ($0.finished.map { $0 < cutoff } ?? false)
        }
        after = remaining
        count = before.runs.count - after.runs.count
        let encoder = JSONEncoder()
        expectedBytes = Int64(max(0, try encoder.encode(before).count - encoder.encode(after).count))
    }
}
