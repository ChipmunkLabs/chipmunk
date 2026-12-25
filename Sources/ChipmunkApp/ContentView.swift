import SwiftUI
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
struct ContentView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var selection: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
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
            // Sidebar toggle sits next to the floating traffic lights.
            HStack {
                sidebarToggleButton(help: "Hide sidebar")
                Spacer()
            }
            .padding(.leading, 72)
            .frame(height: 28, alignment: .top)
            .offset(y: -28)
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
                composer
                Text(viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        } else {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        }
        // When folded, the toggle moves here — next to the traffic
        // lights, which now float over the detail pane.
        .overlay(alignment: .topLeading) {
            if columnVisibility == .detailOnly {
                sidebarToggleButton(help: "Show sidebar")
                    .padding(.leading, 72)
                    .offset(y: -28)
            }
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
                    Text("You")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.readableSecondary)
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
                        Text(message.state.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.primary.opacity(0.35))
                            )
                    }
                }
                // Free-form text, no surrounding box. Every assistant
                // state renders through the same Markdown/LaTeX view;
                // the state badge stays visible and the stored raw text
                // is never modified.
                MarkdownView(content: message.content)
                    .equatable()
                    .textSelection(.enabled)
                // The latest failed or interrupted attempt offers an
                // explicit Retry: a fresh generation from the original
                // prompt. The failed or partial reply stays visible
                // above, and stays out of the retry's model context.
                if showRetry, message.state == .failed || message.state == .interrupted {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                        .help("Generate a new reply to the original prompt")
                }
            }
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
                Text("streaming")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(.orange.opacity(0.6))
                    )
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
