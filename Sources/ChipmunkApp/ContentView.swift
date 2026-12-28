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
    @State private var sidebarVisible = true
    private var showsSidebar: Bool { sidebarVisible && page != .settings }
    @State private var sidebarWidth: CGFloat = 258
    @GestureState private var resizeOffset: CGFloat = 0
    private let topInset: CGFloat = 5

    private var currentSidebarWidth: CGFloat { min(350, max(215, sidebarWidth + resizeOffset)) }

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
            // One stationary control survives both sides of the split-view
            // transition. The window safe area already clears the traffic lights.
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
                .disabled(!showsSidebar || viewModel.changingProvider)
            // Keep the chat mounted to preserve its draft and scroll position.
            ZStack {
                detail
                    .id(viewModel.resetEpoch)
                    .opacity(active ? 1 : 0)
                    .disabled(!active)
                    .allowsHitTesting(active)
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
        .alert("Rename chat", isPresented: $viewModel.showRenameAlert) {
            TextField("Title", text: $viewModel.renameText)
            Button("Rename") { viewModel.confirmRename() }
            Button("Cancel", role: .cancel) {}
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
            if viewModel.current == nil { composerFocused = true }
        }
        .onChange(of: active) { visible in
            if !visible { composerFocused = false }
            else if !viewModel.isStreaming { composerFocused = true }
        }
        .onChange(of: viewModel.current?.id) { newValue in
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
            guard active else { return }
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
            guard active, !streaming, focusComposerAfterStreaming else { return }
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
            ChatSidebar(model: viewModel, page: page, open: open, newChat: newChat)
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

    private var detail: some View {
        let welcome = (viewModel.current?.messages.isEmpty ?? true) && !viewModel.isStreaming
        return VStack(spacing: 0) {
            if welcome {
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    ChipmunkMark(size: 56)
                    Text("What can I help with?")
                        .font(.system(size: 35, weight: .medium, design: .serif))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.bottom, 24)
                .accessibilityAddTraits(.isHeader)
            } else if let session = viewModel.current {
                GeometryReader { viewport in
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                VStack(alignment: .leading, spacing: 26) {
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
            VStack(spacing: 6) {
                if viewModel.isChipStreaming {
                    Button("Chip is replying · Show conversation") { open(.chip) }
                        .buttonStyle(.link)
                } else if let notice = viewModel.errorNotice {
                    ErrorBanner(
                        notice: notice,
                        onAction: { performErrorAction(notice.action) },
                        onDismiss: { viewModel.dismissError() }
                    )
                } else if !["", "done", "streaming…"].contains(viewModel.statusMessage) {
                    Text(viewModel.statusMessage).font(.caption).foregroundStyle(Color.readableSecondary)
                }
                PromptBox(model: viewModel, focused: $composerFocused, welcome: welcome)
                    .padding(.top, welcome ? 0 : 14)
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 24).padding(.bottom, 18)
            .layoutPriority(1)
            if welcome { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceBackground())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: welcome)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !welcome && !sidebarVisible {
                Color.clear.frame(height: 44).allowsHitTesting(false)
            }
        }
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
                Text(verbatim: viewModel.endpoint?.url.absoluteString ?? "")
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
        if viewModel.endpoint == nil { return "No API set" }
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
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .frame(maxWidth: 560, alignment: .trailing)
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    ChipmunkMark(size: 22)
                    Text("Chipmunk")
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
        }
    }

    private func actionHelp(for action: ChatErrorNotice.Action) -> String {
        switch action {
        case .retryLastReply: return "Generate a new reply to the original prompt"
        case .retryConnection: return "Reload local models"
        case .reloadSessions: return "Reload the session list"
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
