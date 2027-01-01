import SwiftUI
import AppKit
import ChipmunkCore

struct ContentView<Destination: View>: View {
    @ObservedObject var viewModel: ChatViewModel
    let page: WorkspacePage
    let open: (WorkspacePage) -> Void
    let newChat: (UUID?) -> Void
    @ViewBuilder let destination: () -> Destination
    private var active: Bool { page == .chat }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @AppStorage(WorkspaceReadingWidth.key) private var readingWidth = WorkspaceReadingWidth.standard
    @SceneStorage("sidebarVisible") private var sidebarVisible = true
    private var showsSidebar: Bool { sidebarVisible && page != .settings }
    @SceneStorage("sidebarWidth") private var sidebarWidth: Double = 258
    @State private var highlightedMessage: UUID?
    @State private var branchReview: ChatBranchReview?
    @State private var retainedReplyPreview: RetainedReplyPreview?
    @State private var retainedReplyIssue = false
    @State private var branchIssue = false
    @State private var bookmarkEdit: BookmarkEdit?
    @State private var bookmarkIssue = false
    @State private var outlineOpen = false
    @State private var quickSwitchOpen = false
    @State private var quickSwitchRestoreFocus = false
    @State private var latestJump = UUID()
    @State private var findOpen = false
    @State private var findTerm = ""
    @State private var findSelection = TranscriptFindSelection()
    @State private var findBusy = false
    @State private var appliedFind: TranscriptFindRequest?
    @FocusState private var findFocused: Bool
    @GestureState private var resizeOffset: CGFloat = 0
    private let topInset: CGFloat = 5

    private var currentSidebarWidth: CGFloat { min(350, max(215, sidebarWidth + resizeOffset)) }

    /// Set once when the first session appears so the composer is immediately
    /// ready for keyboard input without stealing focus on later sidebar moves.
    @State private var setup = false
    @State private var didInitialFocus = false
    @State private var focusComposerAfterStreaming = false
    @State private var composerFocused = false
    /// Whether the transcript should follow new streaming output. Driven
    /// by scroll geometry via `ScrollFollowState`: following stops when the
    /// reader scrolls up into earlier messages and resumes only when they
    /// scroll back to the bottom.
    @State private var scrollFollow = ScrollFollowState()
    @State private var transcriptMetrics = TranscriptMetrics(contentHeight: 0, offset: 0)

    var body: some View {
        splitView
            .focusedSceneValue(\.quickChatSwitch, QuickChatSwitchCommands(
                show: { beginQuickSwitch() }, available: canSwitchChats && !quickSwitchOpen))
            .focusedSceneValue(\.transcriptFindCommands, TranscriptFindCommands(
                find: { if canFind { beginFind() } },
                next: { stepFind(forward: true) }, previous: { stepFind(forward: false) },
                canFind: canFind, canNavigate: canNavigateFind))
            // One stationary control survives both sides of the split-view
            // transition. The window safe area already clears the traffic lights.
            .sheet(isPresented: $setup) {
                LocalSetupSheet(model: viewModel)
            }
            .overlay(alignment: .topLeading) {
                if page != .settings {
                    sidebarToggleButton(help: sidebarVisible ? "Hide sidebar" : "Show sidebar")
                        .padding(.leading, 12).padding(.top, topInset)
                }
            }
    }

