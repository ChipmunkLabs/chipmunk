import AppKit
import SwiftUI

/// Shared live/historical status presentation. Actual proof is presented
/// separately from the result text; pending and unknown rows never appear
/// as passed tests. Technical IDs and the exact raw export are collapsed.
struct ProjectSubagentQualificationSummary: View {
    let receipt: ProjectSubagentQualificationReceipt
    private var comparable: Bool { receipt.runs.count == 2 && receipt.runs.allSatisfy(\.comparableObservation) }
    private var phaseTitle: String {
        switch receipt.phase {
        case .finished: return comparable ? "Exact two-copy comparison observed" : "Finished without confirmed comparison"
        case .stopped: return "Stopped · incomplete comparison"
        case .interrupted: return "Interrupted · no automatic replay"
        case .prepared: return "Approved fixture prepared"
        case .baselineRunning: return "Baseline claim recorded"
        case .baselineComplete: return "Baseline observation retained"
        case .candidateRunning: return "Candidate claim recorded"
        }
    }
    private var phaseIcon: String {
        switch receipt.phase {
        case .finished: return comparable ? "checkmark.circle" : "exclamationmark.triangle"
        case .stopped, .interrupted: return "exclamationmark.triangle"
        default: return "clock"
        }
    }
    private var suite: String {
        receipt.test.isolatedSelection?.suite ?? (receipt.test.arguments.indices.contains(6) ? receipt.test.arguments[6] : "Unavailable class")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Label(phaseTitle, systemImage: phaseIcon).font(.headline)
                Text(receipt.comparison).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let issue = receipt.issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            namedTest
            ForEach(ProjectSubagentQualificationRun.Kind.allCases, id: \.self) { kind in runRow(kind) }
            sourceDetails
            boundary
            DisclosureGroup("Exact technical report") {
                Text(verbatim: receipt.report).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var namedTest: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Selected unittest").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim: suite + "." + receipt.test.name).font(.callout.weight(.medium)).textSelection(.enabled)
            Text(verbatim: receipt.test.source.path + ":" + String(receipt.test.line)).font(.caption).textSelection(.enabled)
            Label(receipt.execution.label, systemImage: receipt.execution.isIsolated ? "checkmark.shield" : "terminal")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }
    private func runRow(_ kind: ProjectSubagentQualificationRun.Kind) -> some View {
        let claim = receipt.claims.first(where: { $0.kind == kind })
        let run = receipt.runs.first(where: { $0.kind == kind })
        let title = kind == .baseline ? "1. Original baseline" : "2. Candidate copy"
        let status: String = run.map(\.label) ?? (claim == nil ? "Not dispatched" : "Claim recorded; no terminal observation. It may have run.")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.callout.weight(.semibold))
                Spacer()
                Text(run?.actualExit.map { "Exit " + String($0) } ?? "No exit observed").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(status).font(.caption).fixedSize(horizontal: false, vertical: true)
            if let run {
                HStack(spacing: 12) {
                    Label(run.comparableObservation ? "Exact observation" : "Unconfirmed comparison", systemImage: run.comparableObservation ? "checkmark.circle" : "questionmark.circle")
                    if run.cleanupIssue == nil && run.actualExit != nil { Label("Cleanup confirmed", systemImage: "checkmark.circle") }
                }.font(.caption2).foregroundStyle(.secondary)
            }
            if let claim {
                DisclosureGroup("Technical run evidence") { technical(claim, run: run) }.font(.caption)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }
    private func technical(_ claim: ProjectSubagentQualificationReceipt.Claim, run: ProjectSubagentQualificationRun?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "Claim: " + claim.id.uuidString).textSelection(.enabled)
            Text(verbatim: "Payload SHA-256: " + claim.payloadDigest).textSelection(.enabled)
            if let run {
                Text("Private source versions unchanged: " + String(run.fixtureUnchanged))
                Text("Original reviewed versions unchanged: " + String(run.originalReviewedSourcesUnchanged))
                Text("Exact context unchanged: " + String(run.contextUnchanged))
                if let proof = run.isolatedProof {
                    Text("Restricted worker: " + proof.runtime + " · " + proof.outcome.rawValue)
                    Text(verbatim: "Runtime SHA-256: " + proof.runtimeDigest).textSelection(.enabled)
                    if let test = proof.receipt { Text(verbatim: "Observed test: " + test.path + " :: " + test.suite + "." + test.method + " · count " + String(test.testsRun)) }
                    if !proof.changedPaths.isEmpty { Text(verbatim: "Changed private paths: " + proof.changedPaths.joined(separator: ", ")) }
                }
                if let proof = run.trustedProof { Text(verbatim: "Trusted harness: " + proof.path + " :: " + proof.suite + "." + proof.method + " · count " + String(proof.testsRun)) }
                if let cleanup = run.cleanupIssue { Text(cleanup).foregroundStyle(.orange) }
                if !run.outputExcerpt.isEmpty {
                    Text(verbatim: run.outputExcerpt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if run.outputClipped { Text("Output excerpt clipped; exact output digest retained.").foregroundStyle(.secondary) }
                }
            } else { Text("No terminal process receipt is retained; no success or automatic replay is inferred.").foregroundStyle(.secondary) }
        }.font(.caption2).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
    }
    private var sourceDetails: some View {
        DisclosureGroup("\(receipt.sources.count) reviewed fixture paths") {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(receipt.sources, id: \.version.digest) { source in
                    Text(verbatim: source.version.path + " · " + String(source.bytes) + " bytes").font(.caption).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.callout)
    }
    private var boundary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Evidence boundary", systemImage: "info.circle").font(.caption.weight(.medium))
            Text("Only the selected private fixtures and named test were observed. No app-managed candidate edit was applied to the actual project. Historical evidence is not current test proof or full-project correctness.")
            Text(receipt.execution.warning)
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Historical view preserves an explicit exact raw copy/export alongside the
/// native summary. Width/height are adjustable for synthetic layout checks.
struct ProjectSubagentQualificationReceiptView: View {
    let receipt: ProjectSubagentQualificationReceipt
    let title: String
    let detail: String
    var save: (() -> Void)? = nil
    let close: () -> Void
    var width: CGFloat = 720
    var height: CGFloat = 540
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "testtube.2", title: title, detail: detail)
            ScrollView { ProjectSubagentQualificationSummary(receipt: receipt) }.frame(maxHeight: .infinity)
            HStack {
                Button(copied ? "Copied exact receipt" : "Copy exact receipt") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(receipt.report, forType: .string)
                }.buttonStyle(ActionStyle(.quiet))
                if let save { Button("Save in Artifacts", action: save).buttonStyle(ActionStyle(.quiet)).disabled(receipt.phase.active) }
                Spacer(); Button("Done", action: close).buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: width, height: height)
    }
}
