import SwiftUI
import UniformTypeIdentifiers

struct PluginProviderWriteJournalBanner: View {
    @ObservedObject var journal: PluginProviderWriteJournal
    var body: some View {
        if let issue = journal.issue {
            Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if journal.busy {
            Label("One reviewed provider write is in progress. Additional writes wait for its receipt.", systemImage: "clock")
                .font(.caption).foregroundStyle(Color.readableSecondary)
        }
    }
}

/// The only visible durable receipt list is the currently selected project.
/// Account names, subjects, recipients, destinations and response IDs were
/// never written to this journal and cannot be exported from this view.
struct PluginProviderWriteJournalView: View {
    @ObservedObject var journal: PluginProviderWriteJournal
    let project: UUID?
    let scopeIsCurrent: (UUID) -> Bool
    let destinationPolicy: (URL) throws -> Void
    @State private var selected: Set<UUID> = []
    @State private var exportReview: PluginProviderReceiptExportReview?
    @State private var clearingProject: UUID?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Reviewed provider writes").font(.headline)
            Text("Local receipts survive restart. They record action, project scope, adapter revision, time and outcome only. No account, recipient, body, destination or provider response is stored. Uncertain writes are never retried automatically.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            PluginProviderWriteJournalBanner(journal: journal)
            if let project {
                let entries = journal.entries(project: project)
                if entries.isEmpty {
                    Text("No provider write receipts in this project.").font(.callout).foregroundStyle(Color.readableSecondary)
                        .frame(maxWidth: .infinity, minHeight: 70)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(entries) { entry in
                                HStack(alignment: .top, spacing: 5) {
                                    Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: { on in
                                        if on { selected.insert(entry.id) } else { selected.remove(entry.id) }
                                    })) { Text("Select " + entry.action.title) }
                                    .toggleStyle(.checkbox).labelsHidden().disabled(!entry.state.terminal || journal.busy || journal.issue != nil)
                                    row(entry)
                                }
                            }
                        }.padding(3)
                    }.frame(minHeight: 80, maxHeight: 240)
                }
                HStack {
                    Button("Reload receipts") { journal.reload(); error = journal.issue }
                        .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(journal.busy)
                    Spacer()
                    Button("Clear project receipts…") { clearingProject = project }
                        .buttonStyle(ActionStyle(.quiet, compact: true))
                        .disabled(journal.busy || journal.issue != nil || entries.isEmpty)
                }
                HStack {
                    Button("Select all finished") { selected = Set(entries.filter { $0.state.terminal }.map(\.id)) }
                        .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(journal.busy || journal.issue != nil || !entries.contains(where: { $0.state.terminal }))
                    if !selected.isEmpty {
                        Button("Clear selection") { selected = [] }.buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                    Spacer()
                    Button("Review export (\(selected.count))…") {
                        do {
                            guard scopeIsCurrent(project) else { throw ReviewedPrivateExportIssue.stale }
                            exportReview = try journal.reviewExport(project: project, selected: selected); error = nil
                        }
                        catch { self.error = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(selected.isEmpty || journal.busy || journal.issue != nil)
                }
            } else {
                Text("Open a project to inspect its provider write receipts. Other projects’ metadata is not shown here.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Button("Reload receipt storage") { journal.reload(); error = journal.issue }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(journal.busy)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .onChange(of: project) { _ in selected = []; exportReview = nil }
        .onChange(of: journal.records) { _ in
            selected.formIntersection(Set(journal.records.filter { $0.project == project && $0.state.terminal }.map(\.id)))
        }
        .sheet(item: $exportReview) { review in
            PluginProviderReceiptExportSheet(journal: journal, review: review, projectIsCurrent: { scopeIsCurrent(review.project) },
                                             destinationPolicy: destinationPolicy)
        }
        .confirmationDialog("Clear this project's local provider write receipts?", isPresented: Binding(get: { clearingProject != nil }, set: { if !$0 { clearingProject = nil } }),
                              titleVisibility: .visible) {
            Button("Clear project receipts", role: .destructive) {
                guard let expected = clearingProject, project == expected, scopeIsCurrent(expected) else { clearingProject = nil; return }
                do { try journal.clear(project: expected); selected = []; error = nil }
                catch { self.error = error.localizedDescription }
                clearingProject = nil
            }
            Button("Cancel", role: .cancel) { clearingProject = nil }
        } message: {
            Text("This forgets only the local metadata for this project. It does not undo provider actions or resolve uncertain outcomes. Check the provider before repeating any uncertain action.")
        }
    }

    private func row(_ entry: PluginProviderWriteRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: entry.action.plugin.symbol).foregroundStyle(Color.readableSecondary)
                Text(entry.action.title).font(.callout.weight(.medium))
                Spacer(minLength: 4)
                Text(entry.state.label).font(.caption.weight(.medium))
                    .foregroundStyle(entry.state == .uncertain ? Color.orange : Color.readableSecondary)
            }
            Text("Approved " + entry.approvedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let dispatch = entry.dispatchAt {
                Text("Dispatch began " + dispatch.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if let finish = entry.finishedAt {
                Text("Finished " + finish.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Text("Adapter r\(entry.pluginManifestRevision) · Write contract r\(entry.writeContractRevision)")
                .font(.caption2.monospaced()).foregroundStyle(Color.readableSecondary)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
    }
}


private struct PluginProviderReceiptExportSheet: View {
    @ObservedObject var journal: PluginProviderWriteJournal
    let review: PluginProviderReceiptExportReview
    let projectIsCurrent: () -> Bool
    let destinationPolicy: (URL) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: PluginProviderReceiptExportDestination?
    @State private var error: String?
    @State private var exported: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review redacted provider receipt export").font(.title2.bold())
            Text("Only the selected completed, not-sent or uncertain metadata is included. No project/operation IDs, accounts, recipients, targets, message text, credentials or remote receipt IDs. Times and outcome remain visible. This file cannot replay a write.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("SHA-256: " + review.export.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
            ScrollView {
                Text(verbatim: String(decoding: review.export.bytes, as: UTF8.self))
                    .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 160, maxHeight: 285)
            if let exported {
                Label("Exact private export saved", systemImage: "checkmark.circle.fill")
                Text(verbatim: exported.path).font(.caption.monospaced()).textSelection(.enabled)
            } else if let destination {
                Text("New file · no overwrite").font(.headline)
                Text(verbatim: destination.url.path).font(.caption.monospaced()).textSelection(.enabled)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(exported == nil ? "Cancel" : "Done") { dismiss() }.buttonStyle(ActionStyle(.quiet))
                Spacer()
                if exported == nil {
                    Button(destination == nil ? "Choose new file…" : "Choose another…") { choose() }
                        .buttonStyle(ActionStyle(.secondary)).disabled(journal.busy || journal.issue != nil || !projectIsCurrent())
                    if let destination {
                        Button("Export reviewed file") {
                            guard projectIsCurrent() else { error = PluginProviderReceiptExportProblem.stale.localizedDescription; return }
                            do {
                                try destinationPolicy(destination.url)
                                try journal.publishExport(review, project: review.project, destination: destination)
                                exported = destination.url; error = nil
                            } catch { self.error = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.primary)).disabled(journal.busy || journal.issue != nil || !projectIsCurrent())
                    }
                }
            }
        }.padding(24).frame(width: 580)
    }

    private func choose() {
        guard projectIsCurrent() else { error = PluginProviderReceiptExportProblem.stale.localizedDescription; return }
        let panel = NSSavePanel(); panel.title = "Choose a new provider receipt export file"
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Chipmunk provider receipts.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard projectIsCurrent() else { throw PluginProviderReceiptExportProblem.stale }
            try destinationPolicy(url)
            let next = try PluginProviderReceiptExportDestination.prepare(url, export: review.export)
            try destinationPolicy(next.url)
            destination = next; error = nil
        } catch { destination = nil; self.error = error.localizedDescription }
    }
}
