import Foundation
import SwiftUI

/// Inspect-only creation recovery. A historical matching content digest alone
/// is never authority to delete, overwrite, claim publication or replay.
struct ProjectCreationRecoveryView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var actions: ProjectActions
    @ObservedObject var work: CodingWorkspace
    let root: ProjectFolderScope
    var initialRecordID: UUID? = nil
    @State private var selected: UUID?
    @State private var inspection: ProjectCreationRecord.InspectionReceipt?
    @State private var inspectedID: UUID?
    @State private var confirmed = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    private var records: [ProjectCreationRecord] { (actions.creationRecords + actions.creationInspectionRecords).filter { $0.rootIdentity == root.identity } }
    private var selectedRecord: ProjectCreationRecord? { records.first { $0.id == selected } }
    private var current: Bool { work.root == root && !model.resetting }
    private var ready: Bool { current && !actions.busy && !actions.waiting && !work.reading }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "doc.badge.plus", title: "Created-file recovery", detail: root.url.lastPathComponent)
            Text("Creation recovery records exact publication metadata, not source text. Interrupted records are inspection evidence only. No action in this view deletes, overwrites or recreates a project file.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                List(selection: $selected) {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: record.path).lineLimit(1).truncationMode(.middle)
                            Text(label(record.state) + " · " + record.updated.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }.tag(record.id)
                    }
                }.frame(width: 250)
                if let record = selectedRecord {
                    detail(record)
                } else {
                    Text(records.isEmpty ? "No creation receipts in this project." : "Choose an exact historical receipt to inspect.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let message = issue ?? actions.creationJournalIssue { Text(verbatim: message).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
            }
        }.padding(22).frame(width: 790, height: 570)
            .onAppear {
                if let initialRecordID {
                    if records.contains(where: { $0.id == initialRecordID }) { selected = initialRecordID }
                    else { issue = "The exact creation receipt is no longer retained in this project." }
                } else { selected = records.first?.id }
            }
            .onChange(of: selected) { _ in inspection = nil; inspectedID = nil; confirmed = false; issue = nil }
    }

    private func label(_ state: ProjectCreationRecord.State) -> String {
        switch state {
        case .preparing: return "Publication in progress or uncertain"
        case .interrupted: return "Interrupted · inspect"
        case .created: return "Exact publication recorded"
        case .notCreated: return "No publication recorded"
        case .needsInspection: return "Needs inspection"
        case .acknowledged: return "Owner acknowledged"
        }
    }

    private func detail(_ record: ProjectCreationRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: record.path).font(.headline.monospaced()).textSelection(.enabled)
            Text(label(record.state)).font(.callout.weight(.medium)).foregroundStyle(record.state.unresolved ? Color.orange : Color.secondary)
            if actions.creationInspectionRecords.contains(where: { $0.id == record.id }) {
                Text("Historical read-only snapshot · no acknowledgement until the writable workspace is reopened.").font(.caption).foregroundStyle(.orange)
            }
            Text("Approved text size: \(record.intendedBytes.formatted()) bytes").font(.caption)
            Text("Written version receipt: " + (record.written == nil ? "Not confirmed" : "Exact digest recorded"))
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Button("Inspect current version") {
                do {
                    guard ready else { throw ProjectProblem("Open the exact original project and finish current actions first.") }
                    inspection = try record.inspectReceipt(in: root); inspectedID = record.id; confirmed = false; issue = nil
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).disabled(!ready)
            if inspectedID == record.id, let inspection {
                Text(inspection.status.rawValue).font(.callout.weight(.medium))
                    .foregroundStyle(inspection.status == .exactCreatedVersion ? Color.green : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Inspection is an observation at this moment. Equal text without the exact saved file identity is not proof of creation.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if record.state.unresolved {
                Toggle("I inspected the current path and understand that acknowledgement only marks this historical recovery reviewed.", isOn: $confirmed)
                    .font(.caption).fixedSize(horizontal: false, vertical: true).disabled(inspectedID != record.id || actions.creationJournalIssue != nil)
                Button("Acknowledge without changing files") {
                    do {
                        guard ready, confirmed, inspectedID == record.id, let inspection,
                              try record.inspectReceipt(in: root) == inspection else {
                            confirmed = false; throw ProjectProblem("The inspected current version changed. Inspect it again before acknowledgement.")
                        }
                        try actions.acknowledgeCreation(record.id, inspected: inspection, model: model); confirmed = false; issue = nil
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(!ready || !confirmed || inspectedID != record.id || actions.creationJournalIssue != nil)
            }
            Spacer()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8)
    }
}
