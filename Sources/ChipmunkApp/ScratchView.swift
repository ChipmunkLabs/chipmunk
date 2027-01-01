import SwiftUI

struct ScratchView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var pad: ScratchPad
    @ObservedObject var audio: ScratchAudio
    let back: () -> Void
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var windowID = 0
    @State private var focused = false
    @State private var confirmClear = false
    @State private var pressing = false
    @State private var voiceInfo = false
    private var window: Int {
        guard let key = NSApp.keyWindow, key.windowNumber == windowID, key.attachedSheet == nil, NSApp.isActive else { return 0 }
        return windowID
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back)
                Spacer()
                if pad.listening || pad.planning || pad.preview != nil {
                    Button("Stop") { pad.stop("Stopped") }.buttonStyle(ActionStyle(.danger, compact: true))
                        .keyboardShortcut(".", modifiers: .command)
                }
                Button("Save as artifact") {
                    let title = Artifact.suggestedTitle(pad.document)
                    if model.artifacts.create(title: title, body: pad.document, label: "From Scratchpad") != nil {
                        navigate(.artifact)
                    }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(pad.document.isEmpty || pad.grant != nil || pad.document.utf8.count > ArtifactLibrary.sizeLimit)
                Menu {
                    Button("Clear scratchpad…") { confirmClear = true }.disabled(pad.document.isEmpty)
                    if audio.enabled { Button("Disable voice") { pad.stop(); audio.reset() } }
                    if !pad.recent.isEmpty {
                        Divider()
                        Text("This session")
                        ForEach(Array(pad.recent.enumerated()), id: \.offset) { _, event in Text(event) }
                    }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 26, height: 26) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().accessibilityLabel("Scratchpad options")
            }.padding(.horizontal, 16).padding(.vertical, 11)
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Scratchpad").font(.system(size: 26, weight: .semibold, design: .rounded))
                        Text("Private to this Mac · Clears when you quit").foregroundStyle(Color.readableSecondary)
                    }
                    Spacer()
                    if pad.canUndo {
                        Button { pad.undo(window: window) } label: { Label("Undo edit", systemImage: "arrow.uturn.backward") }
                            .buttonStyle(ActionStyle(compact: true))
                    }
                }
                if let change = pad.preview {
                    VStack(spacing: 10) {
                        DiffViewer(files: change.patch.files)
                        HStack {
                            Text("Selected text only").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Discard") { pad.stop() }.buttonStyle(ActionStyle())
                            Button("Apply edit") { pad.apply(change.id, window: window) }
                                .buttonStyle(ActionStyle(.primary))
                        }
                    }
                } else {
                    editor
                    controls
                }
                if !pad.status.isEmpty || audio.issue != nil {
                    Text(audio.issue ?? pad.status).font(.callout)
                        .foregroundStyle(pad.isError || audio.issue != nil ? Color.orange : Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 18).frame(maxWidth: 805)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ScratchWindow(number: $windowID))
        .onChange(of: pad.focusRequest) { _ in focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if let value = event.object as? NSWindow, value.windowNumber == windowID { leave() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in leave() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in leave() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in leave() }
        .onDisappear { leave() }
        .confirmationDialog("Clear this temporary document?", isPresented: $confirmClear) {
            Button("Clear scratchpad", role: .destructive) { pad.reset() }
        }
        .confirmationDialog("Enable on-device voice?", isPresented: $voiceInfo, titleVisibility: .visible) {
            Button("Enable voice") { Task { await audio.authorize() } }
        } message: {
            Text("macOS will ask for microphone and speech recognition access. Hold to talk records one command for up to 20 seconds. Review the transcript before previewing.")
        }
    }

    private func leave() {
        pressing = false
        pad.focusLost(window: windowID)
    }

    private var editor: some View {
        VStack(spacing: 8) {
            ComposerField(text: $pad.document, selection: $pad.selection, focused: $focused,
                          fontSize: 16, lines: 6...500, label: "Scratchpad document",
                          onKey: { _ in false })
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    if pad.document.isEmpty {
                        Text("Type or paste a few lines, then select what to change.")
                            .font(.system(size: 16)).foregroundStyle(Color.readablePlaceholder).allowsHitTesting(false)
                    }
                }
            Divider()
            HStack {
                Text(pad.selectedText.map { "\($0.count) selected" } ?? "Select text to edit")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                ForEach(["Checklist", "Number lines", "Sort lines"], id: \.self) { command in
                    Button(command) {
                        pad.route = .builtin
                        pad.instruction = command
                        pad.propose(window: window, model: model)
                    }.buttonStyle(ActionStyle(.quiet, compact: true))
                        .disabled(pad.selectedText == nil || pad.grant != nil)
                }
            }
        }.padding(14).frame(maxHeight: .infinity)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.primary.opacity(0.1)))
    }

    @ViewBuilder private var controls: some View {
        HStack {
            CompactWorkspaceTabs(label: "Scratchpad mode", options: ScratchPad.Route.allCases, selection: $pad.route, title: { $0.rawValue })
                .frame(maxWidth: 225).disabled(pad.grant != nil)
            Spacer()
            if let _ = pad.grant, pad.planning {
                ProgressView().controlSize(.small)
                Text("Preparing edit…").font(.callout)
            } else if audio.authorizing {
                ProgressView().controlSize(.small)
            } else if !audio.enabled {
                Button { voiceInfo = true } label: { Label("Enable voice…", systemImage: "mic") }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
            } else {
                holdToSpeak
            }
        }
        HStack {
            TextField("Describe an edit or dictate a command", text: $pad.instruction, axis: .vertical)
                .lineLimit(1...3).workspaceField().disabled(pad.grant != nil)
                .onSubmit { if pad.grant == nil { pad.propose(window: window, model: model) } }
            Button("Preview") { pad.propose(window: window, model: model) }
                .buttonStyle(ActionStyle(.primary))
                .disabled(pad.instruction.isEmpty || pad.selectedText == nil || pad.grant != nil)
        }
        if pad.route == .local {
            Text("Preview sends only the command and selection to \(model.selectedModel.isEmpty ? "your local model" : model.selectedModel).")
                .font(.callout).foregroundStyle(Color.readableSecondary)
        } else {
            Text("Built-in edits stay in Scratchpad. Press ⌘. to stop.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
        }
    }

    private var holdToSpeak: some View {
        Label(audio.recording ? "Listening · Release to stop" : pad.listening ? "Transcribing…" : "Hold to talk",
              systemImage: audio.recording ? "waveform" : "mic.fill")
            .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 31)
            .foregroundStyle(audio.recording ? Color.red : Color.primary)
            .background((audio.recording ? Color.red : Color.primary).opacity(0.08), in: Capsule())
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                guard !pressing else { return }
                pressing = true
                pad.listen(window: window)
            }.onEnded { _ in
                pressing = false
                audio.release()
            })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if audio.recording { audio.release() } else { pad.listen(window: window) } }
    }
}

private struct ScratchWindow: NSViewRepresentable {
    @Binding var number: Int
    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        view.changed = { value in
            DispatchQueue.main.async { number = value }
        }
        return view
    }
    func updateNSView(_ nsView: Marker, context: Context) {}
    final class Marker: NSView {
        var changed: ((Int) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); changed?(window?.windowNumber ?? 0) }
    }
}
