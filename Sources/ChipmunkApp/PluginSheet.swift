import SwiftUI

private struct ReviewAction: EnvironmentKey {
    static let defaultValue: ((GitHubPullRequest) -> Void)? = nil
}

extension EnvironmentValues {
    var openReview: ((GitHubPullRequest) -> Void)? {
        get { self[ReviewAction.self] }
        set { self[ReviewAction.self] = newValue }
    }
}

enum PluginTarget: Equatable {
    case chat(String?)
    case room(UUID)
}

extension ChatViewModel {
    /// A second window can change the active conversation during a search.
    /// Never insert a previous window's selection into the new conversation.
    @discardableResult
    func insertPluginResult(_ panel: UUID, selection: Set<Int>, into target: PluginTarget) -> Bool {
        guard !resetting, let text = plugins.insertion(for: panel, selection: selection) else { return false }
        switch target {
        case .chat(let id):
            guard current?.id == id, !isStreaming else { return false }
            draftPrompt += (draftPrompt.isEmpty ? "" : "\n\n") + text + "\n\n"
            requestComposerFocus()
        case .room(let id):
            guard id == miniChips.roomID, !miniChips.loadFailed else { return false }
            miniChips.draft += (miniChips.draft.isEmpty ? "" : "\n\n") + text + "\n\n"
        }
        plugins.clear(panel)
        return true
    }
}

