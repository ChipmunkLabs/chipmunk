import Foundation
import SwiftUI

/// Preview is tied to the complete artifact archive. Only old intermediate
/// revisions of unpinned artifacts may be removed; current bodies, approved
/// source notes, identities, project membership, and first/latest snapshots
/// are left in place. Nothing is removed automatically.
struct ArtifactRevisionCleanupPlan: Equatable {
    struct Removal: Identifiable, Equatable {
        let id: UUID
        let title: String
        let count: Int
    }
    let before: [Artifact]
    let after: [Artifact]
    let rows: [Removal]
    let expectedBytes: Int64
    var count: Int { rows.reduce(0) { $0 + $1.count } }

    init(artifacts: [Artifact], keepDays: Int, now: Date = Date()) throws {
        guard [90, 180, 365].contains(keepDays) else { throw CocoaError(.fileReadCorruptFile) }
        before = artifacts
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86400)
        var updated = artifacts
        var removals: [Removal] = []
        for i in updated.indices {
            let old = updated[i]
            guard !old.pinned, old.revisions.count > 6 else { continue }
            // Keep first and the last five in actual revision order, even
            // if a clock moved backward. Never alter the current body.
            let keep = Set([old.revisions[0].id] + old.revisions.suffix(5).map(\.id))
            updated[i].revisions = old.revisions.filter { keep.contains($0.id) || $0.created >= cutoff }
            let removed = old.revisions.count - updated[i].revisions.count
            if removed > 0 {
                updated[i].markEdited(at: old.modified) // Sync version advances without reordering.
                removals.append(.init(id: old.id, title: old.displayTitle, count: removed))
            }
        }
        after = updated; rows = removals
        let encoder = JSONEncoder()
        expectedBytes = Int64(max(0, try encoder.encode(before).count - encoder.encode(after).count))
    }
}

@MainActor
struct ArtifactHistoryStorageSettings: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: ArtifactLibrary
    let refreshed: () -> Void
    @State private var days = 180
    @State private var plan: ArtifactRevisionCleanupPlan?
    @State private var confirmation = false
    @State private var message = ""

    private var eligible: Bool {
        model.canReset && model.libraries != nil && !library.loadFailed && !library.unsaved &&
            library.revising == nil && library.proposal == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Old artifact versions", systemImage: "clock.arrow.circlepath")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Preview old intermediate revisions in unpinned Artifacts. Each current document, source evidence, first version and newest five versions stay intact. Pinned Artifacts and all other library data are excluded.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Keep versions from the last").font(.callout.weight(.medium))
                CompactWorkspaceTabs(label: "Keep recent versions", options: [90, 180, 365],
                                     selection: $days, title: { "\($0) days" })
            }.onChange(of: days) { _ in plan = nil; message = "" }
            Button("Preview version cleanup") {
                do { plan = try ArtifactRevisionCleanupPlan(artifacts: library.items, keepDays: days); message = "" }
                catch { plan = nil; message = "Couldn't calculate the cleanup preview." }
            }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!eligible)
            if !eligible {
                Text("A writable current library without a pending artifact revision or storage issue is needed to preview this cleanup.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let plan {
                Text("\(plan.count) older versions · " + ByteCountFormatter.string(fromByteCount: plan.expectedBytes, countStyle: .file) + " serialized data · preview only; actual free space may differ")
                    .font(.callout.weight(.semibold))
                if !plan.rows.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(plan.rows) { row in removalRow(row, plan: plan) }
                        }
                    }.frame(maxHeight: 128)
                }
                if plan.before != library.items {
                    Text("Artifacts changed; review a fresh preview.").font(.caption).foregroundStyle(Color.orange)
                }
                Button("Remove these versions…", role: .destructive) { confirmation = true }
                    .buttonStyle(ActionStyle(.danger, compact: true))
                    .disabled(!eligible || plan.count == 0 || plan.before != library.items)
            }
            if !message.isEmpty { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.07)).allowsHitTesting(false))
            .confirmationDialog("Permanently remove these old versions?", isPresented: $confirmation, titleVisibility: .visible) {
                Button("Remove versions", role: .destructive) {
                    guard let plan, eligible else { return }
                    if library.applyRevisionCleanup(plan) {
                        message = "Removed \(plan.count) selected old versions. Current documents and sources were kept."
                        self.plan = nil; refreshed()
                    } else { message = "Nothing removed. Storage or the artifact archive changed; preview again." }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only the \(plan?.count ?? 0) previewed historical versions are removed. This cannot be undone without a backup.")
            }
    }

    private struct OldVersionRow: Identifiable {
        let position: Int
        let revision: Artifact.Revision
        var id: UUID { revision.id }
    }

    private func removalRow(_ row: ArtifactRevisionCleanupPlan.Removal, plan: ArtifactRevisionCleanupPlan) -> some View {
        let prior = plan.before.first { $0.id == row.id }
        let kept = plan.after.first { $0.id == row.id }
        let retained: Set<UUID> = Set((kept?.revisions ?? []).map(\.id))
        let rows: [OldVersionRow] = (prior?.revisions ?? []).enumerated().compactMap { position, revision in
            retained.contains(revision.id) ? nil : OldVersionRow(position: position, revision: revision)
        }
        return DisclosureGroup {
            ForEach(rows) { item in
                HStack(alignment: .top, spacing: 7) {
                    Text("Version \(item.position + 1) · " + item.revision.label).lineLimit(2)
                    Spacer(minLength: 3)
                    Text(item.revision.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Color.readableSecondary)
                }.font(.caption2).padding(.vertical, 2)
            }
        } label: {
            HStack {
                Text(verbatim: row.title).lineLimit(1)
                Spacer()
                Text("\(row.count) versions").foregroundStyle(Color.readableSecondary)
            }.font(.caption)
        }
    }
}
