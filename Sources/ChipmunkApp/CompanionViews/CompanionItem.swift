import SwiftUI

struct CompanionItem: View {
    let ref: SyncRef
    var initialBlockID: String? = nil
    var initialMatchRevision: String? = nil
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation

    var body: some View {
        Group {
            if let doc = client.document, doc.ref == ref {
                CompanionDetail(doc: doc, initialBlockID: initialBlockID, initialMatchRevision: initialMatchRevision)
            } else if client.loading {
                ProgressView("Opening on Mac…")
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        CompanionEmpty(symbol: ref.area.symbol, title: client.online ? "Item unavailable" : "Offline",
                                       hint: "Reconnect to the Mac to open the latest copy.")
                        if client.hasDraft(for: ref) {
                            Text("Local draft").font(.headline)
                            TextEditor(text: Binding(get: { client.draft(for: ref) },
                                                     set: { client.setDraft($0, for: ref) }))
                                .accessibilityLabel("Local draft")
                                .frame(minHeight: 180).companionCard()
                        }
                        Button("Try again") { Task { await client.open(ref) } }
                            .buttonStyle(.bordered)
                    }.companionPage()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.companionPaper.ignoresSafeArea())
        .companionTitle(ref.area.title)
    }
}

private struct CompanionDetail: View {
    let doc: SyncDocument
    var initialBlockID: String? = nil
    var initialMatchRevision: String? = nil
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var decision: SyncCommand?
    @State private var nearBottom = true
    @State private var compareDraft: CompanionDraftConflict?
    @State private var compareVersion: CompanionVersionComparisonSnapshot?
    @State private var exportReview: CompanionExportSnapshot?
    @State private var discardDraftPrompt = false
    @State private var locatedSearchMatch = false

