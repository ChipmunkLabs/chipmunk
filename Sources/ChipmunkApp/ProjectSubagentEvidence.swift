import Foundation

/// Optional stricter report shape. Narrative remains available for models
/// that cannot reliably emit a bounded structured packet.
enum ProjectSubagentReviewFormat: String, Codable, CaseIterable, Identifiable {
    case narrative = "Narrative"
    case sourceLocated = "Source-located findings"
    case patchCandidates = "Independent patch candidates"
    var id: Self { self }
}

struct ProjectSubagentClaim: Codable, Equatable {
    enum Priority: String, Codable, CaseIterable {
        case blocker, concern, suggestion
        var label: String { rawValue.capitalized }
    }
    let file: Int
    let quote: String
    let priority: Priority
    let title: String
    let detail: String
    let check: String

    var valid: Bool {
        (1...ProjectQuestion.maxFiles).contains(file) &&
            Self.bounded(quote, limit: 600) &&
            quote.first?.isNewline == false && quote.last?.isNewline == false &&
            Self.bounded(title, limit: 160, singleLine: true) &&
            Self.bounded(detail, limit: 1100) &&
            (check.isEmpty || Self.bounded(check, limit: 480))
    }

    fileprivate static func bounded(_ text: String, limit: Int, singleLine: Bool = false) -> Bool {
        guard (1...limit).contains(text.utf8.count),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !text.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) &&
                (singleLine || !["\n", "\r", "\t"].contains(String(scalar)))
        }
    }

    fileprivate func exact(_ other: Self) -> Bool {
        file == other.file && priority == other.priority &&
            quote.utf8.elementsEqual(other.quote.utf8) &&
            title.utf8.elementsEqual(other.title.utf8) &&
            detail.utf8.elementsEqual(other.detail.utf8) &&
            check.utf8.elementsEqual(other.check.utf8)
    }
}

/// Model-generated advice is never promoted to factual correctness. Only
/// the *location* of an exact excerpt in the approved source is checked.
struct ProjectSubagentLocatedFinding: Codable, Equatable, Identifiable {
    enum Location: Codable, Equatable {
        case matched(firstLine: Int, lastLine: Int)
        case absent
        case ambiguous
        case unavailableFile

        var matched: Bool {
            if case .matched = self { return true }
            return false
        }
    }
    let id: Int
    let claim: ProjectSubagentClaim
    let location: Location

    func locationLabel(paths: [String]) -> String {
        let file = claim.file > 0 && paths.indices.contains(claim.file - 1) ? paths[claim.file - 1] : "Unreviewed file #\(claim.file)"
        switch location {
        case .matched(let first, let last):
            return file + (first == last ? ":\(first)" : ":\(first)–\(last)") + " · exact excerpt located"
        case .absent: return file + " · excerpt not found"
        case .ambiguous: return file + " · excerpt occurs more than once"
        case .unavailableFile: return file + " · not in reviewed source"
        }
    }

    fileprivate var quoteLineSpan: Int { claim.quote.reduce(0) { $0 + ($1.isNewline ? 1 : 0) } }

    fileprivate func validLocation(pathCount: Int) -> Bool {
        guard claim.valid else { return false }
        if claim.file > pathCount { return location == .unavailableFile }
        switch location {
        case .matched(let first, let last):
            return first > 0 && last >= first && last <= ProjectFolderScope.maxBytes + 1 &&
                last - first == quoteLineSpan
        case .absent, .ambiguous: return true
        case .unavailableFile: return false
        }
    }
}

/// A model may suggest a relative source path to investigate, but it cannot
/// name an authorized tool target or read the file itself. Unsupported paths
/// remain visible as untrusted suggestions and are never selectable.
struct ProjectSubagentEvidenceRequest: Codable, Equatable {
    let path: String
    let reason: String

    var valid: Bool {
        ProjectSubagentClaim.bounded(path, limit: 512, singleLine: true) &&
            ProjectSubagentClaim.bounded(reason, limit: 480)
    }
    var eligibleRelativePath: Bool { valid && ProjectFolderScope.permitted(path) }
    func exact(_ other: Self) -> Bool {
        path.utf8.elementsEqual(other.path.utf8) && reason.utf8.elementsEqual(other.reason.utf8)
    }
}

