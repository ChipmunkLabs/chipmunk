import SwiftUI
import ChipmunkCore

private struct LargeChatRow: Identifiable {
    let file: StorageSummary.ChatFile
    let chat: SessionSummary
    var id: String { file.id }
}

struct StorageSettings: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var libraries: LibraryLocations
    @ObservedObject var schedule: ScheduleBook
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var summary: StorageSummary?
    @State private var scanning = false
    @State private var showLargest = false
    @State private var showOptimization = false
    @State private var inspectToken: UUID?
    @State private var inspectIssue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library storage").font(.headline).accessibilityAddTraits(.isHeader)
                Text(libraries.isTemporary ? "Temporary library" : libraries.label(libraries.active))
                    .font(.callout).foregroundStyle(Color.readableSecondary)
            }
            StorageOptimizationEntry(enabled: !model.resetting, open: { showOptimization = true })
            VStack(alignment: .leading, spacing: 16) {
                if let summary {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.size(summary.total)).font(.system(size: 31, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text(summary.partial || summary.skipped > 0 ? "Measured files only · partial scan" : "Measured library size")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }.accessibilityElement(children: .combine)
                    ForEach(StorageSummary.Category.allCases, id: \.self) { category in
                        if let bytes = summary.bytes[category], bytes > 0 {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(category.rawValue).font(.callout.weight(.medium))
                                    Spacer(minLength: 5)
                                    Text(Self.size(bytes)).font(.callout).monospacedDigit().foregroundStyle(Color.readableSecondary)
                                }
                                ProgressView(value: Double(bytes), total: Double(max(summary.total, 1)))
                                    .tint(theme.color).accessibilityLabel(category.rawValue).accessibilityValue(Self.size(bytes))
                            }
                        }
                    }
                    if summary.partial || summary.skipped > 0 {
                        Label("\(summary.skipped) unsafe or unreadable entries skipped; scanning may be limited.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.readableSecondary).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ProgressView("Measuring library files…").controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                }
                Text("Measures logical file sizes in this library, not project folders, model downloads, credentials or exported backups elsewhere. Restored copies inside the original library are listed separately.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if scanning && summary != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { refresh() } label: { Label("Refresh storage", systemImage: "arrow.clockwise") }
                        .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(scanning)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.07)).allowsHitTesting(false))
            if let summary, summary.measuredChatFiles > 0 {
                largestChatCard(summary)
            }

        }
        .task { refresh() }
        .onDisappear { inspectToken = nil }
        .sheet(isPresented: $showOptimization) {
            StorageOptimizationSheet(model: model, schedule: schedule, libraryLabel: libraries.isTemporary ? "Temporary library" : libraries.label(libraries.active), refreshed: refresh)
        }
    }

    private func largestChatCard(_ summary: StorageSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $showLargest) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Measured \(summary.measuredChatFiles) session files. Showing up to \(StorageSummary.largestChatLimit) largest readable filename entries, matched against the current chat list; there may be unlisted or unreadable chats. No message contents were read for this measurement.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    let rows = summary.largestChats.compactMap { row in model.sessions.first(where: { $0.id == row.id }).map { LargeChatRow(file: row, chat: $0) } }
                    if rows.isEmpty { Text("No measured files match visible saved chats. Refresh storage.").font(.caption).foregroundStyle(Color.readableSecondary) }
                    ForEach(rows) { row in
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: row.chat.title).font(.callout.weight(.semibold)).lineLimit(1)
                                Text("\(row.chat.messageCount) messages · \(row.chat.updatedAt.formatted(date: .abbreviated, time: .omitted))\(model.history.index.archived.contains(row.chat.id) ? " · Archived" : "")")
                                    .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(Self.size(row.file.bytes)).font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                            Button("Open") { inspectChat(row.file.id) }
                                .buttonStyle(ActionStyle(.secondary, compact: true))
                                .disabled(model.isGenerating || model.resetting || inspectToken != nil)
                                .accessibilityLabel("Open measured chat " + row.chat.title)
                        }.padding(5)
                    }
                    if let inspectIssue { Text(inspectIssue).font(.caption).foregroundStyle(Color.warmAccent) }
                    Text("These are logical on-disk sizes, not guaranteed recoverable space. Open a chat to inspect it and use existing owner-reviewed archive/export/delete controls. Nothing is removed here.")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }.padding(.top, 8)
            } label: {
                Label("Find large saved chats", systemImage: "doc.text.magnifyingglass").font(.headline)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
    }

    private func inspectChat(_ id: String) {
        guard !model.isGenerating, !model.resetting, inspectToken == nil,
              model.sessions.contains(where: { $0.id == id }) else { return }
        let token = UUID(); inspectToken = token; inspectIssue = nil
        Task { @MainActor in
            await model.openSession(id: id, authorized: { inspectToken == token })
            guard inspectToken == token else { return }
            inspectToken = nil
            guard model.current?.id == id else { inspectIssue = "Chat changed or became unavailable."; return }
            navigate(.chat)
        }
    }

    private func refresh() {
        guard !scanning else { return }
        scanning = true
        let root = libraries.directory
        Task {
            let snapshot = await Task.detached(priority: .utility) { StorageSummary.scan(root) }.value
            summary = snapshot
            scanning = false
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}


struct StorageOptimizationEntry: View {
    let enabled: Bool
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Optimize library storage", systemImage: "sparkles")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Review old scheduled results and eligible artifact versions, or inspect retained interrupted replies. Nothing is removed automatically; project folders, model downloads and credentials are outside this cleanup.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Review cleanup options…", action: open)
                .buttonStyle(ActionStyle(.primary)).disabled(!enabled)
                .accessibilityIdentifier("storage-optimize-open")
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.warmAccent.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.warmAccent.opacity(0.16)).allowsHitTesting(false))
    }
}

