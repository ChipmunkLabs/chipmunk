import SwiftUI
import ChipmunkCore

/// Layout decisions (reversible, for Donghui's review):
///   - User messages: right-aligned bubble.
///   - Assistant responses: left-aligned rendered Markdown/LaTeX, no surrounding box.
///   - Model selector lives in the composer; attachment control is a
///     disabled placeholder until file uploads land.
///   - Connection state is always visible in the sidebar footer.
struct ContentView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var input = ""
    @State private var selection: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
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
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 8)
            // Sessions are listed directly — no section header.
            List(selection: $selection) {
                ForEach(viewModel.sessions) { summary in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.title).lineLimit(1)
                        Text("\(summary.messageCount) msgs · \(summary.model ?? "no model")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(summary.id)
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
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.connection.isConnected ? .green : .red)
                    .frame(width: 9, height: 9)
                Text(viewModel.connection.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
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
                                        Text("Send a message to start. Replies stream from your local model.")
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .center)
                                            .padding(.top, 40)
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
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        } else {
            VStack {
                Text("🐿️").font(.system(size: 48))
                Text("Chipmunk").font(.title)
                Text("Pick a session or start a new one.")
                    .foregroundStyle(.secondary)
            }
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
        .foregroundStyle(.secondary)
        .accessibilityLabel(help)
        .help(help)
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Model", selection: $viewModel.selectedModel) {
                if viewModel.models.isEmpty {
                    Text("No models found").tag("")
                }
                ForEach(viewModel.models) { model in
                    Text(model.name).tag(model.name)
                }
            }
            .pickerStyle(.menu)
            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    // Placeholder: file attachments are not implemented yet.
                } label: {
                    Image(systemName: "paperclip")
                }
                .disabled(true)
                .help("Attachments coming soon")

                TextField("Ask something… (Enter to send)", text: $input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .disabled(viewModel.isStreaming)
                    .onSubmit {
                        viewModel.send(input)
                        input = ""
                    }

                if viewModel.isStreaming {
                    Button("Stop") { viewModel.stop() }
                } else {
                    Button("Send") {
                        viewModel.send(input)
                        input = ""
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(.bar)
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
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("You")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(message.content)
                        .padding(10)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Assistant")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if message.state != .complete {
                        Text(message.state.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(.secondary.opacity(0.4))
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
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
