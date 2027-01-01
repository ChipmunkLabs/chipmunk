import AppKit
import SwiftUI

/// Identical review rows for live and historical observations. This never
/// presents a winner, score, edit action or current test assertion.
struct ProjectSubagentQualificationMatrixSummary: View {
    let receipt: ProjectSubagentQualificationMatrixReceipt
    let titleFor: (UUID) -> String
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("One original baseline · \(receipt.alternatives.count) independent candidate copies")
                .font(.headline)
            Text(verbatim: receipt.test.source.path + ":" + String(receipt.test.line) + " · " + receipt.test.name)
                .font(.caption).textSelection(.enabled)
            Text(receipt.execution.label + " · " + receipt.phase.rawValue).font(.caption).foregroundStyle(.secondary)
            if let issue = receipt.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
            ForEach(0..<receipt.count, id: \.self) { step in row(step) }
            DisclosureGroup("Full exact historical receipt") {
                Text(verbatim: receipt.report).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)
            Text("Only these copies and the selected test were observed. No candidate was automatically chosen, combined or applied. Historical evidence does not establish current full-project correctness.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func row(_ step: Int) -> some View {
        let title = step == 0 ? "Shared original baseline" : titleFor(receipt.alternatives[step - 1].id)
        let run = receipt.runs.indices.contains(step) ? receipt.runs[step] : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: title).font(.callout.weight(.medium))
                Spacer()
                Text(run?.actualExit.map { "Exit " + String($0) } ?? "No exit observed").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(receipt.status(at: step)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if receipt.claims.indices.contains(step) {
                DisclosureGroup("Technical run evidence") { technical(step, run: run) }.font(.caption)
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
    private func technical(_ step: Int, run: ProjectSubagentQualificationRun?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let claim = receipt.claims[step]
            Text(verbatim: "Claim " + claim.id.uuidString).textSelection(.enabled)
            Text(verbatim: "Payload SHA-256: " + claim.payloadDigest).textSelection(.enabled)
            if let run {
                Text("Private fixture unchanged: " + String(run.fixtureUnchanged) + " · original versions unchanged: " + String(run.originalReviewedSourcesUnchanged))
                if let proof = run.isolatedProof {
                    Text("Restricted worker " + proof.runtime + " · " + proof.outcome.rawValue + " · cleanup " + String(proof.cleanupConfirmed))
                    Text(verbatim: "Runtime SHA-256: " + proof.runtimeDigest).textSelection(.enabled)
                    if let observed = proof.receipt { Text(verbatim: observed.path + "::" + observed.suite + "." + observed.method + " · count " + String(observed.testsRun)) }
                    if !proof.changedPaths.isEmpty { Text(verbatim: "Changed private paths: " + proof.changedPaths.joined(separator: ", ")) }
                }
                if let cleanup = run.cleanupIssue { Text(cleanup).foregroundStyle(.orange) }
                if !run.outputExcerpt.isEmpty { Text(verbatim: run.outputExcerpt).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                if run.outputClipped { Text("Output excerpt clipped; exact output digest retained.").foregroundStyle(.secondary) }
            } else { Text("No terminal process receipt is retained.").foregroundStyle(.secondary) }
        }.font(.caption2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}

struct ProjectSubagentQualificationMatrixReceiptView: View {
    let receipt: ProjectSubagentQualificationMatrixReceipt
    let titleFor: (UUID) -> String
    var save: (() -> Void)? = nil
    let close: () -> Void
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "rectangle.split.3x1", title: "Saved private candidate matrix", detail: receipt.phase.active ? "In-progress saved claims · no terminal proof for pending jobs" : "Historical independent fixture observations · no current test proof")
            ScrollView { ProjectSubagentQualificationMatrixSummary(receipt: receipt, titleFor: titleFor) }.frame(maxHeight: .infinity)
            HStack {
                Button(copied ? "Copied exact receipt" : "Copy exact receipt") {
                    NSPasteboard.general.clearContents(); copied = NSPasteboard.general.setString(receipt.report, forType: .string)
                }.buttonStyle(ActionStyle(.quiet))
                if let save { Button("Save receipt in Artifacts", action: save).buttonStyle(ActionStyle(.quiet)).disabled(receipt.phase.active) }
                Spacer(); Button("Done", action: close).buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 760, height: 620)
    }
}
