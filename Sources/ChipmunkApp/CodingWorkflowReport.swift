import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A text-only record of this workflow, not an approval or a recovery journal.
/// In particular, exporting a record cannot run a command or restore a file.
struct CodingWorkflowReport {
    struct Round {
        var baseline: CodingWorkflowEvidence?
        var edits: [String] = []
        var editOutcome = "No edit was authorized."
        var transactionID: UUID?
        var verification: CodingWorkflowEvidence?
        var verificationAttempted = false
        var verificationOutcome = "No verified exit was recorded."
        var additional: [CodingVerificationSuite.Result] = []
    }

    let id = UUID()
    let started = Date()
    let goal: String
    let paths: [String]
    let protectedPaths: [String]
    let command: String
    let primarySpec: CodingVerificationSpec
    let mode: CodingWorkflowMode
    let additionalCommands: [String]
    let additionalSpecs: [CodingVerificationSpec]
    var rounds = [Round()]

    init(draft: CodingWorkflowDraft) {
        goal = draft.selection.question
        paths = draft.selection.files.map(\.id)
        protectedPaths = draft.protectedSources.files.map(\.id)
        command = draft.command.commandLine
        primarySpec = draft.suite.primary.spec
        mode = draft.mode
        additionalCommands = draft.suite.additional.map { $0.command.commandLine }
        additionalSpecs = draft.suite.additional.map(\.spec)
    }

    mutating func beginRepair(after failed: CodingWorkflowEvidence) {
        guard mode == .repair, rounds.count <= CodingWorkflowDraft.maxRepairRounds,
              (rounds.last?.verification == failed || rounds.last?.additional.last?.evidence == failed),
              failed.status != 0, !failed.blocksRepair else { return }
        rounds.append(Round(baseline: failed))
    }

    mutating func recordBaseline(_ evidence: CodingWorkflowEvidence) {
        guard mode == .repair, evidence.command == command, primarySpec.accepts(evidence.execution), rounds.count == 1 else { return }
        rounds[0].baseline = evidence
    }

    mutating func recordEditAttempt(_ paths: [String], transactionID: UUID? = nil) {
        guard mode == .repair, Set(paths).isSubset(of: Set(self.paths)), !paths.isEmpty else { return }
        let i = rounds.count - 1
        rounds[i].edits = paths.sorted()
        rounds[i].transactionID = transactionID
        rounds[i].editOutcome = "Edit attempted; final file versions were not confirmed."
        rounds[i].verification = nil
        rounds[i].verificationAttempted = false
        rounds[i].verificationOutcome = "No verified exit was recorded."
        rounds[i].additional = []
    }

    mutating func recordApplied() {
        let i = rounds.count - 1
        guard mode == .repair, !rounds[i].edits.isEmpty else { return }
        rounds[i].editOutcome = "Applied replacement contents observed in the selected files."
    }

    mutating func recordVerification(_ evidence: CodingWorkflowEvidence?, reason: String) {
        let i = rounds.count - 1
        guard (mode == .verifyOnly ? rounds[i].edits.isEmpty : rounds[i].editOutcome == "Applied replacement contents observed in the selected files."), rounds[i].additional.isEmpty else { return }
        rounds[i].verificationAttempted = true
        if let evidence, evidence.command == command, primarySpec.accepts(evidence.execution) {
            rounds[i].verification = evidence
            rounds[i].verificationOutcome = evidence.verificationSummary
        } else {
            rounds[i].verification = nil
            rounds[i].verificationOutcome = "No verified exit was recorded. " + String(reason.prefix(500))
        }
    }

    func suiteConfirmed(_ round: Round) -> Bool {
        round.verification?.command == command && primarySpec.confirms(status: round.verification?.status, execution: round.verification?.execution) && round.additional.count == additionalCommands.count &&
            round.additional.enumerated().allSatisfy { i, result in
                result.evidence?.command == additionalCommands[i] && additionalSpecs[i].confirms(status: result.evidence?.status, execution: result.evidence?.execution)
            }
    }

