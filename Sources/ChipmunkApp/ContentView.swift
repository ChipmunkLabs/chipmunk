import SwiftUI
import ChipmunkCore

/// Layout decisions (reversible, for Donghui's review):
///   - User messages: right-aligned bubble.
///   - Assistant responses: left-aligned plain text, no surrounding box.
///   - Model selector lives in the composer; attachment control is a
///     disabled placeholder until file uploads land.
///   - Connection state is always visible in the sidebar footer.
struct ContentView: View {
    @ObservedObject var viewModel: ChatViewModel
    @State private var input = ""
    @State private var selection: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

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
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(session.messages) { message in
                            MessageRow(message: message)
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

private struct MessageRow: View {
    let message: ChatMessage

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
                // Free-form text, no surrounding box. Only completed
                // replies render as Markdown; interrupted/failed replies
                // and streaming drafts (StreamingRow) stay plain text
                // until a reply completes and is stored.
                if message.state == .complete {
                    MarkdownView(content: message.content)
                        .textSelection(.enabled)
                } else {
                    Text(message.content)
                        .textSelection(.enabled)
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
            Text(draft.isEmpty ? "…" : draft)
                .textSelection(.enabled)
        }
    }
}