struct PluginSheet: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: PluginLibrary
    let plugin: WorkspacePlugin
    let toTeam: Bool
    let didInsert: () -> Void
    var browsingPulls = false
    var initialQuery = ""
    @Environment(\.openReview) private var openReview
    @State private var replacing: GitHubPullRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var panel = UUID()
    @State private var input = PluginInput(query: "")
    @State private var selection: Set<Int> = []
    @State private var target: PluginTarget?
    @State private var destination = ""
    @State private var insertIssue = false
    @State private var searchOriginEpoch: UInt64?
    @State private var searchOriginResetEpoch: Int?
    private struct SeededComment: Identifiable, Sendable {
        let seed: PluginSearchWriteSeed
        let chatID: String
        let projectName: String
        let originEpoch: UInt64
        let resetEpoch: Int
        var id: UUID { seed.id }
    }
    @State private var seededComment: SeededComment?
    @FocusState private var focused: Bool

    private var running: Bool {
        if case .working = library.calls[panel]?.state { return true }
        return false
    }

    private var canRun: Bool {
        library.canUse(plugin) && !input.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !running
    }

    var body: some View {
        observedSearchBody.sheet(item: $seededComment, content: commentSheet)
    }

    private func commentSheet(_ item: SeededComment) -> some View {
        let owner = model
        return PluginExpandedWriteView(library: library, project: item.seed.project, projectName: item.projectName,
                                kind: item.seed.value.kind, source: item.seed, originIsCurrent: {
            !owner.resetting && !owner.isStreaming && owner.current?.id == item.chatID
                && owner.pluginReviewEpoch == item.originEpoch && owner.resetEpoch == item.resetEpoch
                && Self.eligibleCommentProject(model: owner, chatID: item.chatID)?.id == item.seed.project
        })
    }

    private var observedSearchBody: some View {
        Group {
            if library.canUse(plugin) {
                searchPanel.onAppear { focused = true }
            } else if library.enabled.contains(plugin), let project = model.projects.project(for: model.current?.id) {
                ProjectPluginPermission(library: library, plugin: plugin, project: project)
            } else if library.paused.contains(plugin) {
                VStack(spacing: 14) {
                    plugin.icon
                    Text("\(plugin.name) is paused").font(.headline)
                    Text("Resuming allows manual searches on this Mac.")
                    HStack {
                        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("Resume") { library.setPaused(false, for: plugin) }.buttonStyle(ActionStyle(.primary))
                    }
                }.padding(26)
            } else {
                PluginConnectionView(library: library, plugin: plugin)
            }
        }
        .onAppear {
            guard target == nil else { return }
            input.query = initialQuery
            if toTeam {
                target = .room(model.miniChips.roomID)
                destination = model.miniChips.direct.map { "\($0.name)’s draft" } ?? "team draft"
            } else {
                target = .chat(model.current?.id)
                destination = "chat draft"
            }
        }
        .onChange(of: input.query) { _ in
            if library.calls[panel] != nil { input.includePrivate = false }
            invalidateResults()
        }
        .onChange(of: input.kind) { _ in invalidateResults() }
        .onChange(of: input.includePrivate) { _ in invalidateResults() }
        .onChange(of: model.current?.id) { _ in invalidateOpenCommentOrigin() }
        .onChange(of: model.pluginReviewEpoch) { _ in invalidateOpenCommentOrigin() }
        .onChange(of: model.projects.project(for: model.current?.id)) { _ in invalidateOpenCommentOrigin() }
        .onChange(of: model.isStreaming) { active in if active { invalidateOpenCommentOrigin() } }
        .onChange(of: model.resetting) { active in if active { invalidateOpenCommentOrigin() } }
        .onChange(of: library.projectID) { _ in
            input = PluginInput(query: "")
            invalidateResults()
            dismiss()
        }
        .onChange(of: library.canUse(plugin)) { _ in
            input = PluginInput(query: initialQuery)
            invalidateResults()
        }
        .onDisappear { library.clear(panel) }
        .confirmationDialog("Replace the current review?", isPresented: Binding(
            get: { replacing != nil }, set: { if !$0 { replacing = nil } }
        ), titleVisibility: .visible, presenting: replacing) { pull in
            Button("Replace and load PR", role: .destructive) { loadReview(pull) }
        } message: { _ in
            Text("This will clear the current diff, line notes and feedback.")
        }
    }

    private func loadReview(_ pull: GitHubPullRequest) {
        guard !model.codeReview.reviewing, library.canUse(.github) else { return }
        dismiss()
        openReview?(pull)
    }

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                plugin.icon
                VStack(alignment: .leading, spacing: 4) {
                    Text("Search \(plugin.name)").font(.title2.weight(.semibold))
                    Text("Only this query goes to \(library.destination(plugin)).")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 0)
                if let account = library.label(plugin) {
                    Text(verbatim: account).font(.caption).foregroundStyle(Color.readableSecondary)
                        .lineLimit(1).truncationMode(.middle).help(account)
                }
            }
            NetworkNotice("\(plugin.name) search")
            if plugin == .brave {
                Text("Brave may charge for this search. These are temporary snippets. Open the source to verify its contents.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if browsingPulls {
                HStack {
                    Button("My open PRs") { input.query = "is:open author:@me"; focused = true }
                    Button("Review requested") { input.query = "is:open review-requested:@me"; focused = true }
                }.buttonStyle(ActionStyle(compact: true)).disabled(running)
            } else if plugin == .github {
                CompactWorkspaceTabs(label: "GitHub search kind", options: PluginInput.GitHubKind.allCases, selection: $input.kind, title: { $0.rawValue }).disabled(running)
            } else if plugin == .slack {
                if library.allowsPrivateSlack {
                    Toggle("Include private channels and direct messages in this search", isOn: $input.includePrivate)
                        .disabled(running)
                } else {
                    Label("Public channels only", systemImage: "number").foregroundStyle(Color.readableSecondary)
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(plugin.placeholder, text: $input.query).textFieldStyle(.plain)
                        .disableAutocorrection(true).focused($focused).onSubmit(run).disabled(running)
                        .accessibilityLabel("Search \(plugin.name)")
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                if running {
                    ProgressView().controlSize(.small)
                    Button("Stop", action: invalidateResults).buttonStyle(ActionStyle())
                } else {
                    Button("Search", action: run).buttonStyle(ActionStyle(.primary)).disabled(!canRun)
                }
            }
            if let call = library.calls[panel] {
                switch call.state {
                case .working: EmptyView()
                case .failed(let error):
                    Text(error).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
                case .finished(let result):
                    results(result)
                }
            }
            if insertIssue {
                Text("The destination changed or is busy. Return to the original conversation to add these results.")
                    .foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if plugin == .brave {
                    Text("Results clear on close.").font(.callout).foregroundStyle(Color.readableSecondary)
                } else if browsingPulls {
                    Text("Choose a pull request to load its diff.").font(.callout).foregroundStyle(Color.readableSecondary)
                } else if let text = library.insertion(for: panel, selection: selection) {
                    Button("Copy") { MessageClipboard.copy(text) }.buttonStyle(ActionStyle())
                    Button("Add to \(destination)") {
                        guard let target, model.insertPluginResult(panel, selection: selection, into: target) else {
                            insertIssue = true
                            return
                        }
                        dismiss()
                        didInsert()
                    }
                    .buttonStyle(ActionStyle(.primary))
                } else {
                    Text("Choose results to add to your draft.").font(.callout).foregroundStyle(Color.readableSecondary)
                }
            }
        }
        .padding(22).frame(width: 550)
    }

    private func invalidateOpenCommentOrigin() {
        // If the user switches the owning chat/privacy state while a
        // source-bound write is preflighting, destroy its exact result row.
        // The authoritative mutation gate will refuse it. If the gate had
        // already opened, the approved receipt can still be verified.
        guard seededComment != nil else { return }
        invalidateResults()
    }

    private func invalidateResults() {
        seededComment = nil
        searchOriginEpoch = nil; searchOriginResetEpoch = nil
        library.clear(panel)
        selection.removeAll()
        insertIssue = false
    }

    @MainActor private static func eligibleCommentProject(model: ChatViewModel, chatID: String) -> ChatProjects.Project? {
        guard let project = model.projects.project(for: chatID), project.localOnly != true else { return nil }
        if case .remote? = project.folder { return nil }
        return project
    }

    private func commentSeed(index: Int) -> SeededComment? {
        guard !toTeam, !model.resetting, !model.isStreaming,
              case .chat(let origin)? = target, let chatID = origin,
              model.current?.id == chatID, searchOriginEpoch == model.pluginReviewEpoch,
              searchOriginResetEpoch == model.resetEpoch,
              let project = Self.eligibleCommentProject(model: model, chatID: chatID),
              let seed = library.searchWriteSeed(panel: panel, itemIndex: index), seed.project == project.id else { return nil }
        return .init(seed: seed, chatID: chatID, projectName: project.name,
                     originEpoch: model.pluginReviewEpoch, resetEpoch: model.resetEpoch)
    }

    private func run() {
        guard canRun else { return }
        invalidateResults()
        searchOriginEpoch = model.pluginReviewEpoch; searchOriginResetEpoch = model.resetEpoch
        library.run(plugin, input: input, panel: panel)
    }

    @ViewBuilder
    private func results(_ result: PluginResult) -> some View {
        if result.items.isEmpty {
            Text("No results. Try different search terms.").foregroundStyle(Color.readableSecondary)
        } else {
            HStack {
                Text(selection.isEmpty ? "Results" : "\(selection.count) selected").font(.headline)
                Spacer()
                if !browsingPulls && plugin != .brave {
                    Button(selection.count == result.items.count ? "Clear selection" : "Select all") {
                        selection = selection.count == result.items.count ? [] : Set(result.items.indices)
                    }.buttonStyle(.link)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(result.items.enumerated()), id: \.offset) { index, item in
                        if index > 0 { Divider() }
                        HStack(alignment: .top, spacing: 10) {
                            if !browsingPulls && plugin != .brave {
                                Toggle(isOn: Binding(
                                    get: { selection.contains(index) },
                                    set: { on in
                                        if on { selection.insert(index) } else { selection.remove(index) }
                                    }
                                )) { Text(verbatim: item.title) }.toggleStyle(.checkbox).labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: item.title).font(.headline).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !item.detail.isEmpty {
                                    Text(verbatim: item.detail).textSelection(.enabled)
                                        .font(plugin == .context7 ? .system(.callout, design: .monospaced) : .body)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let link = item.link {
                                    HStack {
                                        Link(destination: link) {
                                            Label(link.host ?? plugin.name, systemImage: "arrow.up.right")
                                        }.font(.callout).help(link.absoluteString)
                                        if plugin == .github, let pull = GitHubPullRequest(link.absoluteString), openReview != nil {
                                            Spacer()
                                            Button("Open in Code Review") {
                                                if model.codeReview.patch != nil || model.codeReview.hasInput || model.codeReview.loading {
                                                    replacing = pull
                                                } else { loadReview(pull) }
                                            }.buttonStyle(ActionStyle(.primary, compact: true)).disabled(model.codeReview.reviewing)
                                        }
                                    }
                                }
                                if commentSeed(index: index) != nil {
                                    Button("Prepare blank comment…") {
                                        seededComment = commentSeed(index: index)
                                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                                        .accessibilityIdentifier("plugin-result-comment-\(index)")
                                        .help("Only the exact listed issue target is copied. You write the body and separately review the action.")
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(.trailing, 8)
            }
            .frame(height: result.items.count == 1 ? 158 : 230)
        }
    }
}
