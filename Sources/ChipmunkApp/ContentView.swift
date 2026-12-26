import SwiftUI
import AppKit
import ChipmunkCore

/// Layout decisions (reversible, for Donghui's review):
///   - User messages: right-aligned bubble, capped so long prompts stay readable.
///   - Assistant responses: left-aligned rendered Markdown/LaTeX, no surrounding box.
///   - Model selector lives in the composer, compact beneath the message field;
///     attachment control is a disabled placeholder until file uploads land.
///   - Empty sessions and the no-session state give a direct start action.
///   - Connection state is always visible in the sidebar footer.
///   - Sidebar selection uses a darker blue than the system selection tint so
///     the selected session's secondary metadata keeps readable contrast.
///   - Each message has an inline copy control; failures use an in-context
///     banner above the composer and a plain-language explanation in the reply.
struct ContentView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var selection: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// In normal windows the hidden-title-bar traffic lights occupy the top
    /// 28pt safe area, and the top controls sit in that strip beside them.
    /// Full screen removes that safe area and the traffic lights, so the
    /// controls must stay in the content area instead of being offset off
    /// the top edge.
    @State private var isFullScreen = false
    /// Set once when the first session appears so the composer is immediately
    /// ready for keyboard input without stealing focus on later sidebar moves.
    @State private var didInitialFocus = false
    @State private var focusComposerAfterStreaming = false
    @FocusState private var composerFocused: Bool
    /// Whether the transcript should follow new streaming output. Driven
    /// by scroll geometry via `ScrollFollowState`: following stops when the
    /// reader scrolls up into earlier messages and resumes only when they
    /// scroll back to the bottom.
    @State private var scrollFollow = ScrollFollowState()
    @State private var transcriptMetrics = TranscriptMetrics(contentHeight: 0, offset: 0)

    var body: some View {
        splitView
            .background(FullScreenObserver { fullScreen in
                guard isFullScreen != fullScreen else { return }
                DispatchQueue.main.async {
                    if isFullScreen != fullScreen {
                        isFullScreen = fullScreen
                    }
                }
            })
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } detail: {
            detail
        }
        // Keep the split view from squeezing the header and composer
        // into a cramped, unreadable layout in a tiny window.
        .frame(minWidth: 760, minHeight: 520)
        // Hidden title bar + no toolbar: no header strip with the
        // traffic-light area, sidebar toggle, or app title. The
        // new-session control lives in the sidebar content instead.
        .toolbar(.hidden, for: .windowToolbar)
        .alert("Rename session", isPresented: $viewModel.showRenameAlert) {
            TextField("Title", text: $viewModel.renameText)
            Button("Rename") { viewModel.confirmRename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete this session?",
            isPresented: $viewModel.showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { viewModel.confirmDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The conversation will be removed from this Mac.")
        }
        .onAppear {
            selection = viewModel.current?.id
        }
        .onChange(of: viewModel.current?.id) { newValue in
            // Keep the sidebar selection in sync when a session is created
            // programmatically (new session / delete fallback).
            if selection != newValue {
                selection = newValue
            }
            if !didInitialFocus, newValue != nil {
                didInitialFocus = true
                DispatchQueue.main.async {
                    composerFocused = true
                }
            }
        }
        .onChange(of: viewModel.composerFocusRequest) { _ in
            // New Session and Send request focus explicitly; switching
            // sessions from the sidebar does not steal keyboard focus.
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
            guard !streaming, focusComposerAfterStreaming else { return }
            focusComposerAfterStreaming = false
            DispatchQueue.main.async {
                composerFocused = true
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Sidebar toggle sits next to the floating traffic lights in a
            // normal window, and at the top edge in full screen.
            HStack {
                sidebarToggleButton(help: "Hide sidebar")
                Spacer()
            }
            .padding(.leading, topLeadingControlInset)
            .frame(height: 28, alignment: .top)
            .offset(y: titleBarOffset)
            // New session lives in the content now that the window
            // toolbar is hidden.
            Button {
                Task { await viewModel.newSession() }
            } label: {
                Label("New session", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isStreaming)
            .help("Create a new session (⌘N)")
            .accessibilityHint("Creates a blank conversation")
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)
            // Sessions are listed directly — no section header.
            List(selection: $selection) {
                ForEach(viewModel.sessions) { summary in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.title)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(
                                selection == summary.id ? Color.white : Color.primary
                            )
                        Text(sessionSubtitle(for: summary))
                            .font(.caption)
                            .foregroundStyle(
                                selection == summary.id
                                    ? Color.white.opacity(0.95)
                                    : Color.readableSecondary
                            )
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tag(summary.id)
                    .accessibilityElement(children: .combine)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selection == summary.id
                                  ? Color.accessibleSelection
                                  : Color.clear)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                    )
                    .help(sessionHelp(for: summary))
                    .contextMenu {
                        Button("Rename…") { viewModel.requestRename(id: summary.id) }
                        Button("Delete…", role: .destructive) {
                            viewModel.requestDelete(id: summary.id)
                        }
                    }
                }
            }
            // Connection status lives in the sidebar footer: a principal
            // toolbar item competed with the split-view header and got
            // squeezed out in narrow windows.
            Divider()
            connectionFooter
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .padding(.top, fullScreenTopClearance)
        .onChange(of: selection) { newValue in
            if let id = newValue {
                Task { await viewModel.openSession(id: id) }
            }
        }
    }

    // MARK: - Detail

    private var detail: some View {
        Group {
            if let session = viewModel.current {
            VStack(spacing: 0) {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                VStack(alignment: .leading, spacing: 16) {
                                    ForEach(session.messages) { message in
                                        MessageRow(
                                            message: message,
                                            showRetry: !viewModel.isStreaming
                                                && viewModel.canRetryLastReply
                                                && message.id == session.messages.last?.id,
                                            onRetry: { viewModel.retryLastReply() }
                                        )
                                    }
                                    if viewModel.isStreaming {
                                        StreamingRow(draft: viewModel.draftReply)
                                    }
                                    if session.messages.isEmpty && !viewModel.isStreaming {
                                        emptyTranscriptView(
                                            viewportHeight: Double(viewport.size.height)
                                        )
                                    }
                                }
                                .padding(20)
                                .frame(maxWidth: 760, alignment: .leading)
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
                        .coordinateSpace(name: "transcriptScroll")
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
                VStack(spacing: 0) {
                    if let notice = viewModel.errorNotice {
                        ErrorBanner(
                            notice: notice,
                            onAction: { performErrorAction(notice.action) },
                            onDismiss: { viewModel.dismissError() }
                        )
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    }
                    composer
                    if viewModel.errorNotice == nil, !viewModel.statusMessage.isEmpty {
                        Text(viewModel.statusMessage)
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    }
                }
                .layoutPriority(1)
            }
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    Text("🐿️")
                        .font(.system(size: 48))
                        .accessibilityHidden(true)
                    Text("Chipmunk")
                        .font(.title.weight(.semibold))
                    Text("Pick a session or start a new one.")
                        .foregroundStyle(Color.readableSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await viewModel.newSession() }
                    } label: {
                        Label("New session", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isStreaming)
                    .padding(.top, 4)
                    .help("Create a new session (⌘N)")
                    .accessibilityHint("Creates a blank conversation")
                }
                .padding(24)
                Spacer(minLength: 0)
                // Errors can happen before any conversation is open, such
                // as a failed session-list load or a failed New session
                // create. Keep them visible here too instead of hiding them
                // behind the no-session placeholder.
                if let notice = viewModel.errorNotice {
                    ErrorBanner(
                        notice: notice,
                        onAction: { performErrorAction(notice.action) },
                        onDismiss: { viewModel.dismissError() }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .frame(maxWidth: 620)
                } else if !viewModel.statusMessage.isEmpty {
                    Text(viewModel.statusMessage)
                        .font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        }
        // When folded, the toggle moves here — next to the traffic
        // lights, which now float over the detail pane.
        .overlay(alignment: .topLeading) {
            if columnVisibility == .detailOnly {
                sidebarToggleButton(help: "Show sidebar")
                    .padding(.top, fullScreenTopClearance)
                    .padding(.leading, topLeadingControlInset)
                    .offset(y: titleBarOffset)
            }
        }
    }

    private var titleBarOffset: CGFloat {
        isFullScreen ? 0 : -28
    }

    private var topLeadingControlInset: CGFloat {
        isFullScreen ? 12 : 72
    }

    /// Full-screen windows have a system titlebar/toolbar reveal strip across
    /// the top of the screen (44pt on macOS) that receives mouse clicks
    /// instead of the window underneath. In a normal window the hidden-title
    /// bar controls occupy that space beside the traffic lights; in full
    /// screen, reserve room below it so sidebar controls remain clickable.
    private var fullScreenTopClearance: CGFloat {
        isFullScreen ? 46 : 0
    }

    private func performErrorAction(_ action: ChatErrorNotice.Action?) {
        switch action {
        case .retryLastReply:
            viewModel.retryLastReply()
        case .retryConnection:
            Task { await viewModel.refreshConnection() }
        case .reloadSessions:
            Task { await viewModel.refreshSessions() }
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
        guard scrollFollow.isFollowing else { return }
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    /// A newly opened or switched session starts at its latest message and
    /// follows new output until the reader scrolls away. Jump after the next
    /// layout pass so a long transcript is scrolled after its content exists.
    private func resetScrollFollow(_ proxy: ScrollViewProxy) {
        scrollFollow.reset()
        transcriptMetrics = TranscriptMetrics(contentHeight: 0, offset: 0)
        DispatchQueue.main.async {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    private func sidebarToggleButton(help: String) -> some View {
        Button {
            columnVisibility = columnVisibility == .all ? .detailOnly : .all
        } label: {
            Image(systemName: "sidebar.left")
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            if case .connected(let model) = viewModel.connection, !model.isEmpty {
                Text(model)
                    .font(.caption2)
                    .foregroundStyle(Color.readableSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 14)
            }
        }
        .help(viewModel.connection.label)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Connection status: \(viewModel.connection.label)")
    }

    private var connectionSummary: String {
        switch viewModel.connection {
        case .checking:
            return "Checking omlx…"
        case .connected:
            return "omlx reachable"
        case .unavailable:
            return "omlx unreachable"
        }
    }

    private var connectionColor: Color {
        switch viewModel.connection {
        case .checking:
            return .orange
        case .connected:
            return .green
        case .unavailable:
            return .red
        }
    }

    private func sessionSubtitle(for summary: SessionSummary) -> String {
        let count = summary.messageCount
        let noun = count == 1 ? "message" : "messages"
        return "\(count) \(noun) · \(summary.model ?? "no model")"
    }

    private func sessionHelp(for summary: SessionSummary) -> String {
        "\(summary.title)\n\(sessionSubtitle(for: summary))"
    }

    // MARK: - Empty states

    @ViewBuilder
    private func emptyTranscriptView(viewportHeight: Double) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "text.bubble")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Color.readableSecondary)
                .accessibilityHidden(true)
            Text("Start a conversation")
                .font(.title3.weight(.semibold))
            Text("Send a message below. Replies stream from your local model.")
                .foregroundStyle(Color.readableSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .frame(
            maxWidth: .infinity,
            minHeight: max(0, viewportHeight - 40),
            alignment: .center
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    // Placeholder: file attachments are not implemented yet.
                } label: {
                    Image(systemName: "paperclip")
                }
                .disabled(true)
                .help("Attachments coming soon")
                .accessibilityLabel("Attach file")
                .accessibilityHint("Attachments are not available yet")

                ZStack(alignment: .topLeading) {
                    TextField(
                        "",
                        text: $viewModel.draftPrompt,
                        axis: .vertical
                    )
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...6)
                        .focused($composerFocused)
                        .disabled(viewModel.isStreaming)
                        .onSubmit {
                            viewModel.sendDraft()
                            viewModel.requestComposerFocus()
                        }
                        .accessibilityLabel("Message")
                        .accessibilityHint("Press Return to send")
                    if viewModel.draftPrompt.isEmpty {
                        // The system placeholder color is too faint on the
                        // rounded field (about 1.8:1). Draw our own readable
                        // placeholder without intercepting clicks or focus.
                        Text("Ask something… (Return to send)")
                            .foregroundStyle(Color.readablePlaceholder)
                            .padding(.leading, 11)
                            .padding(.top, 3)
                            .opacity(viewModel.isStreaming ? 0.5 : 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }

                if viewModel.isStreaming {
                    Button("Stop") {
                        viewModel.stop()
                        viewModel.requestComposerFocus()
                    }
                    .help("Stop generating the current reply")
                } else {
                    Button("Send") {
                        viewModel.sendDraft()
                        viewModel.requestComposerFocus()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedDraft.isEmpty)
                    .help(trimmedDraft.isEmpty
                          ? "Type a message to send"
                          : "Send the message (Return)")
                }
            }

            HStack(spacing: 6) {
                modelPicker
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var trimmedDraft: String {
        viewModel.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var modelOptions: [String] {
        var names = viewModel.models.map(\.name)
        if !viewModel.selectedModel.isEmpty,
           !names.contains(viewModel.selectedModel) {
            names.insert(viewModel.selectedModel, at: 0)
        }
        return names
    }

    @ViewBuilder
    private var modelPicker: some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu")
                .font(.caption)
                .foregroundStyle(Color.readableSecondary)
                .accessibilityHidden(true)

            if viewModel.models.isEmpty {
                HStack(spacing: 5) {
                    Text(viewModel.selectedModel.isEmpty
                         ? "No models found"
                         : viewModel.selectedModel)
                        .font(.callout)
                        .foregroundStyle(Color.readableSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !viewModel.selectedModel.isEmpty {
                        Text("unavailable")
                            .font(.caption)
                            .foregroundStyle(Color.readableSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: 340, alignment: .leading)
                .help(viewModel.selectedModel.isEmpty
                      ? "No models are available from the local server"
                      : "Current model is unavailable because the model list could not be loaded")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Model")
                .accessibilityValue(viewModel.selectedModel.isEmpty
                                   ? "No models found"
                                   : "\(viewModel.selectedModel), unavailable")
            } else {
                Picker("Model", selection: $viewModel.selectedModel) {
                    ForEach(modelOptions, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: 340, alignment: .leading)
                .help("Choose a model for the next message")
                .accessibilityLabel("Model")
                .accessibilityValue(viewModel.selectedModel.isEmpty
                                   ? "No model selected"
                                   : viewModel.selectedModel)
            }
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

private struct MessageRow: View {
    let message: ChatMessage
    var showRetry: Bool = false
    var onRetry: () -> Void = {}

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
                        if !message.content.isEmpty {
                            MessageCopyButton(content: message.content, role: .user)
                        }
                    }
                    Text(message.content)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .padding(10)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .frame(maxWidth: 560, alignment: .trailing)
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Assistant")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
                    if message.state != .complete {
                        MessageStateBadge(state: message.state)
                    }
                    if !message.content.isEmpty {
                        MessageCopyButton(content: message.content, role: .assistant)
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
                        .buttonStyle(.bordered)
                        .padding(.top, 2)
                        .help("Generate a new reply to the original prompt")
                        .accessibilityHint("Generates a new reply to your original prompt")
                }
            }
        }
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

private struct MessageCopyButton: View {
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
                            .buttonStyle(.bordered)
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
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.red.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.red.opacity(0.32), lineWidth: 1)
        )
    }

    private func actionTitle(for action: ChatErrorNotice.Action) -> String {
        switch action {
        case .retryLastReply, .retryConnection: return "Retry"
        case .reloadSessions: return "Reload"
        }
    }

    private func actionHelp(for action: ChatErrorNotice.Action) -> String {
        switch action {
        case .retryLastReply: return "Generate a new reply to the original prompt"
        case .retryConnection: return "Reload the model list from oMLX"
        case .reloadSessions: return "Reload the session list"
        }
    }
}

private struct StreamingRow: View {
    let draft: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Assistant")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.readableSecondary)
                MessageStateBadge(state: .streaming)
            }
            Group {
                if draft.isEmpty {
                    Text("…")
                } else {
                    MarkdownView(content: draft)
                        .equatable()
                }
            }
            .textSelection(.enabled)
        }
    }
}

private extension Color {
    /// High-contrast secondary text for captions and metadata (about 5:1 on
    /// the light detail surface and 9:1 in dark mode).
    static let readableSecondary = Color.primary.opacity(0.72)
    /// Placeholder text that remains readable before the composer is focused.
    static let readablePlaceholder = Color.primary.opacity(0.68)
    /// Darker system-blue selection tint that keeps white text above 4.5:1.
    static let accessibleSelection = Color(red: 0.03, green: 0.29, blue: 0.64)
}

// MARK: - Window state

/// Reports whether the hosting window is in full screen. A normal hidden
/// title bar leaves 28pt at the top for the traffic lights; full screen
/// removes that inset, so the top controls must not stay offset upward.
private struct FullScreenObserver: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        context.coordinator.onChange = onChange
        nsView.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
    }

    final class Coordinator {
        var onChange: (Bool) -> Void
        private weak var window: NSWindow?
        private var tokens: [NSObjectProtocol] = []
        private var lastReported: Bool?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
        }

        func attach(to window: NSWindow?) {
            guard window !== self.window else {
                report(window?.styleMask.contains(.fullScreen) ?? false)
                return
            }
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens.removeAll()
            self.window = window
            report(window?.styleMask.contains(.fullScreen) ?? false)
            guard let window else { return }
            let center = NotificationCenter.default
            for name in [
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didEnterFullScreenNotification,
            ] {
                tokens.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.report(true)
                })
            }
            tokens.append(center.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                guard let window else { return }
                self?.report(window.styleMask.contains(.fullScreen))
            })
        }

        private func report(_ fullScreen: Bool) {
            guard lastReported != fullScreen else { return }
            lastReported = fullScreen
            let callback = onChange
            DispatchQueue.main.async {
                callback(fullScreen)
            }
        }

        deinit {
            tokens.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

private final class WindowObserverView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    private weak var reportedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window !== reportedWindow else { return }
        reportedWindow = window
        onWindowChange?(window)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
