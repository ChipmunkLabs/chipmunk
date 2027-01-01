import Foundation
import SwiftUI

/// A repeat is a new task over newly reviewed sources, never a continuation
/// or replay. Only prior source-version digests and task settings are
/// retained; previous responses are never included in any worker prompt.
struct ProjectSubagentRepeatLink: Codable, Equatable {
    let baselineID: UUID
    let baselineReceipts: [ProjectSubagentSourceReceipt]

    func valid(for recordID: UUID, paths: [String]) -> Bool {
        baselineID != recordID && baselineReceipts.map { CodingExactPath.key($0.path) } == paths.map(CodingExactPath.key) &&
            baselineReceipts.allSatisfy(\.valid)
    }
}

struct ProjectSubagentRepetition {
    let link: ProjectSubagentRepeatLink
    let scope: ProjectSubagentScope
    let modelName: String

    init(baseline: ProjectSubagentRecord, receipts: [ProjectSubagentSourceReceipt]) {
        link = .init(baselineID: baseline.id, baselineReceipts: receipts)
        scope = baseline.scope
        modelName = baseline.modelName
    }

    init?(origin: ProjectSubagentRecord) {
        guard let link = origin.repeatLink else { return nil }
        self.link = link
        scope = origin.scope
        modelName = origin.modelName
    }
}

struct ProjectSubagentRepeatComparison: Identifiable {
    struct Source: Identifiable {
        let path: String
        let unchanged: Bool
        var id: Data { CodingExactPath.key(path) }
    }

    struct Pair: Identifiable {
        let before: ProjectSubagentResult
        let after: ProjectSubagentResult
        let baselineModel: String
        let repeatModel: String
        let previousText: String
        let currentText: String
        var id: UUID { after.id }
        var exactOutputMatch: Bool {
            before.state == .complete && after.state == .complete &&
                before.text.utf8.elementsEqual(after.text.utf8)
        }
        var comparisonLabel: String {
            guard before.state == .complete, after.state == .complete else {
                return "Coverage differs; no completed-output comparison."
            }
            return exactOutputMatch ? "Exact same generated response text." :
                "Generated response changed; this does not establish a fixed or new defect."
        }
    }

    let id = UUID()
    let baseline: ProjectSubagentRecord
    let current: ProjectSubagentRecord
    let sources: [Source]
    let pairs: [Pair]

    init(baseline: ProjectSubagentRecord, current: ProjectSubagentRecord) throws {
        guard baseline.valid, current.valid, current.phase != .working,
              current.matchesRepeatBaseline(baseline), let oldReceipts = baseline.sourceReceipts,
              let newReceipts = current.sourceReceipts else {
            throw ProjectProblem("The baseline and new review cannot be compared in this exact project/provider scope.")
        }
        self.baseline = baseline; self.current = current
        sources = zip(oldReceipts, newReceipts).map { .init(path: $0.path, unchanged: $0 == $1) }
        pairs = zip(baseline.results, current.results).map { before, after in
            func display(_ result: ProjectSubagentResult, record: ProjectSubagentRecord) -> String {
                if result.text.isEmpty { return result.issue ?? "No output recorded." }
                return result.candidate?.report(raw: result.text) ??
                    result.evidence?.report(raw: result.text, paths: record.paths) ?? result.text
            }
            return .init(before: before, after: after,
                         baselineModel: baseline.workerSetups?.first(where: { $0.role == before.role })?.modelID ?? baseline.modelName,
                         repeatModel: current.workerSetups?.first(where: { $0.role == after.role })?.modelID ?? current.modelName,
                         previousText: display(before, record: baseline), currentText: display(after, record: current))
        }
    }
}

struct ProjectSubagentRepeatComparisonView: View {
    let comparison: ProjectSubagentRepeatComparison
    @Environment(\.dismiss) private var dismiss
    @State private var selectedRole: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "arrow.triangle.2.circlepath", title: "Compare baseline and new review",
                         detail: "Fresh model calls · no previous output was supplied")
            Text("This compares recorded source versions and generated responses, not test results or verified bug fixes. Changed source version may reflect a new file identity or timestamp even if its content stayed the same.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Reviewed source versions · \(comparison.sources.filter { !$0.unchanged }.count) changed") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(comparison.sources) { source in
                        HStack {
                            Text(verbatim: source.path).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Label(source.unchanged ? "Same exact version" : "Version changed",
                                  systemImage: source.unchanged ? "equal.circle" : "arrow.triangle.2.circlepath")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.vertical, 7)
            }.font(.callout)
            Picker("Perspective", selection: $selectedRole) {
                ForEach(comparison.pairs) { pair in Text(pair.after.title).tag(Optional(pair.id)) }
            }
            if let pair = comparison.pairs.first(where: { $0.id == selectedRole }) {
                Text(pair.comparisonLabel).font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 14) {
                    receipt(title: "Baseline", model: pair.baselineModel, result: pair.before,
                            text: pair.previousText)
                    Divider()
                    receipt(title: "New review", model: pair.repeatModel, result: pair.after,
                            text: pair.currentText)
                }.frame(maxHeight: .infinity)
            } else { Spacer() }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 850, height: 620)
            .onAppear { selectedRole = comparison.pairs.first?.id }
    }

    private func receipt(title: String, model: String, result: ProjectSubagentResult, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(model + " · " + result.state.rawValue).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