    private var splitView: some View {
        // Keep the list mounted when folded to preserve its search and
        // disclosure state. A native split view adds its own toolbar inset.
        HStack(spacing: 0) {
            sidebar
                .frame(width: currentSidebarWidth)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .trailing) { resizeHandle }
                .frame(width: showsSidebar ? currentSidebarWidth : 0, alignment: .leading)
                .clipped()
                .background(.regularMaterial, ignoresSafeAreaEdges: .vertical)
                .allowsHitTesting(showsSidebar)
                .accessibilityHidden(!showsSidebar)
                .disabled(!showsSidebar || viewModel.changingProvider || viewModel.branchingChat)
            // Keep the chat mounted to preserve its draft and scroll position.
            ZStack {
                detail
                    .id(viewModel.resetEpoch)
                    .opacity(active ? 1 : 0)
                    .disabled(!active || viewModel.branchingChat)
                    .allowsHitTesting(active && !viewModel.branchingChat)
                    .accessibilityHidden(!active)
                if !active {
                    destination()
                        .id(page)
                        .padding(.top, !sidebarVisible && page != .settings ? 44 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Keep the layout from squeezing the header and composer
        // into a cramped, unreadable layout in a tiny window.
        .frame(minWidth: 800, minHeight: 550)
        // Hidden title bar + no toolbar: no header strip with the
        // traffic-light area, sidebar toggle, or app title. The
        // new-session control lives in the sidebar content instead.
        .toolbar(.hidden, for: .windowToolbar)
        .sheet(isPresented: $quickSwitchOpen, onDismiss: {
            if quickSwitchRestoreFocus && active && !viewModel.isStreaming { composerFocused = true }
            quickSwitchRestoreFocus = false
        }) {
            QuickChatSwitcher(model: viewModel, history: viewModel.history, choose: openQuickChat)
        }
        .sheet(item: $bookmarkEdit) { edit in
            BookmarkEditor(edit: edit) { label in
                guard viewModel.current?.id == edit.sessionID,
                      viewModel.current?.messages.contains(where: { $0.id == edit.messageID }) == true else { return false }
                return viewModel.history.saveBookmark(chatID: edit.sessionID, messageID: edit.messageID,
                                                      label: label, replacing: edit.original)
            }
        }
        .alert("Couldn’t change bookmark", isPresented: $bookmarkIssue) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check that conversation storage is available and try again.")
        }
        .sheet(item:$retainedReplyPreview) { preview in
            RetainedReplyRecoverySheet(model:viewModel,preview:preview)
        }
        .alert("Retained reply unavailable",isPresented:$retainedReplyIssue) {
            Button("OK",role:.cancel){}
        } message:{
            Text("The retained reply or current conversation changed. Open a new review.")
        }
        .sheet(item: $branchReview) { review in
            ChatBranchSheet(review: review) { title in
                _ = try await viewModel.branchChat(review, title: title)
            }
        }
        .alert("Conversation unavailable", isPresented: $branchIssue) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Wait for active work to finish, then choose the message again.")
        }
        .sheet(isPresented: $viewModel.showRenameAlert) {
            VStack(alignment: .leading, spacing: 18) {
                SheetHeading(icon: "pencil", title: "Rename chat", detail: "Give this conversation a name you’ll recognize.")
                TextField("Chat title", text: $viewModel.renameText).workspaceField()
                HStack {
                    Spacer()
                    Button("Cancel") { viewModel.showRenameAlert = false }
                        .keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Button("Rename") { viewModel.confirmRename() }
                        .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                        .disabled(viewModel.renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isStreaming)
                }
            }.padding(24).frame(width: 420)
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: $viewModel.showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { viewModel.confirmDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The conversation will be removed from this Mac.")
        }
        .onAppear {
            if active && viewModel.current == nil { composerFocused = true }
        }
        .onChange(of: active) { visible in
            if !visible { outlineOpen = false; closeFind(restoreComposer: false); composerFocused = false }
            else if !viewModel.isStreaming { composerFocused = true }
        }
        .onChange(of: canFind) { available in
            if !available { outlineOpen = false; closeFind(restoreComposer: false) }
        }
        .onChange(of: viewModel.current?.id) { newValue in
            retainedReplyPreview=nil
            outlineOpen = false
            closeFind(restoreComposer: false)
            if active, !didInitialFocus, newValue != nil {
                didInitialFocus = true
                DispatchQueue.main.async {
                    composerFocused = true
                }
            }
        }
        .onChange(of: viewModel.composerFocusRequest) { _ in
            // New Session and Send request focus explicitly; switching
            // sessions from the sidebar does not steal keyboard focus.
            guard active, !findOpen else { return }
            if viewModel.isStreaming {
                // The composer is disabled while a reply streams; focus it
                // when generation finishes instead of dropping the request.
                focusComposerAfterStreaming = true
            } else {
                focusComposerAfterStreaming = false
                DispatchQueue.main.async {
                    composerFocused = true
                }
            }
        }
        .onChange(of: viewModel.isStreaming) { streaming in
            guard active, !findOpen, !streaming, focusComposerAfterStreaming else { return }
            focusComposerAfterStreaming = false
            DispatchQueue.main.async {
                composerFocused = true
            }
        }
    }

    // MARK: - Sidebar

    private var resizeHandle: some View {
        Divider()
            .frame(width: 8, alignment: .trailing)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($resizeOffset) { drag, offset, _ in offset = drag.translation.width }
                .onEnded { drag in sidebarWidth = min(350, max(215, sidebarWidth + drag.translation.width)) })
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(currentSidebarWidth)) points")
            .accessibilityAdjustableAction { direction in
                sidebarWidth = min(350, max(215, sidebarWidth + (direction == .increment ? 10 : -10)))
            }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ChatSidebar(model: viewModel, history: viewModel.history, page: page, open: open, newChat: newChat,
                        quickSwitch: { beginQuickSwitch() })
                .id(viewModel.resetEpoch)
            Divider().padding(.horizontal, 14)
            HStack(spacing: 4) {
                connectionFooter
                Button { open(.settings) } label: {
                    Image(systemName: "gearshape").frame(width: 28, height: 28)
                        .background(Color.primary.opacity(page == .settings ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help("Settings (⌘,)").accessibilityLabel("Settings")
                Button { Task { await viewModel.refreshConnection() } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(viewModel.endpoint == nil || viewModel.isGenerating || viewModel.discoveringModels)
                .help("Refresh models").accessibilityLabel("Refresh models")
            }
            .padding(.horizontal, 17).padding(.vertical, 13)
        }
        .padding(.top, topInset)
    }

    // MARK: - Detail

    private var needsConnectionGuide: Bool {
        (viewModel.endpoint == nil || (!viewModel.connection.isConnected && !viewModel.discoveringModels)) && !viewModel.isGenerating
    }

    private var detail: some View {
        let welcome = (viewModel.current?.messages.isEmpty ?? true) && !viewModel.isStreaming
        return VStack(spacing: 0) {
            if let origin = viewModel.current?.branchOrigin { branchOriginBar(origin) }
            if welcome {
                welcomePage
            } else {
                VStack(spacing: 0) {
                    transcriptFindBar
                    transcript
                    composerDock(welcome: false)
                        .padding(.horizontal, 24).padding(.bottom, 15).layoutPriority(1)
                    if needsConnectionGuide {
                        HStack(spacing: 10) {
                            Image(systemName: "cpu").foregroundStyle(Color.warmAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Model connection needs attention").font(.callout.weight(.semibold))
                                Text("Your conversation and draft remain available.").font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                            Spacer(minLength: 0)
                            Button("Connect a model…") { setup = true }.buttonStyle(ActionStyle(.secondary, compact: true))
                        }
                        .padding(10).frame(maxWidth: 720)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 24).padding(.bottom, 10)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceBackground())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: welcome)
        .task(id: findRequest) { await refreshFind(findRequest) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !sidebarVisible { Color.clear.frame(height: 44).allowsHitTesting(false) }
        }
    }

    private func branchOriginBar(_ origin: ChatBranchOrigin) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Branched from " + origin.sourceTitle).font(.callout.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(origin.mode == .editPrompt ? "Original prompt copied into a new draft" : "Copied through the selected message")
                    .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if viewModel.sessions.contains(where: { $0.id == origin.sourceSessionID }) {
                Button("Open original") {
                    closeFind(restoreComposer: false)
                    Task { await viewModel.openSession(id: origin.sourceSessionID, messageID: origin.sourceMessageID) }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(viewModel.isGenerating || viewModel.resetting || viewModel.branchingChat)
                    .help("Go to the original message without changing either conversation")
            } else {
                Text("Original unavailable").font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }
        .padding(9).frame(maxWidth: 740)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 24).padding(.top, 10)
    }

    private var canSwitchChats: Bool {
        !viewModel.resetting && !viewModel.changingProvider && !viewModel.branchingChat && !viewModel.isGenerating
            && !viewModel.projectActions.busy && !viewModel.projectActions.waiting && !viewModel.history.loadFailed
            && viewModel.projects.valid && !setup && branchReview == nil && bookmarkEdit == nil
            && !viewModel.showRenameAlert && !viewModel.showDeleteConfirm
    }

    private func beginQuickSwitch() {
        guard canSwitchChats, !quickSwitchOpen else { return }
        quickSwitchRestoreFocus = composerFocused
        composerFocused = false
        closeFind(restoreComposer: false)
        outlineOpen = false
        quickSwitchOpen = true
    }

    @MainActor private func openQuickChat(_ choice: QuickChatEntry) async throws {
        guard canSwitchChats else { throw QuickChatIssue.busy }
        try await QuickChatNavigation.open(choice, model: viewModel)
        open(.chat)
        quickSwitchRestoreFocus = true
        viewModel.requestComposerFocus()
    }

    private func toggleBookmark(sessionID: String, messageID: UUID) {
        guard viewModel.current?.id == sessionID,
              viewModel.current?.messages.contains(where: { $0.id == messageID }) == true,
              viewModel.history.toggleBookmark(chatID: sessionID, messageID: messageID)
        else { bookmarkIssue = true; return }
    }

    private func editBookmark(sessionID: String, message: ChatMessage) {
        guard viewModel.current?.id == sessionID,
              viewModel.current?.messages.contains(where: { $0.id == message.id }) == true else {
            bookmarkIssue = true; return
        }
        composerFocused = false
        bookmarkEdit = BookmarkEdit(sessionID: sessionID, messageID: message.id,
                                    original: viewModel.history.index.bookmark(chatID: sessionID, messageID: message.id),
                                    preview: TranscriptOutlineEntry.preview(message.content))
    }

    private func jumpFromOutline(sessionID: String, messageID: UUID) {
        outlineOpen = false
        guard viewModel.current?.id == sessionID,
              viewModel.current?.messages.contains(where: { $0.id == messageID }) == true else { return }
        closeFind(restoreComposer: false)
        viewModel.history.target = messageID
    }

    private func jumpLatestFromOutline(sessionID: String) {
        outlineOpen = false
        guard viewModel.current?.id == sessionID else { return }
        closeFind(restoreComposer: false)
        latestJump = UUID()
    }

    private func beginBranch(_ message: ChatMessage, mode: ChatBranchMode) {
        guard let review = viewModel.branchReview(messageID: message.id, mode: mode) else {
            branchIssue = true
            return
        }
        composerFocused = false
        closeFind(restoreComposer: false)
        branchReview = review
    }

    /// Keep the first-run content scrollable on small windows and when the
    /// connection details expand. A ready provider gets a simple chat opener;
    /// an unconfigured or offline provider gets a clear primary setup card.
    private var welcomePage: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 18) {
                    HStack(spacing: 12) {
                        ChipmunkMark(size: 51)
                        Text(needsConnectionGuide ? "Welcome to Chipmunk" : "What can I help with?")
                            .font(.system(size: 32, weight: .medium, design: .serif))
                            .lineLimit(1).minimumScaleFactor(0.65)
                    }.accessibilityAddTraits(.isHeader).padding(.bottom, 5)
                    if needsConnectionGuide {
                        FirstConnection(model: viewModel, setup: { setup = true }, join: { open(.macLink) })
                    }
                    composerDock(welcome: true)
                    if !viewModel.isGenerating {
                        if viewModel.draftPrompt.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 11) { launchers(showKeys: true) }
                                HStack(spacing: 5) { launchers(showKeys: false) }
                                VStack(spacing: 4) { launchers(showKeys: true) }
                            }.disabled(!active || viewModel.resetting || viewModel.changingProvider || viewModel.branchingChat)
                        }
                        WorkspaceReadinessView(model: viewModel, setup: { setup = true }, open: { open($0) })
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 26)
                .frame(maxWidth: readingWidth.column)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .center)
            }
        }
    }

    @ViewBuilder private func launchers(showKeys: Bool) -> some View {
        launcher(.code, .code, showKeys: showKeys, help: "Open Code to repair a practice project or inspect your own files")
        launcher(.artifact, .artifacts, showKeys: showKeys, help: "Open documents, code and saved checkpoints")
        launcher(.mac, .macLink, showKeys: showKeys, help: "Review Mac and iPhone pairing options")
    }

    private func launcher(_ command: WorkspaceCommand, _ destination: WorkspacePage, showKeys: Bool, help: String) -> some View {
        Button { open(destination) } label: {
            HStack(spacing: 7) {
                destination.icon.font(.system(size: 13)).accessibilityHidden(true)
                Text(command.info.title)
                if showKeys, let index = WorkspaceGuide.destinations.firstIndex(of: command) {
                    Text("⌘\(index + 1)").font(.caption).foregroundStyle(Color.readableSecondary)
                }
            }
        }
        .buttonStyle(ActionStyle(.secondary, compact: true)).fixedSize().help(help)
        .accessibilityLabel("Open " + command.info.title)
        .accessibilityHint(help)
        .accessibilityIdentifier("welcome-" + command.rawValue)
    }

    private var canFind: Bool {
        active && !(viewModel.current?.messages.isEmpty ?? true) && !viewModel.resetting && !viewModel.changingProvider
            && !setup && !viewModel.showRenameAlert && !viewModel.showDeleteConfirm
            && branchReview == nil && bookmarkEdit == nil && !quickSwitchOpen && !viewModel.branchingChat
    }

    private var findRequest: TranscriptFindRequest? {
        guard canFind, findOpen, let session = viewModel.current else { return nil }
        return TranscriptFindRequest(session: session, term: findTerm)
    }

    private func beginFind() {
        guard canFind else { return }
        composerFocused = false
        focusComposerAfterStreaming = false
        outlineOpen = false
        findOpen = true
        findFocused = true
    }

    private func closeFind(restoreComposer: Bool = true) {
        guard findOpen else { return }
        findOpen = false
        findFocused = false
        findTerm = ""
        findBusy = false
        appliedFind = nil
        findSelection.replace(with: [])
        if restoreComposer && !viewModel.isStreaming { composerFocused = true }
    }

    private var canNavigateFind: Bool {
        canFind && findOpen && !findBusy && appliedFind == findRequest && findSelection.selected != nil
    }

    private func stepFind(forward: Bool) {
        guard canNavigateFind else { return }
        findSelection.move(forward: forward)
    }

    @MainActor private func refreshFind(_ request: TranscriptFindRequest?) async {
        guard let request, request == findRequest, let session = viewModel.current else { return }
        guard !request.term.isEmpty else {
            findSelection.replace(with: [])
            appliedFind = request
            findBusy = false
            return
        }
        let sameQuery = appliedFind?.term == request.term && appliedFind?.sessionID == request.sessionID
        findBusy = true
        if !sameQuery { findSelection.replace(with: []) }
        do {
            try await Task.sleep(nanoseconds: 140_000_000)
            let results = try await TranscriptSearch.load(session.messages, term: request.term)
            guard request == findRequest, !Task.isCancelled else { return }
            findSelection.replace(with: results, preserveSelection: sameQuery)
            appliedFind = request
            findBusy = false
        } catch { /* A new query or closed bar cancels the former snapshot. */ }
    }

    private var transcriptFindBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if findOpen {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
                    TextField("Find in conversation", text: $findTerm)
                        .textFieldStyle(.plain)
                        .focused($findFocused)
                        .onAppear { findFocused = true }
                        .onSubmit { stepFind(forward: true) }
                        .onExitCommand { closeFind() }
                    if findBusy || appliedFind != findRequest { ProgressView().controlSize(.small).accessibilityLabel("Searching") }
                    else if !findTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(findSelection.results.isEmpty ? "No matches" : "\(findSelection.position + 1) of \(findSelection.results.count) messages")
                            .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize()
                    }
                    findButton("chevron.up", label: "Previous matching message (⇧⌘G)") { stepFind(forward: false) }
                        .disabled(!canNavigateFind)
                    findButton("chevron.down", label: "Next matching message (⌘G)") { stepFind(forward: true) }
                        .disabled(!canNavigateFind)
                    Divider().frame(height: 20)
                    Button("Done") { closeFind() }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .help("Close Find (Esc)")
                }
                if let hit = findSelection.selected, canNavigateFind {
                    let excerpt = (Text(verbatim: hit.before) + Text(verbatim: hit.match).bold() + Text(verbatim: hit.after))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(hit.role == .user ? "You:" : "Chipmunk:").font(.caption.weight(.semibold))
                        excerpt.font(.caption).lineLimit(2).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    }.foregroundStyle(Color.readableSecondary).accessibilityElement(children: .combine)
                }
            } else {
                HStack {
                    Spacer()
                    if let session = viewModel.current {
                        findButton("rectangle.on.rectangle", label: "Open saved chat in reference window") {
                            openWindow(id: ReferenceChatWindow.windowID, value: session.id)
                        }.disabled(viewModel.resetting || viewModel.changingProvider || viewModel.branchingChat
                                   || !viewModel.sessions.contains(where: { $0.id == session.id }))
                        findButton("list.bullet.rectangle", label: "Conversation outline and bookmarks") {
                            outlineOpen.toggle()
                        }.disabled(!canFind)
                            .popover(isPresented: $outlineOpen, arrowEdge: .bottom) {
                                TranscriptOutline(session: session, history: viewModel.history,
                                                  jump: { jumpFromOutline(sessionID: session.id, messageID: $0) },
                                                  latest: { jumpLatestFromOutline(sessionID: session.id) })
                            }
                    }
                    findButton("magnifyingglass", label: "Find in conversation (⌘F)") { beginFind() }
                        .disabled(!canFind)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, findOpen ? 9 : 0)
        .frame(maxWidth: readingWidth.column)
        .background {
            if findOpen {
                RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05))
            }
        }
        .padding(.horizontal, 20).padding(.top, 5)
    }

    private func findButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 28, height: 28)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .accessibilityLabel(label).help(label)
    }

    @ViewBuilder private var transcript: some View {
            if let session = viewModel.current {
                let canBranch = viewModel.canBranchChat
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                VStack(alignment: .leading, spacing: 26) {
                                    ForEach(session.messages) { message in
                                        MessageRow(
                                            message: message,
                                            chip: viewModel.chip,
                                            showRetry: !viewModel.isStreaming
                                                && viewModel.canRetryLastReply
                                                && message.id == session.messages.last?.id,
                                            onRetry: { viewModel.retryLastReply() },
                                            canBranch: canBranch,
                                            branch: { beginBranch(message, mode: $0) },
                                            bookmarkControl: MessageBookmarkControl(history: viewModel.history,
                                                sessionID: session.id, messageID: message.id,
                                                toggle: { toggleBookmark(sessionID: session.id, messageID: message.id) },
                                                edit: { editBookmark(sessionID: session.id, message: message) }),
                                            saveArtifact: { title, body, kind, language in
                                                viewModel.artifacts.create(title: title, body: body, kind: kind,
                                                                           language: language,
                                                                           projectID: viewModel.projects.project(for: session.id)?.id,
                                                                           label: "Saved from chat")
                                                open(.artifacts)
                                            }
                                        )
                                        .id(message.id)
                                        .background(message.id == (findOpen ? (canNavigateFind ? findSelection.selected?.id : nil) : highlightedMessage) ? Color.warmAccent.opacity(0.10) : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 12))
                                        .background(MessagePosition(id: message.id))
                                    }
                                    if viewModel.isStreaming {
                                        StreamingRow(draft: viewModel.draftReply)
                                    }
                                }
                                .padding(20)
                                .frame(maxWidth: readingWidth.column, alignment: .leading)
                                .frame(maxWidth: .infinity)

                                // Bottom sentinel sits after the content's
                                // own bottom padding, so "bottom" means the
                                // true end of the scrollable content.
                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom")
                            }
                            .background(
                                GeometryReader { content in
                                    let metrics = TranscriptMetrics(
                                        contentHeight: Double(content.size.height),
                                        offset: Double(
                                            -content.frame(in: .named("transcriptScroll")).minY
                                        )
                                    )
                                    // Geometry values change during scrolling
                                    // without re-rendering the surrounding
                                    // view, so handle them here with
                                    // onChange rather than a PreferenceKey.
                                    Color.clear
                                        .onAppear {
                                            updateTranscriptMetrics(
                                                metrics,
                                                viewportHeight: Double(viewport.size.height)
                                            )
                                        }
                                        .onChange(of: metrics) { newMetrics in
                                            updateTranscriptMetrics(
                                                newMetrics,
                                                viewportHeight: Double(viewport.size.height)
                                            )
                                        }
                                }
                            )
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Fade only the portion that runs below the viewport.
                        // At the end of a chat even the last line stays opaque.
                        .mask {
                            let remaining = transcriptMetrics.contentHeight - transcriptMetrics.offset
                                - Double(viewport.size.height)
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                    .frame(height: CGFloat(min(34, max(0, remaining))))
                            }
                        }
                        .coordinateSpace(name: "transcriptScroll")
                        .onPreferenceChange(VisibleMessageKey.self) { markers in
                            guard session.id == viewModel.current?.id else { return }
                            viewModel.history.setAnchor(scrollFollow.isFollowing ? nil : markers.first?.id, for: session.id)
                        }
                        .overlay(alignment: .bottom) {
                            if !scrollFollow.isFollowing {
                                Button {
                                    closeFind(restoreComposer: false)
                                    highlightedMessage = nil
                                    viewModel.history.target = nil
                                    scrollFollow.reset()
                                    proxy.scrollTo("bottom", anchor: .bottom)
                                } label: {
                                    Image(systemName: "arrow.down").font(.body.weight(.medium)).frame(width: 32, height: 32)
                                        .background(.regularMaterial, in: Circle()).overlay(Circle().stroke(Color.primary.opacity(0.1)))
                                }
                                .buttonStyle(.plain).padding(.bottom, 5).accessibilityLabel("Jump to latest")
                            }
                        }
                        .onChange(of: findSelection.navigationRevision) { _ in
                            guard findOpen, let id = findSelection.selected?.id else { return }
                            scrollFollow.pause()
                            proxy.scrollTo(id, anchor: .center)
                        }
                        .onChange(of: latestJump) { _ in
                            highlightedMessage = nil
                            viewModel.history.target = nil
                            scrollFollow.reset()
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                        .onReceive(viewModel.history.$target) { id in
                            if id != nil { closeFind(restoreComposer: false) }
                            highlightedMessage = id
                            if let id, session.messages.contains(where: { $0.id == id }) {
                                scrollFollow.pause()
                                DispatchQueue.main.async {
                                    scrollFollow.pause()
                                    proxy.scrollTo(id, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: viewport.size.height) { newHeight in
                            scrollFollow.update(
                                contentHeight: transcriptMetrics.contentHeight,
                                viewportHeight: Double(newHeight),
                                offset: transcriptMetrics.offset
                            )
                            followBottom(proxy)
                        }
                        .onChange(of: viewModel.draftReply) { _ in
                            followBottom(proxy)
                        }
                        .onChange(of: session.messages.count) { _ in
                            followBottom(proxy)
                        }
                        .onChange(of: viewModel.isStreaming) { _ in
                            followBottom(proxy)
                        }
                        .onAppear {
                            resetScrollFollow(proxy)
                        }
                        .onChange(of: session.id) { _ in
                            resetScrollFollow(proxy)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
    }

    private func composerDock(welcome: Bool) -> some View {
        VStack(spacing: 6) {
                DraftStatus(history: viewModel.history)
                if viewModel.isChipStreaming {
                    Button("Chip is replying · Show conversation") { open(.chip) }
                        .buttonStyle(.link)
                } else if let page = viewModel.workspaceGeneration {
                    Button("\(page.rawValue) in progress · Show task") { open(page) }
                        .buttonStyle(.link)
                } else if let notice = viewModel.errorNotice {
                    ErrorBanner(
                        notice: notice,
                        onAction: { performErrorAction(notice.action) },
                        onDismiss: { viewModel.dismissError() }
                    )
                } else if viewModel.hasRetainedReply {
                    Button("Review retained reply…"){performErrorAction(.reviewPendingReply)}
                        .buttonStyle(.link)
                } else if !["", "done", "streaming…"].contains(viewModel.statusMessage) {
                    Text(viewModel.statusMessage).font(.caption).foregroundStyle(Color.readableSecondary)
                }
                PromptBox(model: viewModel, focused: $composerFocused, welcome: welcome,
                          managePlugins: { open(.plugins) })
                    .padding(.top, welcome ? 0 : 14)
            }
            .frame(maxWidth: 720)
    }

    private func performErrorAction(_ action: ChatErrorNotice.Action?) {
        switch action {
        case .retryLastReply:
            viewModel.retryLastReply()
        case .retryConnection:
            Task { await viewModel.refreshConnection() }
        case .reloadSessions:
            Task { await viewModel.refreshSessions() }
        case .reviewPendingReply:
            Task {
                do {
                    retainedReplyPreview=try await viewModel.prepareRetainedReply()
                } catch {retainedReplyIssue=true}
            }
        case nil:
            break
        }
    }

    private func updateTranscriptMetrics(
        _ metrics: TranscriptMetrics,
        viewportHeight: Double
    ) {
        transcriptMetrics = metrics
        scrollFollow.update(
            contentHeight: metrics.contentHeight,
            viewportHeight: viewportHeight,
            offset: metrics.offset
        )
    }

    /// Auto-scroll to the end only while the reader is following the
    /// bottom; scrolling up leaves their position untouched as new output
    /// arrives.
    private func followBottom(_ proxy: ScrollViewProxy) {
        guard !findOpen, viewModel.followsLiveReply, scrollFollow.isFollowing else { return }
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// A newly opened or switched session starts at its latest message and
    /// follows new output until the reader scrolls away. Jump after the next
    /// layout pass so a long transcript is scrolled after its content exists.
    private func resetScrollFollow(_ proxy: ScrollViewProxy) {
        scrollFollow.reset()
        transcriptMetrics = TranscriptMetrics(contentHeight: 0, offset: 0)
        let restore = viewModel.current.flatMap { viewModel.history.anchors[$0.id] }
        DispatchQueue.main.async {
            if let id = viewModel.history.target ?? restore {
                scrollFollow.pause()
                proxy.scrollTo(id, anchor: viewModel.history.target == nil ? .top : .center)
            } else {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private func sidebarToggleButton(help: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .timingCurve(0.25, 0.8, 0.25, 1, duration: 0.24)) {
                sidebarVisible.toggle()
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 15))
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceButtonStyle())
        .keyboardShortcut("s", modifiers: [.control, .command])
        .foregroundStyle(Color.readableSecondary)
        .accessibilityLabel(help)
        .help(help)
    }

    private var connectionFooter: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle()
                    .fill(connectionColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(connectionSummary)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if case .connected = viewModel.connection {
                Text(verbatim: viewModel.endpoint?.label ?? "")
                    .font(.caption2)
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 14)
            }
        }
        .help(viewModel.endpoint == nil ? "Set a local API in Settings (⌘,)" : viewModel.connection.label)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Connection status: \(connectionSummary)")
    }

    private var connectionSummary: String {
        if viewModel.endpoint == nil { return "Choose a local model" }
        if viewModel.endpoint?.isOnDevice == true {
            switch viewModel.connection {
            case .checking: return "Checking availability…"
            case .connected: return "On-device model ready"
            case .unavailable: return "Model unavailable"
            }
        }
        switch viewModel.connection {
        case .checking:
            return "Connecting…"
        case .connected:
            return "Local API online"
        case .unavailable:
            return "Local API offline"
        }
    }

    private var connectionColor: Color {
        if viewModel.endpoint == nil { return .secondary }
        switch viewModel.connection {
        case .checking:
            return .orange
        case .connected:
            return .green
        case .unavailable:
            return .red
        }
    }

}

// MARK: - Message rows

/// Measured scrollable transcript content: total height (including bottom
/// padding) and the current offset from the content's top.
private struct TranscriptMetrics: Equatable {
    var contentHeight: Double
    var offset: Double
}

private struct VisibleMessageKey: PreferenceKey {
    static var defaultValue: [MessagePosition] = []
    static func reduce(value: inout [MessagePosition], nextValue: () -> [MessagePosition]) {
        if value.isEmpty { value = nextValue() }
    }
}

private struct MessagePosition: View, Equatable {
    let id: UUID
    var body: some View {
        GeometryReader { frame in
            Color.clear.preference(key: VisibleMessageKey.self,
                                   value: frame.frame(in: .named("transcriptScroll")).maxY > 0 ? [self] : [])
        }
    }
}

private struct DraftStatus: View {
    @ObservedObject var history: ChatHistory
    var body: some View {
        if let issue = history.issue {
            HStack {
                Text(issue).font(.callout)
                if !history.loadFailed { Button("Retry") { history.flush() }.buttonStyle(.link) }
            }.foregroundStyle(.orange)
        }
    }
}

private struct MessageRow: View {
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard
    @AppStorage(WorkspaceReadingWidth.key) private var readingWidth = WorkspaceReadingWidth.standard
    @Environment(\.schedulePrompt) private var schedule
    let message: ChatMessage
    var chip: ChipConversation?
    var showRetry: Bool = false
    var onRetry: () -> Void = {}
    var canBranch = false
    var branch: (ChatBranchMode) -> Void = { _ in }
    var bookmarkControl: MessageBookmarkControl?
    var saveArtifact: (String, String, Artifact.Kind, String) -> Void = { _, _, _, _ in }

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        Text("You")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.readableSecondary)
                        if let count = message.reviewedImageCount, (1...3).contains(count) {
                            Label(count == 1 ? "1 image reviewed" : "\(count) images reviewed", systemImage: "photo")
                                .font(.caption2).foregroundStyle(Color.readableSecondary)
                                .help("Image data is not saved or reused. This label records review, not proof of delivery.")
                        } else if message.reviewedContext == true {
                            Label("Reviewed context", systemImage: "checkmark.shield")
                                .font(.caption2).foregroundStyle(Color.readableSecondary)
                                .help("Earlier messages were selected for this request. Review context again for a new request.")
                        }
                        if !message.content.isEmpty {
                            MessageCopyButton(content: message.content, role: .user)
                            Button { branch(.editPrompt) } label: {
                                Image(systemName: "pencil").foregroundStyle(Color.readableSecondary).frame(width: 24, height: 24)
                            }.buttonStyle(WorkspaceButtonStyle()).disabled(!canBranch || message.state != .complete)
                                .accessibilityLabel("Edit in new branch").help("Edit this prompt in a separate chat")
                            branchButton
                            if let bookmarkControl { bookmarkControl }
                            Button { schedule(message.content) } label: {
                                Image(systemName: "calendar.badge.plus").foregroundStyle(Color.readableSecondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(WorkspaceButtonStyle()).help("Schedule this prompt…")
                            .accessibilityLabel("Schedule this prompt")
                        }
                    }
                    Text(message.content)
                        .font(.system(size: reading.pointSize))
                        .lineSpacing(reading.lineSpacing)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .frame(maxWidth: readingWidth.userBubble, alignment: .trailing)
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    ChipmunkMark(size: 22)
                    Text("Chipmunk")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    if let receipt = message.receipt {
                        RouteLabel(receipt: receipt)
                    }
                    if message.state != .complete {
                        MessageStateBadge(state: message.state)
                    }
                    if !message.content.isEmpty {
                        MessageCopyButton(content: message.content, role: .assistant)
                        branchButton
                        if let bookmarkControl { bookmarkControl }
                        if message.state == .complete {
                            Menu {
                                Button("Save response as document") {
                                    saveArtifact(Artifact.suggestedTitle(message.content), message.content, .document, "")
                                }
                                ForEach(Array(ChatArtifact.extract(from: [message]).enumerated()), id: \.element.id) { index, block in
                                    Button("Save \(block.language) block \(index + 1)") {
                                        saveArtifact("\(block.language) snippet", block.code, .code, block.language)
                                    }
                                }
                            } label: {
                                Image(systemName: "square.on.square").foregroundStyle(Color.readableSecondary)
                                    .frame(width: 24, height: 24)
                            }
                            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle()).fixedSize()
                            .accessibilityLabel("Save to Artifacts").help("Save to Artifacts")
                            if let chip { AskChipButton(chip: chip, title: "Chat reply", text: message.content) }
                        }
                    }
                }
                // Free-form text, no surrounding box. Every assistant
                // state renders through the same Markdown/LaTeX view;
                // the state badge stays visible and the stored raw text
                // is never modified.
                MarkdownView(content: message.content)
                    .equatable()
                    .textSelection(.enabled)
                if let explanation = stateExplanation {
                    Text(explanation)
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                // The latest failed or interrupted attempt offers an
                // explicit Retry: a fresh generation from the original
                // prompt. The failed or partial reply stays visible
                // above, and stays out of the retry's model context.
                if showRetry, message.state == .failed || message.state == .interrupted {
                    Button("Retry", action: onRetry)
                        .buttonStyle(ActionStyle(compact: true))
                        .padding(.top, 2)
                        .help("Generate a new reply to the original prompt")
                        .accessibilityHint("Generates a new reply to your original prompt")
                }
            }
        }
    }

    private var branchButton: some View {
        Button { branch(.throughMessage) } label: {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.readableSecondary)
                .frame(width: 24, height: 24)
        }.buttonStyle(WorkspaceButtonStyle())
            .disabled(!canBranch)
            .accessibilityLabel("Branch from here")
            .help("Create a new chat through this message")
    }

    private var stateExplanation: String? {
        switch message.state {
        case .failed:
            return showRetry
                ? "This reply didn't finish. Retry to generate a new response."
                : "This reply didn't finish and won't be included in follow-up messages."
        case .interrupted:
            return showRetry
                ? "This reply stopped before it finished. Retry to generate a new response."
                : "This reply stopped before it finished and won't be included in follow-up messages."
        case .canceled:
            return "This reply was canceled and won't be included in follow-up messages."
        case .complete, .streaming:
            return nil
        }
    }
}

