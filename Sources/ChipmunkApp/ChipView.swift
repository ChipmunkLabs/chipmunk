import SwiftUI
import ChipmunkCore

struct ChipView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var chip: ChipConversation
    let back: (() -> Void)?
    let settings: () -> Void
    @FocusState private var focused: Bool
    @State private var confirmingClear = false
    @State private var pointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var available: Bool { model.models.contains { $0.name == chip.modelID } }
    private var canSend: Bool { chip.hasDraft && model.canSendToChip }

    var body: some View {
        VStack(spacing: 0) {
            header
            if chip.messages.isEmpty {
                ChipWelcome(pointer: $pointer)
            } else {
                ChipTranscript(chip: chip, canRetry: model.canSendToChip) {
                    model.sendToChip(retry: true)
                }
            }
            VStack(spacing: 12) {
                connection
                composer
                Label("This chat clears when you quit", systemImage: "clock")
                    .font(.system(size: 12)).foregroundStyle(Color.readableSecondary)
            }
            .frame(maxWidth: 700)
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 15)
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
            Text("This removes Chip’s messages and your draft. Your regular chats will stay as they are.")
        }
    }

    private var header: some View {
        // Equal side columns keep Chip on the pane's center line even with
        // the sidebar hidden or a long model name on the right.
        HStack(spacing: 8) {
            HStack {
                if let back { BackToChat(action: back) }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Color.readableSecondary)

            Group {
                if chip.messages.isEmpty {
                    Text("Chip").font(.system(size: 16, weight: .semibold))
                } else {
                    ChipAvatar(pointer: $pointer, size: 68)
                        .shadow(color: .brown.opacity(0.15), radius: 3, y: 2)
                }
            }
            .frame(width: 68, height: 68)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chip").accessibilityAddTraits(.isHeader)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: chip.messages.isEmpty)

            HStack(spacing: 6) {
                if !model.models.isEmpty {
                    modelPicker.frame(maxWidth: 230, alignment: .trailing)
                }
                Menu {
                    Button("Local API Settings…", action: settings)
                    Divider()
                    Button("Clear conversation…", role: .destructive) { confirmingClear = true }
                        .disabled(model.isChipStreaming || (chip.messages.isEmpty && !chip.hasDraft))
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
        Menu {
            Picker("Chip’s model", selection: $chip.modelID) {
                if !available { Text("Unavailable").tag(chip.modelID).disabled(true) }
                ForEach(model.models) { item in Text(verbatim: item.name).tag(item.name) }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: available ? chip.modelID : "Choose a model")
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 9).frame(height: 30)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle(radius: 15))
        .disabled(!model.canPickModel)
        .accessibilityLabel("Chip’s local model").accessibilityValue(chip.modelID)
        .help(available ? "Chip’s local model · \(chip.modelID)" : "Choose an available local model")
    }

    @ViewBuilder private var connection: some View {
        if model.isStreaming, let back {
            Button("Your regular chat is still replying · Back to chat", action: back).buttonStyle(.link)
        } else if model.discoveringModels || model.changingProvider {
            HStack {
                ProgressView().controlSize(.small)
                Text("Finding local models…")
            }
        } else if model.endpoint == nil {
            Button("Connect a local model", action: settings).buttonStyle(.borderedProminent)
        } else if model.models.isEmpty {
            HStack {
                Text(model.connection.isConnected ? "No local models found." : "Local API unavailable.")
                    .foregroundStyle(Color.readableSecondary)
                Button("Refresh") { Task { await model.refreshConnection() } }
                Button("Settings", action: settings)
            }
        } else if !available {
            Text("Chip’s model is unavailable. Choose another model above.")
                .foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message Chip", text: $chip.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 16))
                .lineLimit(1...5).focused($focused)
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
        .padding(.leading, 17).padding(.trailing, 7).padding(.vertical, 7)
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

    var body: some View {
        VStack(spacing: 9) {
            ChipAvatar(pointer: $pointer, size: 162)
            .shadow(color: Color.brown.opacity(0.16), radius: 10, y: 7)
            .background {
                RadialGradient(colors: [Color.orange.opacity(0.16), .clear],
                               center: .center, startRadius: 20, endRadius: 138)
                    .frame(width: 280, height: 280)
            }
            .accessibilityHidden(true)
            Text("Hi, I’m Chip")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
            Text("What’s on your mind?")
                .font(.system(size: 16)).foregroundStyle(Color.readableSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    @ObservedObject var chip: ChipConversation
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
                    .padding(.top, 18).frame(maxWidth: 700).padding(.horizontal, 24)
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
            if outgoing { Spacer(minLength: 64) }
            else { ChipPortrait(size: 37) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 6) {
                if !message.content.isEmpty || message.state == .streaming {
                    bubble(message)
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
            if !outgoing { Spacer(minLength: 36) }
        }
        .padding(.horizontal, 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(outgoing ? "You" : "Chip")
    }

    private func bubble(_ message: ChatMessage) -> some View {
        let outgoing = message.role == .user
        return Group {
            if outgoing {
                Text(verbatim: message.content).font(.system(size: 15)).lineSpacing(3)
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