/// Persist only the parsed findings, exact model quote already present in
/// the response, and source-location observations at review time. No raw
/// snapshots are duplicated. For a historical handoff, rebuild this packet
/// from the raw response against the current exact-version source snapshots.
struct ProjectSubagentEvidencePacket: Codable, Equatable {
    static let maxFindings = 5
    static let maxEvidenceRequests = 3
    static let malformedReason = "The model did not return a bounded structured findings packet. The raw response is preserved as unverified text."
    let summary: String?
    let findings: [ProjectSubagentLocatedFinding]
    let issue: String?
    // Missing denotes the original version-1 legacy packet. Existing
    // history remains inspectable even if an old provider used duplicate
    // keys; only fresh strict re-evaluation can authorize owner assessments.
    var schemaVersion: Int? = nil
    // Version 3 optionally carries bounded model-requested paths. No source
    // bytes or owner approval are attached to these requests.
    var additionalEvidence: [ProjectSubagentEvidenceRequest]? = nil
    var evidenceRequests: [ProjectSubagentEvidenceRequest] { additionalEvidence ?? [] }
    // Version 4 optional literal query suggestions. These cannot choose
    // search scope, run searches, read data or forward search results.
    var literalSearches: [ProjectSubagentSearchRequest]? = nil
    var searchRequests: [ProjectSubagentSearchRequest] { literalSearches ?? [] }

    private struct Reply: Decodable {
        let summary: String
        let findings: [ProjectSubagentClaim]
        let additionalEvidence: [ProjectSubagentEvidenceRequest]?
        let searchRequests: [ProjectSubagentSearchRequest]?
    }

    var matchedCount: Int { findings.filter { $0.location.matched }.count }