private struct MessageStateBadge: View {
    let state: MessageState

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: iconName)
                .font(.caption2)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(Capsule().fill(tint.opacity(0.12)))
        .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 1))
    }

    private var title: String {
        switch state {
        case .complete: return "Complete"
        case .interrupted: return "Interrupted"
        case .failed: return "Failed"
        case .canceled: return "Canceled"
        case .streaming: return "Streaming"
        }
    }

    private var iconName: String {
        switch state {
        case .complete: return "checkmark.circle.fill"
        case .interrupted: return "pause.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .canceled: return "xmark.circle.fill"
        case .streaming: return "ellipsis.circle.fill"
        }
    }

    private var tint: Color {
        switch state {
        case .complete: return .green
        case .interrupted, .streaming: return .orange
        case .failed: return .red
        case .canceled: return .secondary
        }
    }
}

struct MessageCopyButton: View {
    let content: String
    let role: MessageRole

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copyMessage) {
            Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                .font(.caption.weight(.medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(didCopy ? Color.primary : Color.readableSecondary)
        .help(didCopy ? "Copied to clipboard" : "Copy \(roleLabel)")
        .accessibilityLabel(didCopy ? "Copied" : "Copy \(roleLabel)")
        .accessibilityHint("Copies the raw message text to the clipboard")
        .onDisappear {
            resetTask?.cancel()
        }
    }

    private var roleLabel: String {
        role == .user ? "your message" : "assistant reply"
    }

    private func copyMessage() {
        guard MessageClipboard.copy(content) else { return }
        didCopy = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }
}

enum MessageClipboard {
    @discardableResult
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

private struct ErrorBanner: View {
    let notice: ChatErrorNotice
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(Color(nsColor: .systemRed))
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    Text(notice.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if let action = notice.action {
                        Button(actionTitle(for: action), action: onAction)
                            .buttonStyle(ActionStyle(compact: true))
                            .controlSize(.small)
                            .help(actionHelp(for: action))
                    }
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.readableSecondary)
                    .help("Dismiss error")
                    .accessibilityLabel("Dismiss error")
                }
                Text(notice.message)
                    .font(.callout)
                    .foregroundStyle(.primary)
                if let detail = notice.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.red.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.red.opacity(0.32), lineWidth: 1)
        )
    }

    private func actionTitle(for action: ChatErrorNotice.Action) -> String {
        switch action {
        case .retryLastReply, .retryConnection: return "Retry"
        case .reloadSessions: return "Reload"
        case .reviewPendingReply: return "Review reply"
        }
    }

    private func actionHelp(for action: ChatErrorNotice.Action) -> String {
        switch action {
        case .retryLastReply: return "Generate a new reply to the original prompt"
        case .retryConnection: return "Reload local models"
        case .reloadSessions: return "Reload the session list"
        case .reviewPendingReply: return "Review or copy the retained reply separately"
        }
    }
}

private struct StreamingRow: View {
    let draft: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                ChipmunkMark(size: 22)
                Text("Chipmunk")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                MessageStateBadge(state: .streaming)
            }
            Group {
                if draft.isEmpty {
                    ProgressView().controlSize(.small).accessibilityLabel("Generating reply")
                } else {
                    MarkdownView(content: draft)
                        .equatable()
                }
            }
            .textSelection(.enabled)
        }
    }
}
