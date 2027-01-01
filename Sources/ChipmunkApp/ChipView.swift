import SwiftUI
import ChipmunkCore

struct ChipView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var chip: ChipConversation
    let back: (() -> Void)?
    let settings: () -> Void
    var compact = false
    @Environment(\.showChipPanel) private var showPanel
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var attachmentError = false
    @State private var showModelPicker = false
    @FocusState private var focused: Bool
    @State private var confirmingClear = false
    @State private var notesEditor: ChipNotesDraft?
    @State private var pointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var available: Bool { model.models.contains { $0.name == chip.modelID } }
    private var canSend: Bool { chip.hasDraft && model.canSendToChip }

    var body: some View {
        VStack(spacing: 0) {
            header
            if chip.messages.isEmpty {
                ChipWelcome(pointer: $pointer, mode: chip.mode, compact: compact)
            } else {
                ChipTranscript(model: model, chip: chip, compact: compact, canRetry: model.canSendToChip) {
                    model.sendToChip(retry: true)
                }
            }
            VStack(spacing: compact ? 8 : 11) {
                connection
                if let issue = chip.storageIssue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let excerpt = chip.excerpt {
                    ChipExcerptCard(excerpt: excerpt, remove: { chip.removeExcerpt() })
                }
                if !chip.personalNotes.isEmpty { notesStatus }
                if !compact || chip.messages.isEmpty {
                    ChipModes(chip: chip, compact: compact).disabled(model.isChipStreaming)
                }
                composer
                if compact {
                    HStack {
                        modelPicker.frame(maxWidth: 175, alignment: .leading)
                        Spacer(minLength: 4)
                        if chip.messages.isEmpty {
                            Label("Saved on this Mac", systemImage: "internaldrive")
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                        } else {
                            WorkspaceChoice(label: "Mode", icon: chip.mode.symbol, values: ChipConversation.Mode.allCases,
                                            selection: $chip.mode, title: { $0.rawValue }, compact: true)
                                .fixedSize().disabled(model.isChipStreaming)
                        }
                    }
                } else {
                    Label("Saved on this Mac", systemImage: "internaldrive")
                        .font(.system(size: 12)).foregroundStyle(Color.readableSecondary)
                }
            }
            .frame(maxWidth: 700)
            .padding(.horizontal, compact ? 14 : 24).padding(.top, 8).padding(.bottom, compact ? 8 : 15)
            .layoutPriority(1)
        }
        .contentShape(Rectangle())
        .coordinateSpace(name: "chipPane")
        .onContinuousHover { phase in
            guard !reduceMotion else { return }
            switch phase {
            case .active(let point): pointer = point
            case .ended: pointer = nil
            }
        }
        .alert("Can’t attach this text", isPresented: $attachmentError) {
            Button("OK") { }
        } message: { Text("Copy up to 32 KB of plain text and try again.") }
        .sheet(item: $notesEditor) { draft in
            ChipPersonalNotesSheet(chip: chip, draft: draft)
        }
        .onChange(of: reduceMotion) { _ in pointer = nil }
        .onAppear {
            // Let the regular composer relinquish focus during navigation.
            DispatchQueue.main.async { focused = true }
        }
        .confirmationDialog("Clear your conversation with Chip?", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("Clear conversation", role: .destructive) {
                guard !model.isChipStreaming else { return }
                chip.clear()
                focused = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Chip’s messages and your draft. Personal notes and regular chats are kept.")
        }
    }

    private var header: some View {
        // Equal side columns keep Chip on the pane's center line even with
        // the sidebar hidden or a long model name on the right.
        HStack(spacing: 8) {
            HStack {
                if let back { BackToChat(action: back) }
                else { Color.clear.frame(width: 60, height: 26) }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.readableSecondary)

            Group {
                if chip.messages.isEmpty {
                    Text("Chip").font(.system(size: 16, weight: .semibold))
                } else {
                    ChipAvatar(pointer: $pointer, size: compact ? 56 : 68)
                        .shadow(color: .brown.opacity(0.15), radius: 3, y: 2)
                }
            }
            .frame(width: 68, height: compact ? 54 : 68)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chip").accessibilityAddTraits(.isHeader)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: chip.messages.isEmpty)

            HStack(spacing: 2) {
                if !compact {
                    modelPicker.frame(maxWidth: 206, alignment: .trailing)
                }
                if compact || showPanel != nil {
                    Button {
                        if compact { navigate(.chip) } else { showPanel?() }
                    } label: {
                        Image(systemName: compact ? "arrow.up.left.and.arrow.down.right" : "macwindow.on.rectangle")
                            .font(.system(size: 15, weight: .medium)).frame(width: 29, height: 32)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .accessibilityLabel(compact ? "Open in Chipmunk" : "Float Chip")
                    .help(compact ? "Open in Chipmunk" : "Float Chip (⌥⌘C)")
                }
                Menu {
                    Button("Personal notes…", action: openNotes)
                        .disabled(chip.notesProvider == nil || model.isGenerating || chip.loadFailed)
                    Button("Local API Settings…", action: settings)
                    Divider()
                    Button("New conversation") {
                        chip.startNewConversation()
                        focused = true
                    }.disabled(model.isGenerating)
                    Menu("Conversation history") {
                        if chip.history.isEmpty { Text("No saved conversations") }
                        ForEach(chip.history, id: \.id) { thread in
                            Button {
                                chip.openHistory(thread.id)
                                focused = true
                            } label: {
                                HStack {
                                    Text(thread.title)
                                    if thread.id == chip.activeThreadID { Image(systemName: "checkmark") }
                                }
                            }.disabled(model.isGenerating)
                        }
                    }.disabled(model.isGenerating)
                    Divider()
                    Button("Clear conversation…", role: .destructive) { confirmingClear = true }
                        .disabled(model.isChipStreaming || (chip.messages.isEmpty && !chip.hasDraft && chip.excerpt == nil))
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 19)).frame(width: 32, height: 32)
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle())
                .fixedSize()
                .accessibilityLabel("Chip options").help("Chip options")
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            .foregroundStyle(Color.readableSecondary)
        }
        .padding(.horizontal, 16)
    }

    private var modelPicker: some View {
        Button { showModelPicker.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "cpu").font(.system(size: 12)).foregroundStyle(Color.readableSecondary)
                Text(verbatim: ModelPickerText.chipTitle(available: available, modelID: chip.modelID))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 8)
            .frame(height: 30)
            .background(Color.primary.opacity(showModelPicker ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 10))
        .disabled(!model.canChooseProviderModel)
        .onChange(of: model.canChooseProviderModel) { if !$0 { showModelPicker = false } }
        .accessibilityLabel("Chip’s local model")
        .accessibilityValue(ModelPickerText.chipTitle(available: available, modelID: chip.modelID))
        .popover(isPresented: $showModelPicker) {
            ModelMenuPopover(model: model, selectedModel: chip.modelID, select: { name in
                guard model.canPickModel else { return }
                chip.modelID = name
                showModelPicker = false
            }, forChip: true, dismiss: { showModelPicker = false })
        }
    }

    @ViewBuilder private var connection: some View {
        if model.isStreaming, let back {
            Button("Your regular chat is still replying · Back to chat", action: back).buttonStyle(.link)
        } else if model.isStreaming {
            Button("Show active chat") { navigate(.chat) }.buttonStyle(.link)
        } else if let page = model.workspaceGeneration {
            Text("\(page.rawValue) is using the local model.").foregroundStyle(Color.readableSecondary)
        } else if model.discoveringModels || model.changingProvider {
            HStack {
                ProgressView().controlSize(.small)
                Text("Finding local models…")
            }
        } else if model.endpoint == nil {
            HStack {
                if AppleOnDevice.available {
                    Button("Use Apple Intelligence") { Task { await model.chooseAppleModel(forChip: true) } }
                        .buttonStyle(ActionStyle(.primary)).disabled(!model.canChooseProviderModel)
                }
                Button("Connect a local model", action: settings).buttonStyle(ActionStyle(AppleOnDevice.available ? .secondary : .primary))
            }
        } else if model.models.isEmpty {
            HStack {
                Text(model.connection.isConnected ? "No local models found." : "Local API unavailable.")
                    .foregroundStyle(Color.readableSecondary)
                Button("Refresh") { Task { await model.refreshConnection() } }
                Button("Settings", action: settings)
            }
        } else if !available {
            Text("Chip’s model is unavailable. Choose another model.")
                .foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
        }
    }

    private func openNotes() {
        guard let provider = chip.notesProvider, !model.isGenerating, !chip.loadFailed else { return }
        notesEditor = ChipNotesDraft(provider: provider, route: model.endpoint?.label ?? "Local model",
                                     text: chip.personalNotes, thread: chip.activeThreadID)
    }

    private var notesStatus: some View {
        HStack(spacing: 8) {
            if chip.personalNotesUsedInReply {
                Label("Personal notes included in this reply", systemImage: "person.text.rectangle")
                    .font(.caption)
            } else {
                Toggle("Include personal notes in next reply",
                       isOn: Binding(get: { chip.includePersonalNotesNextReply },
                                     set: { chip.setPersonalNotesForNextReply($0) }))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .disabled(model.isGenerating)
            }
            Spacer(minLength: 4)
            Button("View notes", action: openNotes).buttonStyle(.link)
                .font(.caption).disabled(model.isGenerating)
        }
        .foregroundStyle(Color.readableSecondary)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 7) {
            Button {
                let raw = NSPasteboard.general.string(forType: .string) ?? ""
                attachmentError = !chip.attach(title: "Pasted text", text: raw)
                focused = true
            } label: {
                Image(systemName: "doc.on.clipboard").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.readableSecondary).frame(width: 31, height: 33)
            }
            .buttonStyle(WorkspaceButtonStyle(radius: 16)).disabled(chip.excerpt != nil)
            .help("Attach copied text for Chip").accessibilityLabel("Attach copied text")
            Button(action: openNotes) {
                Image(systemName: "person.text.rectangle").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(chip.includePersonalNotesNextReply ? Color.chipBlue : Color.readableSecondary)
                    .frame(width: 27, height: 33)
            }
            .buttonStyle(WorkspaceButtonStyle(radius: 16))
            .disabled(chip.notesProvider == nil || model.isGenerating || chip.loadFailed)
            .help("Edit private personal notes for this local route")
            .accessibilityLabel("Personal notes")
            TextField(chip.mode == .chat ? "Message Chip" : chip.mode.question, text: $chip.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 16))
                .lineLimit(1...(compact ? 3 : 5)).focused($focused)
                .onSubmit(send)
                .padding(.vertical, 7)
                .accessibilityHint("Press Return to send")
            Button {
                if model.isChipStreaming { model.stopChip() }
                else { send() }
                focused = true
            } label: {
                Image(systemName: model.isChipStreaming ? "stop.fill" : "arrow.up")
                    .font(.system(size: model.isChipStreaming ? 13 : 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 33, height: 33)
                    .background(model.isChipStreaming || canSend ? Color.chipBlue : Color.secondary.opacity(0.46),
                                in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!model.isChipStreaming && !canSend)
            .accessibilityLabel(model.isChipStreaming ? "Stop Chip" : "Send to Chip")
            .help(model.isChipStreaming ? "Stop generating" : "Send (Return)")
        }
        .padding(.leading, 8).padding(.trailing, 7).padding(.vertical, 7)
        .background {
            let outline = RoundedRectangle(cornerRadius: 23, style: .circular)
            outline.fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.045), radius: 6, y: 2)
                .overlay(outline.strokeBorder(Color.primary.opacity(focused ? 0.24 : 0.14)))
        }
    }

    private func send() {
        guard canSend else { return }
        model.sendToChip()
        focused = true
    }
}