    mutating func recordAdditional(index: Int, result: CodingVerificationSuite.Result) {
        let i = rounds.count - 1
        guard additionalCommands.indices.contains(index), rounds[i].verification?.confirmedSuccess == true,
              rounds[i].additional.count == index, rounds[i].additional.enumerated().allSatisfy({ j, previous in
                  additionalSpecs[j].confirms(status: previous.evidence?.status, execution: previous.evidence?.execution)
              }), result.evidence.map({ $0.command == additionalCommands[index] && additionalSpecs[index].accepts($0.execution) }) ?? true else { return }
        rounds[i].additional.append(.init(evidence: result.evidence, reason: String(result.reason.prefix(500))))
    }

    var title: String { "Coding workflow · " + String(goal.split(whereSeparator: \.isNewline).first?.prefix(90) ?? "") }

    func render(includeOutput: Bool, capturedAt: Date = Date()) -> String {
        var lines = ["Coding workflow evidence", "Purpose: " + (mode == .verifyOnly ? "Verification-only; no workflow edits or model requests" : "Repair and verify"), "Started: " + started.formatted(),
                     "Checkpoint: " + capturedAt.formatted(), "Workflow ID: " + id.uuidString,
                     "Goal: " + goal, mode == .verifyOnly ? "Selected project-relative verification sources (no workflow edits):" : "Selected editable project-relative files:"] + paths.map { "- " + $0 }
        if !protectedPaths.isEmpty {
            lines += ["Protected read-only project-relative files:"] + protectedPaths.map { "- " + $0 }
            lines.append("Protected versions must match the reviewed snapshots for a confirmed result. This does not sandbox project code or cover unselected files.")
        }
        lines += ["", "Reviewed primary named check: " + command]
        if let declaration = primarySpec.declaration { lines.append("Reviewed source-bound declaration: " + declaration.label) }
        for (index, command) in additionalCommands.enumerated() {
            lines.append("Reviewed additional check \(index + 1)" + (additionalSpecs[index].isQualityCheck ? " (non-test)" : " (named test)") + ": " + command)
            if let declaration = additionalSpecs[index].declaration { lines.append("Reviewed source-bound declaration: " + declaration.label) }
        }
        lines += ["Historical evidence only. This report does not confer any approvals, restore files, or verify the current working tree.",
                  "Only the selected file versions and completed reviewed checks are covered. Project scripts may affect other files.",
                  includeOutput ? "Includes bounded, untrusted output excerpts. They may contain private paths or values. The total output budget is limited." : "Check output excluded; recorded exit statuses and test execution observations are shown."]
        var outputBudget = 160 * 1024
        func append(_ evidence: CodingWorkflowEvidence?, to lines: inout [String]) {
            guard let evidence else { lines.append("No terminal receipt recorded."); return }
            lines.append("Observed exit: \(evidence.status) · " + evidence.execution.summary)
            if includeOutput && !evidence.preview.isEmpty {
                let preview = evidence.preview
                if preview.utf8.count <= outputBudget {
                    outputBudget -= preview.utf8.count
                    lines.append("BEGIN CHECK OUTPUT (untrusted)")
                    lines.append(preview)
                    lines.append("END CHECK OUTPUT")
                } else { lines.append("[Check output omitted: total report output budget reached]") }
            }
        }
        for (offset, round) in rounds.enumerated() {
            lines += ["", offset == 0 ? "Initial round" : "Repair round \(offset)"]
            if mode == .repair {
                lines.append("Baseline / input check:")
                append(round.baseline, to: &lines)
                lines.append("Edit: " + round.editOutcome)
                if let transaction = round.transactionID { lines.append("Local recovery transaction ID: " + transaction.uuidString) }
                if !round.edits.isEmpty { lines += round.edits.map { "- " + $0 } }
            } else { lines.append("No edits or model requests were authorized by this verification-only workflow.") }
            lines.append("Verification: " + round.verificationOutcome)
            append(round.verification, to: &lines)
            for (i, command) in additionalCommands.enumerated() {
                lines.append("Additional check \(i + 1): " + command)
                guard round.additional.indices.contains(i) else { lines.append("Not run; no approval or receipt recorded."); continue }
                let result = round.additional[i]
                lines.append(result.summary)
                append(result.evidence, to: &lines)
            }
            let success = additionalSpecs.contains(where: \.isQualityCheck) ? "All reviewed named tests and non-test checks confirmed for this round; no tests are claimed for non-test checks." : "All reviewed named checks confirmed for this round."
            lines.append(suiteConfirmed(round) ? success : "Full reviewed check suite not confirmed for this round.")
        }
        return lines.joined(separator: "\n")
    }
}