    private static func decode(_ raw: String, strict: Bool, allowAdditional: Bool = false, allowSearch: Bool = false) -> Reply? {
        guard (1...ProjectSubagentResult.textLimit).contains(raw.utf8.count) else { return nil }
        let data: Data
        if strict {
            // Accept one whole response, including a single JSON fence. The
            // shared byte parser supports LF and CRLF. Reject duplicate keys
            // before Foundation decodes them into lossy dictionaries.
            guard let payload = CodingSuggestionJSON.payload(raw, limit: ProjectSubagentResult.textLimit),
                  StrictFindingJSONKeys.valid(payload) else { return nil }
            data = payload
        } else {
            // Preserve the exact previous validator for existing history;
            // strict re-evaluation is still required for any new handoff.
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("```"), let newline = cleaned.firstIndex(of: "\n"),
               cleaned.hasSuffix("\n```"),
               ["```json", "```"].contains(String(cleaned[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)) {
                cleaned = String(cleaned[cleaned.index(after: newline)...].dropLast(4))
            }
            data = Data(cleaned.utf8)
        }
        let expectedKeys: Set<String> = ["file", "quote", "priority", "title", "detail", "check"]
        var allowedKeys: Set<String> = ["summary", "findings"]
        if allowAdditional { allowedKeys.insert("additionalEvidence") }
        if allowSearch { allowedKeys.insert("searchRequests") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(["summary", "findings"]).isSubset(of: Set(object.keys)), Set(object.keys).isSubset(of: allowedKeys),
              let entries = object["findings"] as? [[String: Any]], entries.count <= maxFindings,
              entries.allSatisfy({ Set($0.keys) == expectedKeys }),
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              ProjectSubagentClaim.bounded(reply.summary, limit: 1100),
              reply.findings.allSatisfy(\.valid),
              strict || reply.findings.allSatisfy({ ProjectSubagentClaim.bounded($0.check, limit: 480) }) else { return nil }
        if let requested = object["additionalEvidence"] {
            guard allowAdditional, let entries = requested as? [[String: Any]],
                  entries.count <= maxEvidenceRequests, entries.allSatisfy({ Set($0.keys) == ["path", "reason"] }),
                  let requests = reply.additionalEvidence, requests.count == entries.count, requests.allSatisfy(\.valid),
                  Set(requests.map { Data($0.path.utf8) }).count == requests.count else { return nil }
        } else if reply.additionalEvidence != nil { return nil }
        if let suggested = object["searchRequests"] {
            guard allowSearch, let entries = suggested as? [[String: Any]],
                  entries.count <= maxEvidenceRequests, entries.allSatisfy({ Set($0.keys) == ["query", "reason"] }),
                  let requests = reply.searchRequests, requests.count == entries.count, requests.allSatisfy(\.valid),
                  Set(requests.map { Data($0.query.utf8) }).count == requests.count else { return nil }
        } else if reply.searchRequests != nil { return nil }
        // Duplicate exact finding titles/excerpts are not separate evidence.
        for (offset, item) in reply.findings.enumerated() {
            guard !reply.findings.prefix(offset).contains(where: { prior in
                prior.file == item.file && prior.quote.utf8.elementsEqual(item.quote.utf8) &&
                    prior.title.utf8.elementsEqual(item.title.utf8)
            }) else { return nil }
        }
        return reply
    }

    static func evaluate(_ raw: String, files: [ProjectFile]) -> Self {
        guard let reply = decode(raw, strict: true, allowAdditional: true, allowSearch: true) else {
            return .init(summary: nil, findings: [], issue: malformedReason, schemaVersion: 4)
        }
        return .init(summary: reply.summary, findings: reply.findings.enumerated().map { offset, claim in
            guard files.indices.contains(claim.file - 1) else {
                return .init(id: offset + 1, claim: claim, location: .unavailableFile)
            }
            return .init(id: offset + 1, claim: claim, location: locate(claim.quote, in: files[claim.file - 1].text))
        }, issue: nil, schemaVersion: reply.searchRequests != nil ? 4 : (reply.additionalEvidence == nil ? 2 : 3),
           additionalEvidence: reply.additionalEvidence, literalSearches: reply.searchRequests)
    }

    private static func locate(_ quote: String, in source: String) -> ProjectSubagentLocatedFinding.Location {
        let haystack = Data(source.utf8), needle = Data(quote.utf8)
        guard !needle.isEmpty, let range = haystack.range(of: needle) else { return .absent }
        let next = range.lowerBound + 1
        if next < haystack.endIndex,
           haystack.range(of: needle, in: next..<haystack.endIndex) != nil { return .ambiguous }
        // Exact UTF-8 match starts at a scalar boundary. A complete excerpt
        // cannot start/end on a newline (validated above); count native Swift
        // line-break characters rather than assuming only LF.
        let prefix = String(decoding: haystack.prefix(range.lowerBound), as: UTF8.self)
        let first = 1 + prefix.reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
        let span = quote.reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
        return .matched(firstLine: first, lastLine: first + span)
    }

    /// Validate parsed fields in saved receipts against the exact raw text.
    /// The original location observation is historical; do not treat it as
    /// a current source check until the current file has been reviewed.
    func valid(raw: String, paths: [String]) -> Bool {
        guard schemaVersion == nil || schemaVersion == 2 || schemaVersion == 3 || schemaVersion == 4,
              schemaVersion == 3 || schemaVersion == 4 || additionalEvidence == nil,
              schemaVersion == 4 || literalSearches == nil else { return false }
        guard let decoded = Self.decode(raw, strict: schemaVersion != nil, allowAdditional: schemaVersion == 3 || schemaVersion == 4,
                                        allowSearch: schemaVersion == 4) else {
            return summary == nil && findings.isEmpty && additionalEvidence == nil && literalSearches == nil && issue == Self.malformedReason
        }
        let requests = decoded.additionalEvidence ?? [], queries = decoded.searchRequests ?? []
        guard issue == nil, let summary, summary.utf8.elementsEqual(decoded.summary.utf8),
              (schemaVersion != 3 || decoded.additionalEvidence != nil), (schemaVersion != 4 || decoded.searchRequests != nil),
              (additionalEvidence == nil) == (decoded.additionalEvidence == nil), (literalSearches == nil) == (decoded.searchRequests == nil),
              evidenceRequests.count == requests.count, searchRequests.count == queries.count,
              zip(searchRequests, queries).allSatisfy({ $0.exact($1) }),
              zip(evidenceRequests, requests).allSatisfy({ $0.exact($1) }),
              findings.count == decoded.findings.count else { return false }
        return zip(findings.enumerated(), decoded.findings).allSatisfy { entry, claim in
            entry.element.id == entry.offset + 1 && entry.element.claim.exact(claim) &&
                entry.element.validLocation(pathCount: paths.count)
        }
    }

    func sameObservations(as other: Self) -> Bool {
        (summary.map { Data($0.utf8) } == other.summary.map { Data($0.utf8) }) &&
            issue == other.issue && evidenceRequests.count == other.evidenceRequests.count &&
            searchRequests.count == other.searchRequests.count &&
            zip(searchRequests, other.searchRequests).allSatisfy { $0.exact($1) } &&
            zip(evidenceRequests, other.evidenceRequests).allSatisfy { $0.exact($1) } && findings.count == other.findings.count &&
            zip(findings, other.findings).allSatisfy { old, new in
                old.id == new.id && old.location == new.location && old.claim.exact(new.claim)
            }
    }

    func report(raw: String, paths: [String], resultID: UUID? = nil) -> String {
        guard let summary, issue == nil else {
            return (issue ?? Self.malformedReason) + "\n\n**Raw unverified model output:**\n" + raw
        }
        var sections = [
            "Source-location check: \(matchedCount) of \(findings.count) exact excerpts located in the approved source snapshots. This verifies location only, not model conclusions.",
            summary
        ]
        for finding in findings {
            let stableID = resultID.map { "[" + ProjectSubagentSynthesisEvidence.findingID(resultID: $0, findingID: finding.id) + "] " } ?? ""
            sections += [
                stableID + "\(finding.claim.priority.label) · " + finding.claim.title,
                finding.locationLabel(paths: paths),
                finding.claim.detail,
                ComposerReference.quoted(name: "Model-quoted source excerpt", content: finding.claim.quote)
            ]
            if !finding.claim.check.isEmpty { sections.append("Suggested check (not executed): " + finding.claim.check) }
        }
        if !evidenceRequests.isEmpty {
            sections.append("Suggested additional evidence (model-generated; no file was read or requested):")
            for (offset, request) in evidenceRequests.enumerated() {
                let stableID = resultID.map { "[R-" + $0.uuidString + ":" + String(offset + 1) + "] " } ?? ""
                sections.append(stableID + request.path + " · " + (request.eligibleRelativePath ? "Owner must choose from current project index" : "Unsupported path; cannot be selected") + "\n" + request.reason)
            }
        }
        if !searchRequests.isEmpty {
            sections.append("Suggested literal searches (model-generated; no local search was run):")
            for (offset, request) in searchRequests.enumerated() {
                let stableID = resultID.map { "[Q-" + $0.uuidString + ":" + String(offset + 1) + "] " } ?? ""
                sections.append(stableID + request.query + " · Owner selects the actual bounded local search scope\n" + request.reason)
            }
        }
        return sections.joined(separator: "\n\n")
    }
}


/// Small bounded structural scan. JSONSerialization still validates the
/// actual values and ProjectSubagentClaim checks the exact allowed shape;
/// this additional pass prevents ambiguous duplicate object keys that a
/// dictionary decoder would otherwise silently overwrite.
private enum StrictFindingJSONKeys {
    static func valid(_ data: Data) -> Bool {
        var parser = Parser(bytes: Array(data))
        return parser.value(depth: 0) && parser.finished
    }

    private struct Parser {
        let bytes: [UInt8]
        var cursor = 0
        var finished: Bool {
            bytes[cursor...].allSatisfy { [9, 10, 13, 32].contains($0) }
        }
        mutating func skip() {
            while cursor < bytes.count && [9, 10, 13, 32].contains(bytes[cursor]) { cursor += 1 }
        }
        mutating func take(_ byte: UInt8) -> Bool {
            skip()
            guard cursor < bytes.count && bytes[cursor] == byte else { return false }
            cursor += 1
            return true
        }
        mutating func string() -> String? {
            skip()
            guard cursor < bytes.count && bytes[cursor] == 34 else { return nil }
            let start = cursor
            cursor += 1
            while cursor < bytes.count {
                let byte = bytes[cursor]; cursor += 1
                if byte == 92 { guard cursor < bytes.count else { return nil }; cursor += 1 }
                else if byte == 34 {
                    return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<cursor]))
                }
            }
            return nil
        }
        mutating func value(depth: Int) -> Bool {
            guard depth <= 8 else { return false }
            skip()
            guard cursor < bytes.count else { return false }
            if bytes[cursor] == 123 {
                cursor += 1
                var keys = Set<String>()
                if take(125) { return true }
                while let key = string(), keys.insert(key).inserted, take(58), value(depth: depth + 1) {
                    if take(125) { return true }
                    guard take(44) else { return false }
                }
                return false
            }
            if bytes[cursor] == 91 {
                cursor += 1
                if take(93) { return true }
                while value(depth: depth + 1) {
                    if take(93) { return true }
                    guard take(44) else { return false }
                }
                return false
            }
            if bytes[cursor] == 34 { return string() != nil }
            let start = cursor
            while cursor < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[cursor]) { cursor += 1 }
            return cursor > start
        }
    }
}