private struct ChipNotesDraft: Identifiable {
    let id = UUID()
    let provider: String
    let route: String
    let text: String
    let thread: UUID
}

private struct ChipPersonalNotesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var chip: ChipConversation
    let draft: ChipNotesDraft
    @State private var text: String
    @State private var includeNext = false
    @State private var error = false

    init(chip: ChipConversation, draft: ChipNotesDraft) {
        self.chip = chip
        self.draft = draft
        _text = State(initialValue: draft.text)
    }

    private var oversized: Bool { text.utf8.count > ChipHistoryArchive.notesLimit }
    private var stale: Bool {
        chip.notesProvider != draft.provider || chip.activeThreadID != draft.thread || chip.loadFailed
            || chip.personalNotes != draft.text || chip.messages.last?.state == .streaming
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Your personal notes", systemImage: "person.text.rectangle")
                .font(.title2.weight(.semibold))
            Text("For " + draft.route)
                .font(.callout).foregroundStyle(Color.readableSecondary)
                .lineLimit(2).truncationMode(.middle)
            Text("Write preferences you want Chip to know, such as your goals, interests, or how you like answers. Only you edit these notes.")
                .font(.callout)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 135, idealHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.secondary.opacity(0.3)))
                .accessibilityLabel("Personal notes text")
            HStack {
                Button("Clear notes") { text = ""; includeNext = false }.buttonStyle(.link)
                    .disabled(text.isEmpty)
                Spacer()
                Text("\(text.utf8.count) / \(ChipHistoryArchive.notesLimit) bytes")
                    .font(.caption).foregroundStyle(oversized ? Color.red : Color.readableSecondary)
            }
            Toggle("Use these exact notes in my next reply", isOn: $includeNext)
                .toggleStyle(.checkbox)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text("Notes stay in this library, separate for each local model route, and are included only when you opt in for a reply on this Mac. A local API's own data handling depends on its configuration. Replies can reflect the notes and appear in normal conversation history or linked-device views. Library backups include saved notes.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if stale || error {
                Label(stale ? "The local route or conversation changed. Close and reopen the editor." : "Couldn’t save these notes. Check the size and local storage.",
                      systemImage: "exclamationmark.triangle").font(.caption)
                    .foregroundStyle(Color.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save notes") {
                    guard chip.savePersonalNotes(text, for: draft.provider) else { error = true; return }
                    chip.setPersonalNotesForNextReply(includeNext)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(oversized || stale)
            }
        }
        .padding(20)
        .frame(width: 374)
    }
}