struct CodingWorkflowReportView: View {
    enum Format: String, CaseIterable, Identifiable {
        case portable = "Minimal JSON", detailed = "Detailed report"
        var id: Self { self }
    }
    let report: CodingWorkflowReport
    let library: ArtifactLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var includeOutput = false
    @State private var format = Format.portable
    @State private var previewingReceipt = false
    @State private var copied = false
    @State private var exported = false
    @State private var capturedAt = Date()
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        let body = format == .portable ? (try? CodingPortableReceipt(report: report).json()) ?? "" : report.render(includeOutput: includeOutput, capturedAt: capturedAt)
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "doc.text", title: "Save workflow checkpoint",
                         detail: "Copy or save an exact evidence preview")
            Picker("Report format", selection: $format) { ForEach(Format.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).disabled(saved)
                .onChange(of: format) { _ in copied = false; exported = false; includeOutput = false; error = nil }
            if format == .detailed {
                Toggle("Include exact bounded check output excerpts", isOn: $includeOutput).disabled(saved)
                    .onChange(of: includeOutput) { _ in copied = false; exported = false; error = nil }
            }
            Text(format == .portable
                ? "Unsigned history. Excludes goals, filenames, commands, filters, source, logs, dates and IDs. You can paste Minimal JSON into the offline iPhone receipt reader."
                : "Review the full text before copying or saving. The detailed report includes project paths, commands and goal. Optional logs may reveal secrets or source fragments.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: body).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(10).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if let error { Text(error).foregroundStyle(.orange).font(.callout) }
            HStack {
                Button(saved ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(ActionStyle(.quiet))
                Spacer()
                if format == .portable, CodingPortableReceipt.read(body) != nil {
                    Button("Preview receipt…") { previewingReceipt = true }.buttonStyle(ActionStyle(.quiet))
                        .help("Inspect the same summary available offline on iPhone.")
                }
                if !saved {
                    Button(copied ? "Copied" : "Copy") {
                        let clipboard = NSPasteboard.general
                        clipboard.clearContents()
                        copied = clipboard.setString(body, forType: .string)
                        error = copied ? nil : "Could not copy the receipt."
                    }.buttonStyle(ActionStyle(.secondary)).disabled(body.isEmpty)
                    Button(exported ? "Exported" : "Export file…") { export(body) }
                        .buttonStyle(ActionStyle(.secondary)).disabled(body.isEmpty)
                    Button("Save in Artifacts") {
                        library.flush()
                        guard !library.unsaved, let _ = library.create(title: format == .portable ? "Coding workflow receipt" : report.title, body: body, label: "Workflow checkpoint") else {
                            error = library.issue ?? "Could not create a checkpoint."
                            return
                        }
                        guard !library.unsaved else {
                            error = "Checkpoint is in memory but could not be saved to disk. Check the artifact library before trying again."
                            saved = true
                            return
                        }
                        saved = true
                    }.buttonStyle(ActionStyle(.primary)).keyboardShortcut(.defaultAction).disabled(body.isEmpty)
                } else if error == nil { Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }
        }.padding(22).frame(width: 700, height: 520)
            .sheet(isPresented: $previewingReceipt) {
                VStack(spacing: 12) {
                    if let receipt = CodingPortableReceipt.read(body) {
                        ScrollView { CompanionReceiptSummary(receipt: receipt).padding(.horizontal, 4) }
                    } else {
                        Text("This receipt cannot be previewed.")
                    }
                    Button("Done") { previewingReceipt = false }
                        .buttonStyle(ActionStyle(.primary)).keyboardShortcut(.cancelAction)
                }.padding(20).frame(width: 455, height: 570)
            }
    }

    private func export(_ body: String) {
        guard !body.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "Export reviewed workflow evidence"
        panel.prompt = "Export"
        panel.allowedContentTypes = format == .portable ? [.json] : [.plainText]
        panel.nameFieldStringValue = format == .portable ? "chipmunk-workflow-receipt.json" : "chipmunk-workflow-report.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(body.utf8).write(to: url, options: .atomic); exported = true; error = nil }
        catch { exported = false; self.error = "Could not save the reviewed report: " + error.localizedDescription }
    }
}