/// Category-specific review; opening this sheet creates no deletion plan.
/// Existing exact archive comparison and confirmation gates remain the only
/// mutation authority. Measurement and large-chat inspection stay in Storage.
struct StorageOptimizationSheet: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var schedule: ScheduleBook
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let libraryLabel: String
    let refreshed: () -> Void
    @State private var days = 90
    @State private var plan: StorageCleanupPlan?
    @State private var confirmation = false
    @State private var message = ""
    @State private var showReplyRecovery = false

    init(model: ChatViewModel, schedule: ScheduleBook, libraryLabel: String,
         initialPlan: StorageCleanupPlan? = nil, refreshed: @escaping () -> Void) {
        self.model = model; self.schedule = schedule; self.libraryLabel = libraryLabel; self.refreshed = refreshed
        _plan = State(initialValue: initialPlan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            SheetHeading(icon: "sparkles", title: "Optimize library storage", detail: libraryLabel)
            Text("Choose a category. Preview eligible removals and confirm them separately. Current chats, artifacts, project files, model downloads, credentials and backups elsewhere are not optimized here.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 11) {
                Label("Old scheduled results", systemImage: "sparkles").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Remove only completed scheduled results you already read. The newest result of each task, unread or unfinished results, chats, artifacts, tasks, credentials and project files stay untouched.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Keep recent results from the last").font(.callout.weight(.medium))
                    CompactWorkspaceTabs(label: "Keep recent results", options: [30, 90, 180], selection: $days, title: { "\($0) days" })
                }.onChange(of: days) { _ in plan = nil; message = "" }
                Button("Preview cleanup") {
                    do {
                        plan = try StorageCleanupPlan(archive: schedule.archive, days: days)
                        message = ""
                    } catch { message = "Couldn’t calculate a cleanup preview."; plan = nil }
                }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!canClean)
                    .accessibilityIdentifier("storage-schedule-preview")
                if !canClean {
                    Text("A writable library with no active run or storage issue is needed to preview cleanup.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let plan {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.shield").foregroundStyle(theme.color).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(plan.count) eligible old \(plan.count == 1 ? "result" : "results")").font(.callout.weight(.semibold)).monospacedDigit()
                                Text("\(Self.size(plan.expectedBytes)) of serialized data · preview only; actual free space may differ")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.accessibilityElement(children: .combine)
                        let removed = StorageOptimizationPreview.removedRuns(plan)
                        if !removed.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 5) {
                                    ForEach(removed) { run in
                                        HStack(alignment: .top, spacing: 8) {
                                            Text(verbatim: run.title).font(.caption.weight(.medium)).lineLimit(2)
                                            Spacer(minLength: 3)
                                            Text(run.started.formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2).foregroundStyle(Color.readableSecondary)
                                        }.padding(.vertical, 2)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 125).accessibilityLabel("Previewed schedule results")
                        }
                        if plan.before != schedule.archive {
                            Text("Results have changed. Refresh the preview first.").font(.caption).foregroundStyle(Color.warmAccent)
                        }
                        Button("Remove these results…", role: .destructive) { confirmation = true }
                            .buttonStyle(ActionStyle(.danger, compact: true)).disabled(plan.count == 0 || !canClean || plan.before != schedule.archive)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                }
                if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.07)).allowsHitTesting(false))
            ArtifactHistoryStorageSettings(model: model, library: model.artifacts, refreshed: refreshed)
            VStack(alignment: .leading, spacing: 9) {
                Label("Reply recovery", systemImage: "clock.arrow.circlepath").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Review private interrupted checkpoints that could not be attached to a verified prompt. Copy or export selected retained text without restoring a chat or running the model. Delete only the selected checkpoint when you no longer need it.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Button("Review retained checkpoints…") { showReplyRecovery = true }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(model.resetting)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.07)).allowsHitTesting(false))
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
            }
            Divider()
            HStack {
                Text("No cleanup runs automatically.").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(minWidth: 420, idealWidth: 690, maxWidth: 760,
                             minHeight: 480, idealHeight: 660, maxHeight: 720).background(WorkspaceBackground())
        .sheet(isPresented: $showReplyRecovery) { ReplyRecoveryInspector(model: model, changed: refreshed) }
        .confirmationDialog("Permanently remove these old, read schedule results?", isPresented: $confirmation, titleVisibility: .visible) {
            Button("Remove results", role: .destructive) { clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes only the \(plan?.count ?? 0) results shown in the preview. It cannot be undone without a backup.")
        }
    }

    private var canClean: Bool {
        model.canReset && schedule.hasStorage && !schedule.loadFailed && !schedule.needsFlush && schedule.active == nil
    }

    private func clean() {
        guard let plan, canClean else { return }
        if schedule.applyStorageCleanup(plan) {
            message = "Removed \(plan.count) results; serialized data decreased by \(Self.size(plan.expectedBytes)). Actual free disk space may differ."
            self.plan = nil
            refreshed()
        } else { message = "Nothing was removed. Storage or results changed; preview again." }
    }


    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}


enum StorageOptimizationPreview {
    static func removedRuns(_ plan: StorageCleanupPlan) -> [ScheduleRun] {
        let kept = Set(plan.after.runs.map(\.id))
        return plan.before.runs.filter { !kept.contains($0.id) }
    }
}