    private var isChat: Bool { [.chats, .miniChips, .chip].contains(doc.ref.area) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let searched = initialMatchRevision, searched != doc.revision {
                Label("This item changed since the search. Showing the available version; the original match may differ.",
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 8)
                    .accessibilityIdentifier("search-match-updated")
            }
            if let match = initialBlockID, !doc.blocks.contains(where: { $0.id == match }) {
                HStack(spacing: 7) {
                    Text(doc.older == nil ? "The selected search match is not in this copy."
                                          : "The selected search match may be in earlier messages.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if doc.older != nil {
                        Button("Load earlier") { Task { await client.older() } }.font(.caption)
                            .disabled(client.busy || client.loading || !client.online)
                    }
                }.padding(.horizontal, 14).padding(.bottom, 8)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if doc.older != nil {
                            Button("Load earlier messages") { Task { await client.older() } }
                                .disabled(client.busy || client.loading || !client.online)
                        }
                        if doc.blocks.isEmpty {
                            CompanionEmpty(symbol: doc.ref.area.symbol, title: doc.entry.title,
                                           hint: isChat ? "Start a conversation on your Mac." : doc.entry.subtitle)
                        }
                        if doc.ref.area == .code && doc.ref.id.hasPrefix("git:") {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                if let status = doc.gitStatus, status.ref == doc.ref,
                                   status.available(at: timeline.date), doc.actions.isEmpty, client.online, client.connected {
                                    CompanionGitStatus(status: status)
                                } else {
                                    CompanionEmpty(symbol: "lock", title: "Shared Git snapshot unavailable",
                                                   hint: "The Mac must review a new live Git snapshot. Selected status is never opened offline.")
                                }
                            }
                        } else if doc.ref.area == .code && doc.ref.id.hasPrefix("source:") {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                if let excerpt = doc.sourceExcerpt, excerpt.ref == doc.ref,
                                   excerpt.available(at: timeline.date), doc.actions.isEmpty, client.online, client.connected {
                                    CompanionSourceExcerpt(excerpt: excerpt)
                                } else {
                                    CompanionEmpty(symbol: "lock", title: "Shared source unavailable",
                                                   hint: "The Mac must review a new live excerpt. Source lines are never opened offline.")
                                }
                            }
                        } else if doc.ref.area == .code && doc.ref.id.hasPrefix("guided:") {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                if let progress = doc.guidedProgress, progress.ref == doc.ref,
                                   progress.available(at: timeline.date), doc.actions.isEmpty, client.online, client.connected {
                                    CompanionGuidedProgress(progress: progress)
                                } else {
                                    CompanionEmpty(symbol: "lock", title: "Shared checkpoint unavailable",
                                                   hint: "Request a new live checkpoint share on the Mac. Guided status is never opened offline.")
                                }
                            }
                        } else if doc.ref.area == .code && doc.ref.id.hasPrefix("diagnostics:") {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                if let snapshot = doc.codingDiagnostics, snapshot.ref == doc.ref,
                                   snapshot.available(at: timeline.date), doc.actions.isEmpty, client.online, client.connected {
                                    CompanionSharedDiagnostics(snapshot: snapshot)
                                } else {
                                    CompanionEmpty(symbol: "lock", title: "Shared diagnostics unavailable",
                                                   hint: "Request a new share from the Mac. Selected problem rows are never opened offline.")
                                }
                            }
                        } else if doc.ref.area == .code && doc.ref.id.hasPrefix("report:") {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                if let report = doc.codingReport, report.ref == doc.ref, report.available(at: timeline.date),
                                   client.online, client.connected {
                                    CompanionSharedCodingReport(report: report)
                                } else {
                                    CompanionEmpty(symbol: "lock", title: "Shared review unavailable",
                                                   hint: "Reconnect or request a new share from the Mac. Reports are never opened from the offline cache.")
                                }
                            }
                        } else if let receipt = doc.codingReceipt, receipt.ref == doc.ref {
                            CompanionCodingReceipt(receipt: receipt)
                        } else {
                            ForEach(doc.blocks) { block in
                                Group {
                                    if isChat && (block.kind == .user || block.kind == .assistant) {
                                        CompanionBubble(block: block, exportAction: exportAction(for: block))
                                    } else {
                                        CompanionContent(block: block, exportAction: exportAction(for: block))
                                    }
                                }.id("block-" + block.id)
                                if block.kind == .version && CompanionVersionComparisonSnapshot.canCompare(document: doc, blockID: block.id) {
                                    Button("Compare exact versions") {
                                        guard client.connected, let current = client.document,
                                              current.ref == doc.ref, current.revision == doc.revision else { return }
                                        compareVersion = CompanionVersionComparisonSnapshot.capture(document: current, blockID: block.id)
                                    }.buttonStyle(.bordered).disabled(!client.connected)
                                        .accessibilityHint("Read-only preview. Does not restore or save the document.")
                                }
                                if block.kind == .version && doc.command(.restoreVersion, option: block.id).matches(doc, catalog: client.catalog) {
                                    // Existing exact control-granted restore stays a separate
                                    // confirmation; comparison itself does not grant or run it.
                                    Button("Restore this version…") { decision = doc.command(.restoreVersion, option: block.id) }
                                        .buttonStyle(.bordered).disabled(!client.canAct)
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                            .onAppear { nearBottom = true }.onDisappear { nearBottom = false }
                    }.companionPage()
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await client.refresh() }
                .onAppear {
                    if let match = initialBlockID {
                        if doc.blocks.contains(where: { $0.id == match }) {
                            proxy.scrollTo("block-" + match, anchor: .top)
                            locatedSearchMatch = true
                            nearBottom = false
                        }
                    } else if isChat { proxy.scrollTo("end", anchor: .bottom) }
                    else if doc.ref.area == .code, doc.ref.id.hasPrefix("offer:"),
                            let offer = doc.activeApproval(at: Date()) {
                        proxy.scrollTo("block-" + offer.id, anchor: .top)
                    }
                }
                .onChange(of: doc.blocks.map(\.id)) { _ in
                    if !locatedSearchMatch, let match = initialBlockID,
                       doc.blocks.contains(where: { $0.id == match }) {
                        proxy.scrollTo("block-" + match, anchor: .top)
                        locatedSearchMatch = true
                        nearBottom = false
                    }
                }
                .onChange(of: doc.revision) { _ in
                    if isChat && initialBlockID == nil && nearBottom { proxy.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if isChat && !nearBottom {
                        Button { proxy.scrollTo("end", anchor: .bottom) } label: {
                            Label("Latest", systemImage: "arrow.down")
                        }.buttonStyle(.bordered).padding(.bottom, 6)
                    }
                }
            }
            if isChat && (client.control || client.hasDraft(for: doc.ref)) {
                composer
            } else if doc.actions.contains(.edit) ||
                        (doc.ref.area == .artifacts && (client.hasDraft(for: doc.ref) ||
                         (client.control && doc.completeEditableBody != nil))) {
                editor
            }
            if doc.actions.contains(.approve) || doc.actions.contains(.decline) {
                approvalControls
            }
        }
        .sheet(item: $exportReview) { snapshot in
            CompanionExportReview(snapshot: snapshot, client: client)
        }
        .sheet(item: $compareDraft) { snapshot in
            CompanionDraftComparison(snapshot: snapshot, adopt: {
                if client.adoptLatest(for: snapshot.ref, reviewedRevision: snapshot.revision,
                                      reviewedCurrent: snapshot.current, reviewedDraft: snapshot.draft) { compareDraft = nil }
            }, merge: { review in
                if client.applyMergedDraft(review) { compareDraft = nil }
            })
        }
        .sheet(item: $compareVersion) { snapshot in
            CompanionVersionComparison(snapshot: snapshot, client: client)
        }
        .confirmationDialog("Discard this device's draft?", isPresented: $discardDraftPrompt, titleVisibility: .visible) {
            Button("Discard local draft", role: .destructive) { client.discardRecoveryDraft(for: doc.ref) }
            Button("Keep draft", role: .cancel) {}
        } message: { Text("This removes only the copy written on this device. It does not change the Mac.") }
        .confirmationDialog(decision?.action.label ?? "Confirm action",
                            isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } }),
                            titleVisibility: .visible, presenting: decision) { command in
            Button(command.action.label) { Task { await navigation.submit(command, using: client) } }
        } message: { command in
            if command.action == .restoreVersion,
               let version = doc.blocks.first(where: { $0.id == command.option && $0.kind == .version }) {
                Text("Restore version “\(version.title)” of “\(doc.entry.title)” on the Mac?")
            } else if command.action == .approve {
                Text("Apply the exact complete code diff you reviewed on the Mac? The host will recheck the offered edit and revision before changing any file.")
            } else if command.action == .decline {
                Text("Reject this exact offered edit on the Mac? This dismisses the decision without applying the patch.")
            } else {
                Text("Apply this change to “\(doc.entry.title)” on the Mac?")
            }
        }
    }

    private func exportAction(for block: SyncBlock) -> (() -> Void)? {
        guard client.connected, CompanionExportSnapshot.canReview(document: doc, blockID: block.id) else { return nil }
        return {
            guard client.connected, client.document?.ref == doc.ref else { return }
            exportReview = CompanionExportSnapshot.capture(
                document: doc, blockID: block.id, online: client.online,
                cachedAt: client.documentCachedAt ?? (!client.online ? client.lastHostResponse : nil))
        }
    }

    private var draft: Binding<String> {
        Binding(get: { client.draft(for: doc.ref) }, set: { client.setDraft($0, for: doc.ref) })
    }

    private var composer: some View {
        let bytes = draft.wrappedValue.utf8.count
        let canSend = doc.actions.contains(.send) && client.canAct && client.documentCachedAt == nil
        return VStack(alignment: .leading, spacing: 5) {
            if !client.online || client.documentCachedAt != nil || !doc.actions.contains(.send) || client.pending != nil {
                Label(client.pending != nil ? "Unconfirmed action · New text stays on this device" :
                        !client.online || client.documentCachedAt != nil ? "Offline draft · Nothing will send automatically" :
                        !client.control ? "Read only" : "Draft only · Send when the Mac is ready",
                      systemImage: !client.online ? "wifi.slash" : "pencil.line")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: draft, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain).padding(12)
                    .background(Color.companionSurface, in: RoundedRectangle(cornerRadius: 20))
                    .disabled(!client.control).accessibilityIdentifier("phoneMessageDraft")
                Button {
                    let command = doc.command(.send, text: draft.wrappedValue)
                    Task { await navigation.submit(command, using: client) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 38))
                        .frame(minWidth: 44, minHeight: 44)
                }.buttonStyle(.plain).foregroundStyle(Color.companionAccent)
                    .accessibilityLabel("Send message")
                    .disabled(!canSend || bytes > SyncAction.send.textByteLimit ||
                              draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if bytes > SyncAction.send.textByteLimit {
                Text("Message exceeds the 96 KB link limit. Shorten it before sending.")
                    .font(.caption).foregroundStyle(.red)
            }
        }.padding(12)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            if client.hasDraft(for: doc.ref) {
                if !client.online || client.documentCachedAt != nil || !doc.actions.contains(.edit) {
                    Label("Local draft · Saving requires the current Mac version", systemImage: "pencil.line")
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextEditor(text: draft).frame(minHeight: 95, maxHeight: 180)
                    .accessibilityLabel("Draft document text")
                    .disabled(!client.control)
                if client.draftConflict(for: doc.ref) {
                    Button("Compare with Mac version") {
                        guard let body = doc.completeEditableBody else { return }
                        compareDraft = CompanionDraftConflict(ref: doc.ref, title: doc.entry.title,
                                                                revision: doc.revision, current: body,
                                                                draft: draft.wrappedValue, merge: client.prepareDraftMerge(for: doc.ref))
                    }.buttonStyle(.bordered)
                        .disabled(!client.online || client.documentCachedAt != nil || doc.completeEditableBody == nil)
                }
                if draft.wrappedValue.utf8.count > SyncAction.edit.textByteLimit {
                    Text("Document exceeds the 256 KB link limit. Keep the full draft locally or shorten it before saving.")
                        .font(.caption).foregroundStyle(.red)
                }
                let actionsLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                actionsLayout {
                    Button("Discard draft") { discardDraftPrompt = true }
                        .disabled(client.pending?.target == doc.ref || client.busy)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button("Save changes") { decision = doc.command(.edit, text: draft.wrappedValue) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!client.canAct || client.documentCachedAt != nil ||
                                  !doc.actions.contains(.edit) || client.draftConflict(for: doc.ref) ||
                                  doc.completeEditableBody == nil || draft.wrappedValue.utf8.count > SyncAction.edit.textByteLimit)
                }
            } else {
                Button(doc.actions.contains(.edit) ? "Edit document" : "Prepare a local draft") {
                    if let body = doc.completeEditableBody { client.setDraft(body, for: doc.ref) }
                }.buttonStyle(.bordered).disabled(!client.control || doc.completeEditableBody == nil)
            }
        }.padding(12)
    }

    private var approvalControls: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let now = timeline.date
            let approval = doc.activeApproval(at: now)
            VStack(alignment: .leading, spacing: 8) {
                if let expiry = approval?.date {
                    HStack(spacing: 6) {
                        Label("Review available", systemImage: "checkmark.shield")
                        Spacer()
                        Text(expiry, style: .timer).monospacedDigit()
                    }.foregroundStyle(Color.companionAccent).font(.caption.weight(.medium))
                    Text("Inspect the full patch above. Approving applies only the offered edit on the Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Label("Review expired or unavailable. Refresh on the Mac.", systemImage: "clock.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.secondary)
                }
                let actionsLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                actionsLayout {
                    if doc.actions.contains(.decline) {
                        Button("Reject edit", role: .destructive) { decision = doc.command(.decline) }
                            .buttonStyle(.bordered)
                            .disabled(!client.canAct || !doc.command(.decline).matches(doc, catalog: client.catalog, at: now))
                    }
                    if doc.actions.contains(.approve) {
                        Button("Approve exact edit") { decision = doc.command(.approve) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!client.canAct || !doc.command(.approve).matches(doc, catalog: client.catalog, at: now))
                    }
                }
            }.padding(12)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: doc.entry.title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                if !doc.entry.subtitle.isEmpty {
                    Text(verbatim: doc.entry.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                }
                CompanionFlags(flags: doc.entry.flags)
                if let date = client.documentCachedAt {
                    Label("Previously opened copy · \(date.formatted())", systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("Refresh for the current Mac version. No host actions are available in this copy.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if client.busy { ProgressView().controlSize(.small) }
            Menu {
                Button("Refresh") { Task { await client.refresh() } }
                ForEach(doc.actions) { action in
                    actionItem(action).disabled(!client.canAct)
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Item actions").fixedSize()
        }.companionPage()
    }

    @ViewBuilder private func actionItem(_ action: SyncAction) -> some View {
        switch action {
        case .selectModel, .selectMode:
            Menu(action.label) {
                ForEach(action == .selectMode ? doc.modes : client.catalog.models) { choice in
                    Button(choice.title) {
                        let command = doc.command(action, option: choice.id)
                        Task { await navigation.submit(command, using: client) }
                    }
                }
            }
        case .move, .rename, .review, .saveNote, .handoff:
            Button(action.label) { navigation.form(action, for: doc) }
        case .send, .edit, .restoreVersion, .approve, .decline:
            EmptyView()
        case .newChat, .newArtifact, .newSchedule, .newProject:
            Button(action.label) { navigation.form(action) }
        default:
            Button(action.label) {
                let command = doc.command(action)
                if [.archive, .runNow, .disable, .enable, .resume, .pause].contains(action) {
                    decision = command
                } else {
                    Task { await navigation.submit(command, using: client) }
                }
            }
        }
    }
}

/// The owner shared either only the fixed role states or one reviewed
/// exact report. No generated text from a progress-only grant enters the UI.
struct CompanionSharedCodingReport: View {
    let report: SyncCodingReport
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                Label(report.mode.title, systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                Text(report.phase.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ProgressView(value: Double(report.completedCount), total: Double(max(1, report.workers.count)))
                    .accessibilityLabel("Completed model calls")
                    .accessibilityValue("\(report.completedCount) of \(report.workers.count)")
                Text("\(report.completedCount) of \(report.workers.count) model calls completed")
                    .font(.callout.weight(.medium))
                Text("Shared until \(report.expires.formatted(date: .omitted, time: .shortened)). Only this device can open the current live share.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(report.mode == .progressOnly
                     ? "Only role status is shared. Briefs, source paths, output and model prompts stay on the Mac. Request a separate report snapshot to read the findings."
                     : "You are viewing exactly the finished or interrupted report approved on the Mac. Model suggestions are not executed tests or verified edits.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            VStack(alignment: .leading, spacing: 10) {
                Text("Review roles").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(report.workers) { worker in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(worker.role.rawValue).font(.subheadline.weight(.medium))
                            Text(worker.state.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if worker.state == .running { ProgressView().controlSize(.small) }
                        else if worker.state == .complete { Image(systemName: "checkmark.circle").foregroundStyle(Color.companionAccent).accessibilityHidden(true) }
                        else if worker.state == .failed || worker.state == .interrupted { Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true) }
                    }
                    if worker.id != report.workers.last?.id { Divider() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            if report.mode == .exactSnapshot, let snapshot = report.snapshot {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: report.snapshotTitle ?? "Exact report snapshot").font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if report.phase != .complete {
                        Text("Partial or interrupted output · review carefully on the Mac")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Text(verbatim: snapshot).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
        }.accessibilityIdentifier("phoneSharedCodingReport")
    }
}

/// Distinguishes a real process exit from test execution evidence, without
/// presenting an inferred "all tests pass" badge or making any command.
struct CompanionCodingReceipt: View {
    let receipt: SyncCodingReceipt
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var followUp: CompanionCodingFollowUpOrigin?
    @State private var followUpIssue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Read-only local receipt", systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                Text(receipt.displayState.title).font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if receipt.displayState == .running {
                    ProgressView("Waiting for the Mac's recorded result")
                }
                if receipt.displayState == .awaitingMacReview {
                    Text("There is no remote approval for this activity. Review and approve separately on the Mac or open a specific edit offered to this device.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if receipt.displayState == .finishedUnknown || receipt.displayState == .unknown {
                    Text("A complete exit/evidence receipt is unavailable. Inspect the original activity on the Mac before retrying.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let evidence = receipt.check, evidence.valid {
                    Divider()
                    Text(evidence.runner.rawValue).font(.headline)
                    Label("Actual process exit \(evidence.actualExit)", systemImage: evidence.actualExit == 0 ? "terminal" : "exclamationmark.circle")
                        .font(.body.weight(.semibold))
                    Text(evidence.explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Runner output is an observation, not an attestation that the entire task is correct.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Local commands, paths, source text and raw test output stay on the Mac. This page cannot run or approve a check.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if client.control, !client.codingMonitor, client.online,
                   ![.awaitingMacReview, .running].contains(receipt.displayState) {
                    Button("Prepare local chat draft…") {
                        guard client.canAct, client.documentCachedAt == nil,
                              let reviewed = CompanionCodingFollowUpOrigin.capture(document: client.document,
                                  online: client.online, control: client.control),
                              reviewed.receipt == receipt else {
                            followUpIssue = "This receipt changed. Reopen the latest copy before preparing a draft."; return
                        }
                        followUp = reviewed; followUpIssue = nil
                    }.buttonStyle(.bordered)
                        .disabled(!client.canAct || client.documentCachedAt != nil)
                        .accessibilityIdentifier("prepare-coding-followup-draft")
                        .accessibilityHint("Creates a local draft for review, never sends a message or starts coding work.")
                    if let followUpIssue { Text(followUpIssue).font(.caption).foregroundStyle(.orange) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            VStack(alignment: .leading, spacing: 12) {
                Text("Recorded events").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Retained history only; older events may have been removed.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(receipt.events) { event in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.kind.title).font(.subheadline.weight(.medium))
                            Text(event.date, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    if event.id != receipt.events.last?.id { Divider() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
        }.accessibilityIdentifier("phoneCodingReceipt")
            .sheet(item: $followUp) { reviewed in
                CompanionCodingFollowUpSheet(origin: reviewed)
                    .environmentObject(client).environmentObject(navigation)
            }
    }
}

/// Immutable reviewed version. Refreshes while the sheet is visible may
/// not authorize adopting a newer, unreviewed revision.
struct CompanionDraftConflict: Identifiable, Equatable {
    let id = UUID()
    let ref: SyncRef
    let title: String
    let revision: String
    let current: String
    let draft: String
    let merge: CompanionDraftMergeAvailability
}

private struct CompanionDraftComparison: View {
    let snapshot: CompanionDraftConflict
    let adopt: () -> Void
    let merge: (CompanionDraftMergeReview) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: snapshot.title).font(.title2.bold())
                    Text("Check both versions. Keeping the draft only updates its base revision; you must still choose Save changes to replace the Mac document.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let delta = CompanionTextDelta.compare(current: snapshot.current, selected: snapshot.draft) {
                        CompanionTextDeltaPreview(delta: delta, direction: "Current Mac version → local draft")
                    } else {
                        Text("This pair is too large for a bounded line comparison. Inspect both exact texts below.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    version("Current Mac version", text: snapshot.current)
                    version("Your device's draft", text: snapshot.draft)
                    mergeReview
                    Button("Keep draft against reviewed version", action: adopt)
                        .buttonStyle(CompanionPrimary())
                    Button("Cancel") { dismiss() }.buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                }.companionPage()
            }
            .background(Color.companionPaper.ignoresSafeArea())
            .companionTitle("Compare versions")
        }
        .companionSensitiveSheetCover()
    }

    private var mergeReview: some View {
        CompanionLocalMergeReviewPane(availability: snapshot.merge, retain: merge)
    }

    private func version(_ label: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: text.isEmpty ? "(Empty document)" : text)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.companionCard()
    }
}

/// Pure native proposal/overlap presentation used by the exact reviewed
/// conflict sheet and synthetic layout qualification; it does not authorize
/// a save or access any host or local client state.
struct CompanionLocalMergeReviewPane: View {
    let availability: CompanionDraftMergeAvailability
    let retain: (CompanionDraftMergeReview) -> Void

    @ViewBuilder var body: some View {
        switch availability {
        case .proposal(let review):
            if let merged = review.proposal.text {
                VStack(alignment: .leading, spacing: 9) {
                    Label("Non-overlapping three-way proposal", systemImage: "arrow.triangle.merge")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text("Using the exact original local base: \(review.proposal.macEditCount) Mac changes, \(review.proposal.localEditCount) device changes, \(review.proposal.identicalEditCount) identical edits kept once. This is a line-byte comparison, not semantic verification.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let delta = CompanionTextDelta.compare(current: review.current, selected: merged) {
                        CompanionTextDeltaPreview(delta: delta, direction: "Current Mac body → proposed local merged draft")
                    }
                    version("Exact proposed merged text", text: merged)
                    if merged.utf8.count > SyncAction.edit.textByteLimit {
                        Text("This draft exceeds the current link edit limit; shorten it before saving to the Mac.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Retaining this proposal changes only this device's draft and base. Review Save changes separately to send a Mac edit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button { retain(review) } label: { Label("Use merged text as local draft", systemImage: "arrow.down.doc") }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("retain-reviewed-merge")
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
        case .conflict(let mac, let local):
            Label("Overlapping changes near original lines \(mac) and \(local). No merged proposal was generated; review both exact versions and edit manually.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(Color.companionAccent).fixedSize(horizontal: false, vertical: true)
        case .unavailable:
            Text("The original base is too complex for the bounded three-way comparison. No merge was generated.").font(.caption).foregroundStyle(.secondary)
        case .noOriginalBase:
            Text("This older local draft did not retain its original Mac body. Only the two exact selected versions can be compared; no base is guessed.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func version(_ label: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: text.isEmpty ? "(Empty document)" : text)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.companionCard()
    }
}

struct CompanionContent: View {
    let block: SyncBlock
    var exportAction: (() -> Void)? = nil
    @EnvironmentObject private var navigation: CompanionNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !block.title.isEmpty { Text(verbatim: block.title).font(.headline) }
            if !block.detail.isEmpty {
                Text(verbatim: block.detail).font(.callout).foregroundStyle(.secondary)
            }
            CompanionFlags(flags: block.flags)
            if !block.text.isEmpty {
                if block.kind == .diff {
                    CompanionPatchView(blockID: block.id, text: block.text, partial: block.flags.contains(.partial))
                } else {
                    Text(verbatim: block.text).textSelection(.enabled)
                        .font(block.kind == .output ? .callout.monospaced() : .body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let date = block.date { Text(date, style: .relative).font(.caption).foregroundStyle(.secondary) }
            if let link = block.link {
                Button { navigation.open(link) } label: {
                    Label("Open in \(link.area.title)", systemImage: "arrow.up.right")
                }.buttonStyle(.borderless)
            }
            if let exportAction { CompanionExportButton(action: exportAction) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .companionCard()
    }
}


private struct CompanionBubble: View {
    let block: SyncBlock
    var exportAction: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    private var mine: Bool { block.kind == .user }
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if mine { Spacer(minLength: typeSize.isAccessibilitySize ? 4 : 26) }
            else if !typeSize.isAccessibilitySize { CompanionMark(size: 25) }
            VStack(alignment: .leading, spacing: 4) {
                if !block.title.isEmpty || typeSize.isAccessibilitySize {
                    Text(verbatim: block.title.isEmpty ? (mine ? "You" : "Chipmunk") : block.title)
                        .font(.caption.weight(.semibold))
                }
                Text(verbatim: block.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let date = block.date { Text(date, style: .time).font(.caption2) }
                CompanionFlags(flags: block.flags)
                if let exportAction { CompanionExportButton(action: exportAction, inheritsColor: true) }
            }
            .padding(12)
            .foregroundStyle(mine ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
            .background(mine ? Color.companionAccent : Color.companionSurface, in: RoundedRectangle(cornerRadius: 20))
            if !mine { Spacer(minLength: typeSize.isAccessibilitySize ? 4 : 26) }
        }
        .accessibilityElement(children: exportAction == nil ? .combine : .contain)
    }
}
