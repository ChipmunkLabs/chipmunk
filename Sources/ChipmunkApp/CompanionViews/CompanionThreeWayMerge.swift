import Foundation

/// Conservative, bounded line-byte proposal using the existing exact diff.
/// This is not a syntax-aware or semantic merge. An overlap, ambiguous
/// insertion boundary or incomplete diff never produces candidate text.
/// The caller must preview and explicitly retain a local draft; no host
/// artifact/save action is constructed here.
enum CompanionThreeWayMerge {
    struct Edit: Equatable {
        let start: Int
        let end: Int
        let replacement: [Data]
    }
    struct Proposal: Equatable {
        let bytes: Data
        let macEditCount: Int
        let localEditCount: Int
        let identicalEditCount: Int
        var text: String? {
            let result = String(decoding: bytes, as: UTF8.self)
            return Data(result.utf8) == bytes ? result : nil
        }
    }
    enum Outcome: Equatable {
        case proposal(Proposal)
        case conflict(macLine: Int, localLine: Int)
        case unavailable
    }
    static let maximumHunks = 256
    static let maximumResultBytes = 2 * 1024 * 1024

    static func propose(base: String, mac: String, local: String) -> Outcome {
        guard let baseLines = lines(base),
              let macDelta = CompanionTextDelta.compare(current: base, selected: mac),
              let localDelta = CompanionTextDelta.compare(current: base, selected: local),
              let macEdits = edits(macDelta, baseCount: baseLines.count),
              let localEdits = edits(localDelta, baseCount: baseLines.count),
              apply(macEdits, to: baseLines) == Data(mac.utf8),
              apply(localEdits, to: baseLines) == Data(local.utf8) else { return .unavailable }
        // Repeated-line alignment can admit multiple equally valid LCS
        // placements. If both sides differ, reject edits to a duplicated
        // original line and insertions without a unique neighboring anchor
        // rather than guessing which occurrence the author intended.
        if !macEdits.isEmpty, !localEdits.isEmpty, !mac.utf8.elementsEqual(local.utf8) {
            var frequency = [Data: Int]()
            for line in baseLines { frequency[line, default: 0] += 1 }
            func ambiguous(_ edit: Edit) -> Bool {
                if edit.start < edit.end {
                    return baseLines[edit.start..<edit.end].contains { frequency[$0, default: 0] > 1 }
                }
                let anchors = [edit.start > 0 ? baseLines[edit.start - 1] : nil,
                               edit.start < baseLines.count ? baseLines[edit.start] : nil].compactMap { $0 }
                return !anchors.isEmpty && anchors.allSatisfy { frequency[$0, default: 0] > 1 }
            }
            if macEdits.contains(where: ambiguous) || localEdits.contains(where: ambiguous) { return .unavailable }
        }
        var combined = macEdits, identical = 0
        for localEdit in localEdits {
            var duplicate = false
            for macEdit in macEdits {
                if macEdit == localEdit { duplicate = true; continue }
                if conflicts(macEdit, localEdit) {
                    return .conflict(macLine: macEdit.start + 1, localLine: localEdit.start + 1)
                }
            }
            if duplicate { identical += 1 }
            else { combined.append(localEdit) }
        }
        combined.sort { a, b in a.start != b.start ? a.start < b.start : a.end < b.end }
        guard let bytes = apply(combined, to: baseLines), bytes.count <= maximumResultBytes else { return .unavailable }
        let proposal = Proposal(bytes: bytes, macEditCount: macEdits.count, localEditCount: localEdits.count, identicalEditCount: identical)
        guard proposal.text != nil else { return .unavailable }
        return .proposal(proposal)
    }

    private static func conflicts(_ a: Edit, _ b: Edit) -> Bool {
        let aInsertion = a.start == a.end, bInsertion = b.start == b.end
        if aInsertion && bInsertion { return a.start == b.start }
        // Treat an insertion on either edge of a changed range as conflict:
        // ordering/attachment of these changes can alter meaning.
        if aInsertion { return b.start <= a.start && a.start <= b.end }
        if bInsertion { return a.start <= b.start && b.start <= a.end }
        return max(a.start, b.start) < min(a.end, b.end)
    }

    private static func edits(_ delta: CompanionTextDelta, baseCount: Int) -> [Edit]? {
        var cursor = 0, start: Int?, replacement = [Data](), result = [Edit]()
        func finish() -> Bool {
            if let start {
                result.append(Edit(start: start, end: cursor, replacement: replacement))
                if result.count > maximumHunks { return false }
            }
            start = nil; replacement = []
            return true
        }
        for row in delta.rows {
            switch row.kind {
            case .unchanged:
                guard finish(), row.oldLine == cursor + 1 else { return nil }
                cursor += 1
            case .removed:
                guard row.oldLine == cursor + 1 else { return nil }
                if start == nil { start = cursor }
                cursor += 1
            case .added:
                if start == nil { start = cursor }
                replacement.append(row.line.bytes)
            }
        }
        guard finish(), cursor == baseCount else { return nil }
        return result
    }

    private static func lines(_ text: String) -> [Data]? {
        guard text.utf8.count <= CompanionTextDelta.maximumCombinedBytes else { return nil }
        let bytes = Array(text.utf8)
        var result = [Data](), start = 0
        for index in bytes.indices where bytes[index] == 10 {
            result.append(Data(bytes[start...index])); start = index + 1
            guard result.count <= CompanionTextDelta.maximumLinesPerVersion else { return nil }
        }
        if start < bytes.count { result.append(Data(bytes[start...])) }
        guard result.count <= CompanionTextDelta.maximumLinesPerVersion else { return nil }
        return result
    }

    private static func apply(_ edits: [Edit], to base: [Data]) -> Data? {
        var result = Data(), cursor = 0
        for edit in edits {
            guard edit.start >= cursor, edit.end >= edit.start, edit.end <= base.count else { return nil }
            for line in base[cursor..<edit.start] { result.append(line) }
            for line in edit.replacement { result.append(line) }
            guard result.count <= maximumResultBytes else { return nil }
            cursor = edit.end
        }
        for line in base[cursor...] { result.append(line) }
        return result.count <= maximumResultBytes ? result : nil
    }
}

/// Whole review captured from one exact currently-open Mac body and the
/// original encrypted local base. The proposal is recomputed and checked
/// before any local durable draft update; it never authorizes host save.
struct CompanionDraftMergeReview: Equatable {
    let ref: SyncRef
    let baseRevision: String
    let currentRevision: String
    let base: String
    let current: String
    let local: String
    let peerID: UUID
    let clientGeneration: Int
    let proposal: CompanionThreeWayMerge.Proposal
}

enum CompanionDraftMergeAvailability: Equatable {
    case proposal(CompanionDraftMergeReview)
    case conflict(macLine: Int, localLine: Int)
    case unavailable
    case noOriginalBase
}
