import SwiftUI

/// The only success state is a *complete*, command-matched suite on the
/// reviewed versions. Counts are per run. Different runners can report the
/// same tests, so their totals must never be added together.
struct CodingResultSummary: Equatable {
    enum State: Equatable { case passed, failed, incomplete, historical, unconfirmed }
    let state: State
    let checkCount: Int
    let remaining: Int

    init(suite: CodingVerificationSuite, primary: CodingWorkflowEvidence,
         additional: [CodingVerificationSuite.Result], fresh: Bool) {
        checkCount = suite.additional.count + 1
        remaining = max(0, suite.additional.count - additional.count)
        if !fresh {
            state = .historical
        } else if suite.confirmed(primary: primary, additional: additional) {
            state = .passed
        } else if primary.command != suite.primary.command.commandLine || additional.count > suite.additional.count {
            state = .unconfirmed
        } else if (primary.status != 0 && !primary.blocksRepair) ||
                    (primary.confirmedSuccess && additional.last?.knownFailure == true) {
            state = .failed
        } else if suite.nextIndex(primary: primary, after: additional) != nil {
            state = .incomplete
        } else {
            state = .unconfirmed
        }
    }

    var title: String {
        switch state {
        case .passed: return checkCount == 1 ? "Named check passed" : "All \(checkCount) reviewed checks passed"
        case .failed: return "A reviewed check failed"
        case .incomplete: return remaining == 1 ? "One check still needs a run" : "\(remaining) checks still need a run"
        case .historical: return "Recorded result only"
        case .unconfirmed: return "Verification unconfirmed"
        }
    }

    var symbol: String {
        switch state {
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        case .incomplete: return "pause.circle.fill"
        case .historical: return "clock.arrow.circlepath"
        case .unconfirmed: return "questionmark.circle.fill"
        }
    }
}

struct CodingCheckObservation: View {
    let caption: String
    let evidence: CodingWorkflowEvidence
    var showCommand = false

    private var status: String {
        if evidence.blocksRepair { return "Unconfirmed" }
        if evidence.status != 0 { return "Failed" }
        return evidence.confirmedSuccess || evidence.confirmedQuality ? "Passed" : "Unconfirmed"
    }
    private var detail: String {
        if case let .positive(count) = evidence.execution, count > 0 {
            return count == 1 ? "At least 1 test reported" : "At least \(count) tests reported"
        }
        return evidence.execution.summary
    }
    private var color: Color {
        if evidence.confirmedSuccess || evidence.confirmedQuality { return .green }
        return evidence.status == 0 || evidence.blocksRepair ? .orange : .red
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caption).font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(status).font(.headline)
                Text("exit \(evidence.status)").font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.readableSecondary)
            }
            Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            if showCommand {
                Text(verbatim: evidence.command).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(color.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(color.opacity(0.23)))
        .accessibilityElement(children: .combine)
    }
}

struct CodingResultView: View {
    let draft: CodingWorkflowDraft
    let baseline: CodingWorkflowEvidence?
    let verification: CodingWorkflowEvidence
    let additional: [CodingVerificationSuite.Result]
    let fresh: Bool
    let changes: [ProjectEdit]

    var body: some View {
        let summary = CodingResultSummary(suite: draft.suite, primary: verification, additional: additional, fresh: fresh)
        let sameCommand = baseline?.command == verification.command
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: summary.symbol)
                    .foregroundStyle(summary.state == .passed ? Color.green : summary.state == .failed ? .red : .orange)
                Text(summary.title)
            }.font(.title2.bold()).accessibilityElement(children: .combine)
            if !fresh {
                Text("The reviewed versions could not be confirmed again. These observations describe the earlier run. Start a fresh setup to check current files.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: draft.suite.primary.spec.label).font(.callout.weight(.medium)).textSelection(.enabled)
            if let baseline {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        CodingCheckObservation(caption: sameCommand ? "Before edit" : "Repair input", evidence: baseline)
                            .frame(minWidth: 180)
                        Image(systemName: "arrow.right").foregroundStyle(Color.readableSecondary)
                        CodingCheckObservation(caption: sameCommand ? "After edit" : "Primary check", evidence: verification)
                            .frame(minWidth: 180)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        CodingCheckObservation(caption: sameCommand ? "Before edit" : "Repair input", evidence: baseline)
                        CodingCheckObservation(caption: sameCommand ? "After edit" : "Primary check", evidence: verification)
                    }
                }
                if !sameCommand {
                    Text("This repair began from a different check. Inspect each command in its output below.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
            } else {
                CodingCheckObservation(caption: "Primary check", evidence: verification)
            }
            if !changes.isEmpty || !draft.protectedSources.files.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(changes, id: \.file.id) { change in
                        HStack {
                            Label { Text(verbatim: change.file.id) } icon: { Image(systemName: "pencil") }
                            Spacer()
                            Text("Edited").foregroundStyle(Color.readableSecondary)
                        }
                    }
                    ForEach(draft.protectedSources.files) { file in
                        HStack {
                            Label { Text(verbatim: file.id) } icon: { Image(systemName: "shield") }
                            Spacer()
                            Text(fresh ? "Protected · unchanged" : "Protected snapshot").foregroundStyle(Color.readableSecondary)
                        }
                    }
                }.font(.callout).textSelection(.enabled)
                    .padding(12).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            }
            if summary.state == .passed {
                Text("Applies to the reviewed checks and file versions in this run.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            } else if summary.state != .historical && !verification.confirmedSuccess {
                Text(verification.verificationSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CodingAppliedDiff: View {
    let edit: ProjectEdit
    @State private var expanded: Bool

    init(edit: ProjectEdit, onlyEdit: Bool) {
        self.edit = edit
        _expanded = State(initialValue: onlyEdit && edit.file.byteCount + edit.replacement.utf8.count <= 1500)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            DiffViewer(files: edit.patch.files).frame(height: 344)
        } label: {
            Text(verbatim: "Review applied diff · " + edit.file.id).font(.callout.weight(.medium))
        }
    }
}

/// The six stages share a single progress indicator. Verification-only
/// tasks skip editing and review entirely.
struct CodingWorkflowProgress: View {
    let current: Int
    let count: Int
    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...count, id: \.self) { index in
                Capsule().fill(index <= current ? Color.warmAccent : Color.primary.opacity(0.09))
                    .frame(height: 3)
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel("Step \(current) of \(count)")
    }
}