private struct ChipAvatar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var pointer: CGPoint?
    let size: CGFloat

    var body: some View {
        GeometryReader { portrait in
            let frame = portrait.frame(in: .named("chipPane"))
            let facing = ChipFacing(toward: reduceMotion ? nil : pointer, in: frame)
            ChipFace(facing: facing)
                .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.9), value: facing)
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

private struct ChipWelcome: View {
    @Binding var pointer: CGPoint?
    let mode: ChipConversation.Mode
    let compact: Bool

    var body: some View {
        GeometryReader { geometry in
            let small = compact || geometry.size.height < 260
            let size = max(48, min(small ? 120 : 162, geometry.size.height - 92))
            VStack(spacing: small ? 5 : 9) {
                ChipAvatar(pointer: $pointer, size: size)
                    .shadow(color: Color.brown.opacity(0.16), radius: 10, y: 7)
                    .background {
                        RadialGradient(colors: [Color.orange.opacity(0.16), .clear],
                                       center: .center, startRadius: size / 8, endRadius: size * 0.85)
                            .frame(width: size * 1.75, height: size * 1.75)
                    }
                    .accessibilityHidden(true)
                if geometry.size.height > 112 {
                    Text("Hi, I’m Chip")
                        .font(.system(size: small ? 24 : 32, weight: .semibold, design: .rounded))
                }
                if geometry.size.height > 90 {
                    Text(mode.question)
                        .font(.system(size: small ? 14 : 16)).foregroundStyle(Color.readableSecondary)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ChipPortrait: View {
    // SwiftPM packages this as a standalone PNG, outside an asset catalog.
    static let artwork = Bundle.module.url(forResource: "Chip", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    let size: CGFloat
    var body: some View {
        Group {
            if let image = Self.artwork {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                ChipmunkMark(size: size, monochrome: true)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private extension Color {
    static let chipBlue = Color(red: 0.035, green: 0.41, blue: 0.855)
}

private struct ChipTranscript: View {
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard
    @ObservedObject var model: ChatViewModel
    @ObservedObject var chip: ChipConversation
    let compact: Bool
    @Environment(\.runWorkspaceCommand) private var navigate
    let canRetry: Bool
    let retry: () -> Void
    @State private var follow = ScrollFollowState()

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 15) {
                        if let first = chip.messages.first {
                            Text(first.at.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.readableSecondary)
                        }
                        ForEach(chip.messages) { message in
                            row(message)
                        }
                        Color.clear.frame(height: 1).id("latest")
                    }
                    .padding(.top, 18).frame(maxWidth: 700).padding(.horizontal, compact ? 11 : 24)
                    .frame(maxWidth: .infinity)
                    .background {
                        GeometryReader { content in
                            let frame = content.frame(in: .named("chipTranscript"))
                            Color.clear.onChange(of: frame) { rect in
                                follow.update(contentHeight: rect.height, viewportHeight: viewport.size.height,
                                              offset: -rect.minY)
                            }
                            .onChange(of: frame.height) { _ in
                                if follow.isFollowing { proxy.scrollTo("latest", anchor: .bottom) }
                            }
                        }
                    }
                }
                .coordinateSpace(name: "chipTranscript")
                .onChange(of: viewport.size.height) { _ in
                    if follow.isFollowing { proxy.scrollTo("latest", anchor: .bottom) }
                }
                .onAppear { proxy.scrollTo("latest", anchor: .bottom) }
                .onChange(of: chip.messages.last?.id) { _ in
                    follow.reset()
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
        }
    }

    private func row(_ message: ChatMessage) -> some View {
        let outgoing = message.role == .user
        let latest = message.id == chip.messages.last?.id
        return HStack(alignment: .bottom, spacing: 9) {
            if outgoing { Spacer(minLength: compact ? 28 : 64) }
            else { ChipPortrait(size: compact ? 27 : 37).padding(.bottom, latest && message.state == .complete ? 31 : 0) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 6) {
                if let shared = chip.sharedExcerpt(for: message.id) {
                    ChipExcerptCard(excerpt: shared)
                }
                if !message.content.isEmpty || message.state == .streaming {
                    bubble(message)
                }
                if !outgoing && latest && message.state == .complete {
                    HStack(spacing: 5) {
                        Button { handoff(message.content) } label: { Label("Continue in chat", systemImage: "arrow.up.right") }
                            .disabled(model.isStreaming || model.changingProvider)
                        Button { save(message.content) } label: { Label("Save", systemImage: "square.on.square") }
                            .help("Save to Artifacts")
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
                if message.state == .failed || message.state == .interrupted {
                    HStack(spacing: 8) {
                        Text(latest ? chip.problem ?? "Reply failed" : "Unfinished reply")
                            .foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if latest {
                            Button("Retry", action: retry).buttonStyle(.link).disabled(!canRetry)
                        }
                    }
                    .font(.callout)
                }
            }
            .frame(maxWidth: 500, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: compact ? 14 : 36) }
        }
        .padding(.horizontal, 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(outgoing ? "You" : "Chip")
    }

    private func handoff(_ text: String) {
        guard !model.isStreaming, !model.changingProvider else { return }
        model.appendToChat(ComposerReference.quoted(name: "Chip’s reply", content: text) + "\n\n")
        navigate(.chat)
    }

    private func save(_ text: String) {
        model.artifacts.create(title: Artifact.suggestedTitle(text), body: text, label: "Saved from Chip")
        navigate(.artifact)
    }

    private func bubble(_ message: ChatMessage) -> some View {
        let outgoing = message.role == .user
        return Group {
            if outgoing {
                Text(verbatim: chip.displayText(message)).font(.system(size: reading.pointSize)).lineSpacing(reading.lineSpacing)
                    .foregroundStyle(.white)
            } else if message.content.isEmpty {
                TypingDots()
            } else {
                MarkdownView(content: message.content).equatable()
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 15).padding(.vertical, 9)
        .background(outgoing ? Color.chipBlue : Color.primary.opacity(0.09),
                    in: MessageBubble(outgoing: outgoing))
        .contextMenu {
            if !message.content.isEmpty {
                Button("Copy") { MessageClipboard.copy(message.content) }
                if !outgoing && message.state == .complete {
                    Button("Continue in chat") { handoff(message.content) }.disabled(model.isStreaming)
                    Button("Save to Artifacts") { save(message.content) }
                }
            }
        }
        .help(message.at.formatted(date: .abbreviated, time: .shortened))
    }
}

/// Draw a smooth tail as part of the same outline so translucent bubbles
/// have no seam. Mirror the incoming shape for outgoing messages.
private struct MessageBubble: Shape {
    let outgoing: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let r = min(18, w / 2, h / 2)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: r))
        path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: w, y: 0), radius: r)
        path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: h), radius: r)
        path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: 0, y: h), radius: r)
        path.addLine(to: CGPoint(x: r, y: h))
        path.addQuadCurve(to: CGPoint(x: 7, y: h - 3), control: CGPoint(x: 11, y: h))
        path.addQuadCurve(to: CGPoint(x: -5, y: h), control: CGPoint(x: 3, y: h + 0.5))
        path.addCurve(to: CGPoint(x: 0, y: h - r), control1: CGPoint(x: 0, y: h - 4),
                      control2: CGPoint(x: 0, y: h - 7))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: outgoing ? rect.maxX : rect.minX, y: rect.minY)
            .scaledBy(x: outgoing ? -1 : 1, y: 1))
    }
}

private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { time in
            HStack(spacing: 4) {
                ForEach(0..<3) { index in
                    let phase = time.date.timeIntervalSinceReferenceDate * 5 - Double(index) * 1.3
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                        .opacity(reduceMotion ? 0.8 : 0.65 + 0.35 * sin(phase))
                }
            }
            .frame(height: 19)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chip is typing")
    }
}
