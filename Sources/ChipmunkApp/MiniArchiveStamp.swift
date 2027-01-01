import Foundation
import CryptoKit
import Darwin

/// An exact-byte compare-and-swap receipt for a bounded app-owned local archive.
/// A temporary advisory writer lock protects the read, compare and atomic
/// save; the active generation holds that same lock until terminal receipt.
enum WorkspaceArchiveStamp: Equatable, Sendable {
    case memory, missing
    case digest(Data, directory: WorkspaceArchiveIdentity, leaf: WorkspaceArchiveIdentity)

    /// Release the advisory lock itself before asking Foundation to close
    /// its FileHandle. An autorelease or duplicated descriptor must not
    /// extend an otherwise finished writer lease into the next reader.
    static func releaseWriter(_ handle: FileHandle?) {
        guard let handle else { return }
        WorkspaceArchiveLeases.shared.release(handle)
    }

    static func read(directory: URL?, filename: String = MiniChipArchive.filename, limit: Int = 64 * 1024 * 1024) throws -> Self {
        _ = try WorkspaceArchiveFilesystem.name(filename)
        try WorkspaceArchiveFilesystem.limit(limit)
        guard directory != nil else { return .memory }
        let archive = WorkspaceArchive(directory: directory, filename: filename, limit: limit)
        guard let (directory, entry) = try archive.stableEntryForStamp() else { return .missing }
        return .digest(entry.digest, directory: directory, leaf: entry.info.identity)
    }
}

// Retain the existing MiniChips call sites while other app-owned archives use the same exact-byte guard.
typealias MiniArchiveStamp = WorkspaceArchiveStamp
