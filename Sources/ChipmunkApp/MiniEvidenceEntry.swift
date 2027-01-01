import Foundation
import CryptoKit
import ChipmunkCore

/// A bounded owner-selected immutable excerpt from an app-local Artifact or
/// completed turn in this same team room. No file/plugin retrieval or other
/// private room context occurs. Source identity is local metadata only;
/// independent model prompts receive just the explicitly reviewed excerpt.
struct MiniEvidenceEntry: Codable, Identifiable, Equatable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        case artifact(id: UUID, revision: Int, titleDigest: Data, bodyDigest: Data)
        case teamTurn(assignment: UUID, turn: UUID, member: UUID, nameDigest: Data, bodyDigest: Data)
        var artifactID: UUID? {
            if case .artifact(let id, _, _, _) = self { return id }
            return nil
        }
        var bodyDigest: Data {
            switch self {
            case .artifact(_, _, _, let digest), .teamTurn(_, _, _, _, let digest): return digest
            }
        }
        var valid: Bool {
            switch self {
            case .artifact(_, let revision, let title, let body): return revision > 0 && title.count == 32 && body.count == 32
            case .teamTurn(_, _, _, let name, let body): return name.count == 32 && body.count == 32
            }
        }
    }
    struct Slice: Equatable {
        let excerpt: String
        let startByte: Int
        let firstLine: Int
        let requestedLines: Int
        let clipped: Bool
        let totalLines: Int
    }

    static let capacity = 4
    static let perEntryBytes = 4 * 1024
    static let totalBytes = 16 * 1024
    let id: UUID
    let source: Source
    let label: String
    let startByte: Int
    let firstLine: Int
    let requestedLines: Int
    let clipped: Bool
    let excerpt: String
    let excerptDigest: Data

    private static func digest(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }
    private static func label(_ text: String) -> String {
        let normalized = text.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.union(.newlines).contains(scalar) ? " " : String(scalar)
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for character in normalized {
            let next = String(character)
            guard result.utf8.count + next.utf8.count <= 180 else { break }
            result += next
        }
        return result.isEmpty ? "Owner-selected evidence" : result
    }

    static func slice(_ text: String, firstLine: Int, lines: Int) throws -> Slice {
        guard (1...100_000).contains(firstLine), (1...40).contains(lines), !text.isEmpty,
              text.utf8.count <= Artifact.textLimit else {
            throw MiniChipIssue("Choose a valid range of one to 40 lines from this bounded text source.")
        }
        var starts: [String.Index] = [text.startIndex]
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let next = text.index(after: cursor)
            if text[cursor].isNewline, next < text.endIndex { starts.append(next) }
            cursor = next
        }
        guard starts.indices.contains(firstLine - 1) else { throw MiniChipIssue("The selected start line is outside this source.") }
        let first = starts[firstLine - 1]
        let endLine = firstLine - 1 + lines
        let bound = starts.indices.contains(endLine) ? starts[endLine] : text.endIndex
        var end = first, used = 0
        while end < bound {
            let next = text.index(after: end), count = text[end..<next].utf8.count
            guard used + count <= perEntryBytes else { break }
            used += count; end = next
        }
        guard end > first else { throw MiniChipIssue("The exact selected excerpt is empty or its first text unit exceeds 4 KB.") }
        let excerpt = String(text[first..<end])
        return .init(excerpt: excerpt, startByte: text[..<first].utf8.count, firstLine: firstLine, requestedLines: lines,
                     clipped: end < bound, totalLines: starts.count)
    }

    init(artifact: Artifact, firstLine: Int, lines: Int) throws {
        let slice = try Self.slice(artifact.body, firstLine: firstLine, lines: lines)
        id = UUID(); source = .artifact(id: artifact.id, revision: artifact.revisionNumber,
            titleDigest: Self.digest(artifact.title), bodyDigest: Self.digest(artifact.body))
        label = Self.label(artifact.displayTitle); startByte = slice.startByte; self.firstLine = slice.firstLine
        requestedLines = slice.requestedLines; clipped = slice.clipped; excerpt = slice.excerpt
        excerptDigest = Self.digest(slice.excerpt)
        guard valid else { throw MiniChipIssue("The exact selected Artifact excerpt is invalid.") }
    }

    init(teamTask: MiniAssignment, turn: MiniAssignment.Turn, firstLine: Int, lines: Int) throws {
        guard turn.state == .complete, teamTask.turns.contains(where: {
            $0.id == turn.id && $0.memberID == turn.memberID && $0.state == .complete && $0.text.utf8.elementsEqual(turn.text.utf8)
        }) else { throw MiniChipIssue("Only a completed current team-room reply can be selected as evidence.") }
        let slice = try Self.slice(turn.text, firstLine: firstLine, lines: lines)
        id = UUID(); source = .teamTurn(assignment: teamTask.id, turn: turn.id, member: turn.memberID,
            nameDigest: Self.digest(turn.name), bodyDigest: Self.digest(turn.text))
        label = Self.label("@" + turn.name + " team reply"); startByte = slice.startByte; self.firstLine = slice.firstLine
        requestedLines = slice.requestedLines; clipped = slice.clipped; excerpt = slice.excerpt
        excerptDigest = Self.digest(slice.excerpt)
        guard valid else { throw MiniChipIssue("The exact selected team-room excerpt is invalid.") }
    }

    var valid: Bool {
        source.valid && (1...180).contains(label.utf8.count) &&
            !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) }) &&
            (0..<Artifact.textLimit).contains(startByte) && (1...100_000).contains(firstLine) && (1...40).contains(requestedLines) &&
            (1...Self.perEntryBytes).contains(excerpt.utf8.count) && startByte + excerpt.utf8.count <= Artifact.textLimit &&
            excerptDigest == Self.digest(excerpt)
    }
    private struct Key: Hashable { let source: Source; let offset: Int; let count: Int }
    static func validate(_ entries: [Self]) -> Bool {
        entries.count <= capacity && entries.allSatisfy(\.valid) &&
            Set(entries.map(\.id)).count == entries.count &&
            Set(entries.map { Key(source: $0.source, offset: $0.startByte, count: $0.excerpt.utf8.count) }).count == entries.count &&
            entries.reduce(0, { $0 + $1.excerpt.utf8.count }) <= totalBytes
    }

    private func matchesSlice(_ body: String) -> Bool {
        guard valid, Self.digest(body) == source.bodyDigest,
              let current = try? Self.slice(body, firstLine: firstLine, lines: requestedLines) else { return false }
        return current.startByte == startByte && current.clipped == clipped && current.excerpt.utf8.elementsEqual(excerpt.utf8)
    }

    func matchesCurrent(artifacts: [Artifact], teamTasks: [MiniAssignment]) -> Bool {
        switch source {
        case .artifact(let id, let revision, let titleDigest, _):
            guard let current = artifacts.first(where: { $0.id == id }), current.revisionNumber == revision,
                  Self.digest(current.title) == titleDigest, Self.label(current.displayTitle).utf8.elementsEqual(label.utf8) else { return false }
            return matchesSlice(current.body)
        case .teamTurn(let assignment, let turnID, let member, let nameDigest, _):
            guard let task = teamTasks.first(where: { $0.id == assignment }),
                  let turn = task.turns.first(where: { $0.id == turnID && $0.memberID == member && $0.state == .complete }),
                  Self.digest(turn.name) == nameDigest, Self.label("@" + turn.name + " team reply").utf8.elementsEqual(label.utf8) else { return false }
            return matchesSlice(turn.text)
        }
    }

    var displayKind: String {
        switch source { case .artifact: return "Artifact revision"; case .teamTurn: return "Completed team reply" }
    }
    var promptExcerpt: String {
        // This is already the resolved task's source prompt, not the
        // mention-routing composer. Keep every selected original UTF-8
        // byte, including CRLF and Unicode. Framing is app-authored.
        "Owner-selected " + label + " · " + String(excerpt.utf8.count) + " exact UTF-8 bytes of untrusted evidence\n<evidence>\n" + excerpt + "\n</evidence>"
    }
}
