import ChipmunkCore
import SwiftUI

/// A separate explicit approval surface for one named check. Changing the
/// method invalidates the review. A second run requires a new sheet.
struct CodingProposalTrialView: View {
    let trial: CodingProposalTrial
    let route: IsolatedPythonRoute
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let activePlan: () -> UUID?
    let observed: (CodingProposalTrial.Result) -> Void

    @State private var choice = 0
    @State private var status: IsolatedPythonStatus?
    @State private var sourceFile = true
    @State private var reviewedSource = false
    @State private var reviewedTest = false
    @State private var running: Task<Void, Never>?
    @State private var started = false
    @State private var stopped = false
    @State private var result: CodingProposalTrial.Result?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    private var current: Bool {
        trial.plan.isUnexpired() && activePlan() == trial.id && model.current?.id == trial.plan.session &&
            work.root == trial.plan.root && work.index?.snapshot == trial.plan.source &&
            work.index?.sourceScopeBlocked == false && !work.reading && !model.isGenerating &&
            !model.changingProvider && !model.branchingChat && !model.resetting && !actions.busy && !actions.waiting
    }
    private var available: Bool {
        guard let status else { return false }
        return ProjectSubagentQualificationExecution(status: status) != nil
    }
    private var ready: Bool { available && !started && current && reviewedSource && reviewedTest && !route.isBusy() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "shield.checkered", title: "Test a copy before applying",
                         detail: "One Python unittest · two copied files · no project write")
            if let result {
                observation(result)
            } else {
                review
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if !current && running == nil && result == nil {
                Text("The project changed or the diff expired. Review a fresh diff.").font(.callout).foregroundStyle(.orange)
            }
            Divider()
            HStack {
                if let running {
                    ProgressView().controlSize(.small)
                    Text(stopped ? "Stopping…" : "Checking the private copy…")
                    Spacer()
                    Button("Stop") { stopped = true; running.cancel() }
                        .buttonStyle(ActionStyle(.danger)).disabled(stopped)
                } else if started {
                    Spacer()
                    Button("Back to diff") { dismiss() }.buttonStyle(ActionStyle(.primary))
                } else {
                    Button("Cancel") { dismiss() }.buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Run this test on a copy", action: run).buttonStyle(ActionStyle(.primary)).disabled(!ready)
                        .accessibilityIdentifier("coding-proposal-run-once")
                }
            }
        }.padding(22).frame(width: 710, height: 580)
            .interactiveDismissDisabled(running != nil)
            .task {
                do {
                    let value = try await route.status()
                    try Task.checkCancellation()
                    status = value
                    if !available { issue = "Restricted Python is unavailable. No check ran." }
                } catch is CancellationError {}
                catch { issue = "Restricted Python could not start. No other runner was used." }
            }
            .onChange(of: choice) { _ in reviewedSource = false; reviewedTest = false }
            .onDisappear { running?.cancel() }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker("Run one test", selection: $choice) {
                ForEach(trial.methods.indices, id: \.self) { index in
                    let method = trial.methods[index]
                    Text(verbatim: method.suite + "." + method.method).tag(index)
                }
            }
            HStack {
                Label(available ? "Restricted Python " + (status?.runtime ?? "") : "Restricted Python",
                      systemImage: "lock.shield")
                Spacer()
                Text("\(IsolatedPythonLimits.maximumSeconds) seconds · \(IsolatedPythonLimits.maximumOutputBytes / 1024) KB output limit")
            }.font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
            Text("The bundled App Sandbox worker receives only the two files below. It runs one method without network access. The project stays untouched. Only approve code you trust.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Picker("Copied files", selection: $sourceFile) {
                Text("Proposal · " + trial.source.file.id).tag(true)
                Text("Protected · " + trial.tests.id).tag(false)
            }.labelsHidden().pickerStyle(.segmented)
            let content = sourceFile ? trial.source.replacement : trial.tests.text
            Text(verbatim: (sourceFile ? trial.source.file.id : trial.tests.id) + " · \(content.utf8.count) bytes")
                .font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: content).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
            }.id(sourceFile).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if sourceFile {
                    Toggle("I reviewed this proposed source", isOn: $reviewedSource)
                } else {
                    Toggle("I reviewed this protected test file", isOn: $reviewedTest)
                }
                Spacer()
                Text("\((reviewedSource ? 1 : 0) + (reviewedTest ? 1 : 0)) of 2 reviewed")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }.disabled(started || !current || !available)
    }

    private func observation(_ result: CodingProposalTrial.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CodingProposalTrialBadge(result: result)
            Text("This run made no project edits. Applying the diff and running project checks each need a separate approval.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("Copied test output").font(.headline)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: result.output.isEmpty ? "(No captured output)" : result.output)
                    .font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding(12)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func run() {
        guard ready, let status, let index = work.index, trial.methods.indices.contains(choice) else { return }
        started = true
        running = Task { @MainActor in
            defer { running = nil }
            do {
                let approval = try CodingProposalTrial.Approval(trial: trial, method: trial.methods[choice], runtime: status)
                let outcome = try await approval.run(route: route, index: index, session: model.current?.id,
                                                     currentPlan: { current ? trial.id : nil })
                try Task.checkCancellation()
                result = outcome
                observed(outcome)
            } catch is CancellationError { issue = "Stopped. No successful copy result was recorded." }
            catch { issue = error.localizedDescription }
        }
    }
}

struct CodingProposalTrialBadge: View {
    let result: CodingProposalTrial.Result
    private var color: Color {
        switch result.state {
        case .passed: return .green
        case .failed: return .red
        case .unconfirmed: return .orange
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: result.state == .passed ? "checkmark.circle.fill" :
                    result.state == .failed ? "xmark.circle.fill" : "questionmark.circle.fill")
                .font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(result.headline).font(.headline)
                Text(verbatim: result.method + " · " + result.detail).font(.caption).textSelection(.enabled)
                    .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
    }
}
