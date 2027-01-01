import Foundation
import Darwin
import SwiftUI

/// Metadata-only local check catalog. It does not run --version, a build,
/// a script, dependency resolution or a model. Executable discovery is not
/// proof that the runner or its dependencies are functional.
struct ProjectRunnerReadiness: Sendable {
    struct Row: Identifiable, Sendable {
        var id: ProjectCheck { runner }
        let runner: ProjectCheck
        let recognizedManifest: Bool
        let process: ProjectProcess?
        var status: String {
            process == nil ? "Prerequisite unavailable" :
                (recognizedManifest ? "Preset resolves · manifest found" : "Preset resolves · manifest unconfirmed")
        }
    }
    let root: ProjectFolderScope
    let indexID: UUID
    let rows: [Row]

    static func inspect(index: ProjectIndex) throws -> Self {
        let root = index.root
        let fd = try root.openRoot()
        defer { close(fd) }
        let rows = try ProjectCheck.allCases.map { runner in
            try Task.checkCancellation()
            return Row(runner: runner, recognizedManifest: runner.hasManifest(in: root), process: runner.process(in: root))
        }
        return .init(root: root, indexID: index.snapshot, rows: rows)
    }
    func reviewed(_ runner: ProjectCheck, index: ProjectIndex) throws -> ProjectProcess {
        guard index.root == root, index.snapshot == indexID,
              let row = rows.first(where: { $0.runner == runner }), let captured = row.process,
              let current = runner.process(in: root),
              CodingVerificationCheck.sameInvocation(captured, current),
              captured.sameWrapper(as: current), ProjectCheck.permits(captured, in: root) else {
            throw ProjectProblem("The selected preset, wrapper or project changed. Refresh this readiness review.")
        }
        return captured
    }
}

struct ProjectRunnerReadinessSheet: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    let index: ProjectIndex
    let sessionID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: ProjectRunnerReadiness?
    @State private var selected: ProjectCheck?
    @State private var onlyResolvable = false
    @State private var loading: UUID?
    @State private var task: Task<ProjectRunnerReadiness, Error>?
    @State private var issue: String?
    init(model: ChatViewModel, work: CodingWorkspace, index: ProjectIndex) {
        self.model = model; self.work = work; self.index = index; sessionID = model.current?.id
    }
    private var stale: Bool {
        model.resetting || work.index?.snapshot != index.snapshot || work.root != index.root || model.current?.id != sessionID
    }
    private var rows: [ProjectRunnerReadiness.Row] { (snapshot?.rows ?? []).filter { !onlyResolvable || $0.process != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "wrench.and.screwdriver", title: "Local coding check readiness",
                detail: "Inspect fixed supported runner paths and known project manifests. This does not launch a command, install dependencies, read credentials, run tests, or call a model.")
            HStack {
                Text(snapshot.map { "\($0.rows.filter { $0.process != nil }.count) of \($0.rows.count) presets resolve" } ?? "No checks inspected yet")
                    .font(.callout.weight(.medium))
                Spacer()
                Toggle("Only resolvable", isOn: $onlyResolvable).toggleStyle(.checkbox)
                if loading != nil { ProgressView().controlSize(.small); Button("Stop") { stop() } }
                else { Button(snapshot == nil ? "Inspect environment" : "Refresh") { scan() }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(stale) }
            }
            if snapshot != nil {
                HSplitView {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(rows) { row in
                                Button {
                                    selected = row.runner; issue = nil
                                } label: {
                                    HStack(alignment: .top, spacing: 7) {
                                        Image(systemName: row.process == nil ? "exclamationmark.circle" : "checkmark.circle")
                                            .foregroundStyle(row.process == nil ? Color.warmAccent : Color.green)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(row.runner.rawValue).font(.callout.weight(.semibold))
                                            Text(row.status).font(.caption).foregroundStyle(Color.readableSecondary)
                                        }
                                        Spacer(minLength: 0)
                                    }.padding(7).background(selected == row.runner ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                }.buttonStyle(.plain).accessibilityAddTraits(selected == row.runner ? .isSelected : [])
                            }
                        }
                    }.frame(minWidth: 235, idealWidth: 270)
                    VStack(alignment: .leading, spacing: 8) {
                        if let selected, let row = snapshot?.rows.first(where: { $0.runner == selected }) {
                            Text(row.runner.rawValue).font(.headline)
                            Text(row.runner.isQualityCheck ? "Non-test quality check" : "Test runner").font(.caption.weight(.medium))
                            Text(row.status).font(.callout).foregroundStyle(row.process == nil ? Color.warmAccent : Color.readableSecondary)
                            if let process = row.process {
                                Text("Exact fixed invocation").font(.caption.weight(.semibold))
                                ScrollView(.horizontal) {
                                    Text(verbatim: process.commandLine).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(8)
                                }.background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                if row.runner.supportsFilter { Text("For a named test, use Discover named tests or Guided coding instead. This review is the full fixed check.").font(.caption).foregroundStyle(Color.readableSecondary) }
                            }
                            Text(row.runner.prerequisiteHint).font(.callout).foregroundStyle(Color.readableSecondary)
                            Spacer()
                            if row.process != nil {
                                Button("Review this check…") { prepare(row.runner) }
                                    .buttonStyle(ActionStyle(.primary))
                                    .disabled(stale || model.isGenerating || model.projectActions.busy || model.projectActions.waiting)
                            }
                        } else { Text("Choose a preset to inspect").font(.callout).foregroundStyle(Color.readableSecondary) }
                    }.padding(.leading, 8).frame(minWidth: 320, maxWidth: .infinity, alignment: .topLeading)
                }.frame(height: 330)
            } else {
                VStack(spacing: 7) {
                    Image(systemName: "terminal").font(.system(size: 30))
                    Text("Check what is installed before running anything").font(.headline)
                    Text("Local toolchain paths and project manifests only.").font(.caption)
                }.foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, minHeight: 200)
            }
            Text("A resolvable preset is not a successful build or a guarantee of installed dependencies. Approved project tools run under your macOS permissions; choose trusted code.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if stale || issue != nil { Text(stale ? "Project or conversation changed. Close and review again." : issue ?? "").foregroundStyle(Color.warmAccent).font(.callout) }
            HStack { Spacer(); Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 705).background(WorkspaceBackground()).onDisappear { stop() }
    }

    private func scan() {
        guard !stale else { return }
        stop()
        let id = UUID(), captured = index
        loading = id; issue = nil; selected = nil
        let worker = Task.detached(priority: .userInitiated) { try ProjectRunnerReadiness.inspect(index: captured) }
        task = worker
        Task { @MainActor in
            do {
                let value = try await worker.value
                guard loading == id else { return }
                loading = nil; task = nil
                guard !stale else { issue = "Project changed during inspection."; return }
                snapshot = value
                selected = value.rows.first(where: { $0.process != nil })?.runner
            } catch {
                guard loading == id else { return }
                loading = nil; task = nil
                if !(error is CancellationError) { issue = error.localizedDescription }
            }
        }
    }
    private func stop() { loading = nil; task?.cancel(); task = nil }
    private func prepare(_ runner: ProjectCheck) {
        do {
            guard !stale, !model.isGenerating, let snapshot, let current = work.index else { throw ProjectProblem("Project changed or is busy.") }
            let process = try snapshot.reviewed(runner, index: current)
            try model.projectActions.request(.check(process), root: index.root, session: sessionID)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
