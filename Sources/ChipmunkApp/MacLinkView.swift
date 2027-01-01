import SwiftUI
import ChipmunkCore

struct MacLinkView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var library: ArtifactLibrary
    @ObservedObject var host: MacHost
    @ObservedObject var peer: MacPeer
    let back: () -> Void
    private enum Mode: String, CaseIterable { case share = "Share from here", join = "Join another Mac" }
    @State private var mode = Mode.share
    @State private var label = ""
    @State private var target: MacHost.Target?
    @State private var writable = false
    @State private var allowPause = false
    @State private var code = ""
    @State private var port = ""

    private var choices: [MacHost.Target] {
        let chat: [MacHost.Target] = model.current.map { [.chat($0.id)] } ?? []
        return chat + library.items.map { .artifact($0.id) }
    }

    private func title(_ choice: MacHost.Target) -> String {
        switch choice {
        case .chat: return "Chat · \(model.current?.title ?? "")"
        case .artifact(let id): return "Artifact · " + (library.items.first { $0.id == id }?.displayTitle ?? "")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back)
                Spacer()
                if host.target != nil {
                    Button { mode = .share } label: {
                        Label("Sharing", systemImage: "dot.radiowaves.left.and.right")
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                }
                if peer.connected {
                    Button("Linked Mac") { mode = .join }.buttonStyle(ActionStyle(.secondary, compact: true))
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            if mode == .join, peer.connected {
                LinkedWorkspace(peer: peer)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        SheetHeading(icon: "laptopcomputer", title: "Mac Link",
                                     detail: "Continue one conversation or work on a shared document.")
                        WorkspaceTabs(options: Mode.allCases, selection: $mode, title: { $0.rawValue })
                        if mode == .share && host.target != nil {
                            serving
                        } else {
                            TextField("Name for this Mac", text: $label).workspaceField()
                                .accessibilityLabel("Name shown on the paired Mac")
                            if mode == .share { configureHost } else { join }
                        }
                        Divider()
                        instructions
                    }.frame(maxWidth: 525).padding(.vertical, 22).padding(.horizontal, 26)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear { if peer.connected { mode = .join } }
        .onChange(of: model.current?.id) { _ in target = nil; writable = false }
        .onChange(of: target) { _ in writable = false }
    }

    @ViewBuilder private var configureHost: some View {
        if let first = choices.first {
            let choice = target.flatMap { choices.contains($0) ? $0 : nil } ?? first
            VStack(alignment: .leading, spacing: 11) {
                Text("Only share").font(.headline)
                WorkspaceChoice(label: "Shared item", icon: "doc.on.doc", values: choices,
                                selection: Binding(get: { choice }, set: { target = $0 }), title: title)
                switch choice {
                case .chat:
                    Toggle("Allow messages using \(model.selectedModel.isEmpty ? "a local model" : model.selectedModel)",
                           isOn: $writable).disabled(!model.canUseEndpoint)
                    Text("Paired Macs can see the transcript and new replies. For a writable chat, you can separately offer one edit from Code. Switching chats or local servers ends sharing.")
                        .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                case .artifact:
                    Toggle("Allow edits with version history", isOn: $writable)
                    Text("Paired Macs see the title and current text. Older versions and source files stay here.")
                        .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Also let paired Macs see and pause connected plugins", isOn: $allowPause)
            }
            HStack {
                Spacer()
                Button("Create pairing code") {
                    host.start(model, sharing: choice, name: label, writable: writable, allowPause: allowPause)
                }.buttonStyle(ActionStyle(.primary))
            }
        } else {
            Text("Open a chat or create an artifact first.").foregroundStyle(Color.readableSecondary)
        }
        if let issue = host.issue { Text(issue).foregroundStyle(.orange) }
    }

    @ViewBuilder private var serving: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: host.title).font(.headline).lineLimit(2)
                Text((host.writable ? "Read and write" : "Read only") + (host.allowPause ? " · Can pause plugins" : ""))
                    .foregroundStyle(Color.readableSecondary)
            }
            Spacer()
            Button("Stop sharing") { host.stop() }.buttonStyle(ActionStyle())
        }
        if let port = host.port {
            VStack(alignment: .leading, spacing: 9) {
                Text(verbatim: "Local port \(port)").font(.headline).textSelection(.enabled)
                if let code = host.code {
                    Text(verbatim: code).font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.65).textSelection(.enabled)
                    Text("Private, single use, valid for 5 minutes. Share only with a Mac you trust.")
                        .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    Button("Cancel invitation") { host.cancelInvitation() }.buttonStyle(.link)
                } else if host.devices.count < 4 {
                    Button("Pair another Mac") { host.invite() }.buttonStyle(ActionStyle())
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
        } else { ProgressView().controlSize(.small) }
        ForEach(host.devices) { device in
            HStack {
                Label(device.name, systemImage: "laptopcomputer")
                Text(device.id.uuidString.prefix(6)).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button("Revoke") { host.revoke(device.id) }.buttonStyle(ActionStyle(.secondary, compact: true))
            }
        }
    }

    @ViewBuilder private var join: some View {
        TextField("Local forwarded port", text: $port).workspaceField()
        SecureField("One-time pairing code", text: $code).workspaceField()
        if let error = peer.issue { Text(error.localizedDescription).foregroundStyle(.orange) }
        HStack {
            if peer.working { ProgressView().controlSize(.small) }
            Spacer()
            Button("Pair Mac") {
                guard let number = UInt16(port) else { return }
                let secret = code
                code = ""
                Task { await peer.connect(code: secret, port: number, name: label) }
            }.buttonStyle(ActionStyle(.primary)).disabled(peer.working || UInt16(port) == nil || code.isEmpty)
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Local connection", systemImage: "lock.shield").font(.headline)
            Text("Chipmunk uses 127.0.0.1 only. On another Mac, forward the host’s port through your own secure tunnel and enter the local port. Both apps must stay open. Pairing ends when the host quits.")
            DisclosureGroup("SSH example") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("If SSH is already configured, replace the host and port below. Run on the joining Mac and use port 57430 here.")
                    Text(verbatim: "ssh -N -L 127.0.0.1:57430:127.0.0.1:\(host.port.map(String.init) ?? "PORT") user@host")
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }.padding(.top, 6)
            }
        }.foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct LinkedWorkspace: View {
    @ObservedObject var peer: MacPeer
    @State private var showLatest = false
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let view = peer.view {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: view.title).font(.title3.bold()).lineLimit(1)
                        HStack(spacing: 5) {
                            Circle().fill(peer.online ? Color.green : Color.orange).frame(width: 7, height: 7)
                            Text([view.host, view.model, peer.online ? (view.writable ? "Linked" : "Read only") : "Offline"]
                                .filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                        }.foregroundStyle(Color.readableSecondary)
                    }
                    Spacer()
                    if let plugins = view.plugins, !plugins.isEmpty {
                        Menu {
                            ForEach(plugins) { plugin in
                                Button("Pause \(plugin.name)") { Task { await peer.pause(plugin) } }
                            }
                        } label: { Image(systemName: "puzzlepiece") }
                        .fixedSize().accessibilityLabel("Pause a plugin on the host")
                    }
                    Button { Task { await peer.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(ActionStyle(.secondary, compact: true)).accessibilityLabel("Refresh")
                    Button("Disconnect") {
                        if peer.editing || !peer.draft.isEmpty { confirming = true } else { peer.disconnect() }
                    }.buttonStyle(ActionStyle(.secondary, compact: true))
                }
                if let issue = peer.issue { Text(issue.localizedDescription).foregroundStyle(.orange) }
                LinkedEditNotice(peer: peer)
                Divider()
                if view.kind == .chat { transcript(view) }
                else if view.writable {
                    if peer.conflict {
                        Text("The host saved another version. Copy your draft before loading the current version.")
                            .foregroundStyle(.orange)
                        HStack {
                            Button(showLatest ? "View draft" : "View latest") { showLatest.toggle() }
                            Button("Load latest") { peer.discardDraft(); showLatest = false }
                        }.buttonStyle(ActionStyle(.secondary, compact: true))
                    }
                    if showLatest && peer.conflict { document }
                    else {
                        TextEditor(text: $peer.draft).font(.body).scrollContentBackground(.hidden)
                            .disabled(peer.waiting).accessibilityLabel("Shared artifact text")
                    }
                } else { document }
                if view.writable {
                    HStack {
                        if view.kind == .chat {
                            TextField("Message the host model", text: $peer.draft, axis: .vertical).lineLimit(1...5)
                                .workspaceField().onSubmit { Task { await peer.submit() } }.disabled(peer.waiting)
                        } else {
                            Text(peer.editing ? "Unsaved draft" : "Saved on host").foregroundStyle(.secondary)
                            Spacer()
                        }
                        Button(peer.waiting ? "Retry" : view.kind == .chat ? "Send" : "Save version") {
                            Task { await peer.submit() }
                        }.buttonStyle(ActionStyle(.primary)).disabled(!peer.ready)
                    }
                    if peer.waiting && !peer.working {
                        Text("Confirmation pending. Retry checks the same request.").font(.caption)
                    }
                }
            }
        }.padding(.horizontal, 24).padding(.bottom, 20).frame(maxWidth: 830).frame(maxWidth: .infinity)
        .task {
            while !Task.isCancelled && peer.connected {
                do { try await Task.sleep(nanoseconds: peer.view?.more == true ? 100_000_000 : peer.online ? 1_600_000_000 : 5_000_000_000) }
                catch { return }
                await peer.refresh()
            }
        }
        .confirmationDialog("Discard this draft and disconnect?", isPresented: $confirming) {
            Button("Discard and disconnect", role: .destructive) { peer.disconnect() }
        }
    }

    private var document: some View {
        ScrollView {
            Text(verbatim: peer.document).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func transcript(_ view: MacWire.Snapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(peer.messages) { message in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(message.role == .user ? "You" : "Assistant").font(.headline)
                            Text(verbatim: message.content).textSelection(.enabled)
                            if message.state != .complete { Text(message.state.rawValue).font(.caption).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let text = view.streaming {
                        Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
            }.onAppear { proxy.scrollTo("latest") }
                .onChange(of: peer.messages.count) { _ in proxy.scrollTo("latest") }
        }
    }
}
