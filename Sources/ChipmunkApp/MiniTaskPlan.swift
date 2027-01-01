import Foundation
import CryptoKit

/// An owner-selected, finite sequence. Individual perspectives do not see
/// each other's output. The optional final synthesizer sees only this task.
struct MiniTaskPlan: Codable, Equatable, Sendable {
    enum Execution: String, Codable, CaseIterable, Sendable {
        case serial = "One at a time", two = "2 in parallel", three = "3 in parallel"
        var limit: Int { self == .serial ? 1 : self == .two ? 2 : 3 }
    }
    let contributors: [UUID]
    let synthesizer: UUID?
    var execution: Execution? = nil

    var parallelLimit: Int { execution?.limit ?? 1 }
    var executionLabel: String { execution?.rawValue ?? Execution.serial.rawValue }
    static func routeDigest(_ route: String) -> String {
        SHA256.hash(data: Data(route.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var orderedIDs: [UUID] { contributors + (synthesizer.map { [$0] } ?? []) }
    var isValid: Bool {
        (2...MiniChipArchive.maxMembers).contains(orderedIDs.count)
            && contributors.count >= 2
            && Set(orderedIDs).count == orderedIDs.count
            && (parallelLimit == 1 || parallelLimit <= contributors.count)
    }

    func recipients(in roster: [MiniChip]) throws -> [MiniChip] {
        guard isValid else { throw MiniChipIssue("Choose at least two different contributors, with an optional separate synthesizer.") }
        return try orderedIDs.map { id in
            guard let member = roster.first(where: { $0.id == id }), member.active else {
                throw MiniChipIssue("A selected MiniChip is missing or paused. Update the task plan before sending.")
            }
            return member
        }
    }

    func phase(for memberID: UUID) -> String {
        memberID == synthesizer ? "Synthesis" : "Independent review"
    }
}

extension MiniAssignment {
    /// Export a readable, attributable packet, not an invented consensus.
    /// Clipping is explicit; archived originals remain untouched.
    var resultPacket: String {
        let limit = 16_000
        func excerpt(_ text: String) -> String {
            guard text.utf8.count > limit else { return text }
            return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "\n[Excerpt truncated; full text remains in MiniChips.]"
        }
        var pieces = [
            "# MiniChips task report",
            "Task: \(id.uuidString)",
            "Completed: \(turns.filter { $0.state == .complete }.count) of \(turns.count)",
            plan == nil ? "Workflow: sequential handoff" : "Workflow: independent perspectives · " + (plan?.executionLabel ?? "One at a time"),
            "## Owner's brief\n\(excerpt(prompt))"
        ]
        if let reference { pieces.append("## Owner-selected reference\n@\(reference.author)\n\(excerpt(reference.excerpt))") }
        for (offset, evidence) in evidenceEntries.enumerated() {
            pieces.append("## Owner-selected evidence " + String(offset + 1) + ": " + evidence.label + "\n" + evidence.displayKind + " · first line " + String(evidence.firstLine) +
                (evidence.clipped ? " · excerpt clipped to 4 KB" : "") + "\n" + evidence.excerpt)
        }
        for turn in turns {
            let stage = plan.map { " · \($0.phase(for: turn.memberID))" } ?? ""
            pieces.append("## @\(turn.name)\(stage)\nModel: \(turn.model)\nStatus: \(turn.state.rawValue)\n\(turn.problem.map { "Issue: " + String($0.prefix(500)) + "\n" } ?? "")\(excerpt(turn.text))")
        }
        for receipt in savedPriorAttempts {
            pieces.append("## Previous unsuccessful attempt \(receipt.attempt) · not reused")
            for turn in receipt.turns {
                let dispatch = turn.dispatch == nil ? "No recorded claim" : "Request may have run"
                let partial = MiniAttemptPresentation.preview(turn.text, limit: 1024)
                pieces.append("@\(turn.name) · \(turn.model) · \(turn.state.rawValue) · \(dispatch)\n\(turn.problem.map { String($0.prefix(500)) + "\n" } ?? "")\(partial)")
            }
        }
        return pieces.joined(separator: "\n\n")
    }
}

extension MiniChip {
    static let rolePresets: [Self] = [
        .init(name: "Scout", role: "Investigator", instructions: "Separate observed evidence from assumptions. Identify missing information, likely causes, and the quickest way to verify each.", badge: .investigator),
        .init(name: "Sage", role: "Reviewer", instructions: "Independently check requirements, assumptions, counterexamples and risks. Distinguish blockers from optional improvements.", badge: .reviewer),
        .init(name: "Forge", role: "Implementation planner", instructions: "Propose minimal implementation steps, dependencies, file boundaries, regression tests, and rollback. Do not claim changes or tests were performed.", badge: .builder),
        .init(name: "Quill", role: "Editor", instructions: "Produce a concise usable draft, preserving facts and the owner's voice. Flag uncertain claims instead of inventing them.", badge: .writer),
        .init(name: "Tutor", role: "Teacher", instructions: "Explain the idea step by step, give a small example, and highlight the common misconception and a practice question.", badge: .teacher),
        .init(name: "Relay", role: "Coordinator", instructions: "Find agreement and unresolved disagreements. Produce a prioritized actionable deliverable with dependencies, risks and remaining verification.", badge: .planner)
    ]

    mutating func applyPreset(_ preset: Self) {
        role = preset.role; instructions = preset.instructions; badge = preset.badge
        if name.isEmpty { name = preset.name }
    }
}
