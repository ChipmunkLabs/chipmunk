import AppKit
import ChipmunkCore
import SwiftUI

/// Finder owns connections. Keep only the host and mount path, never the
/// full remount URL (it can contain user information).
struct ConnectedShare: Identifiable, Equatable {
    let host: String
    let root: URL
    var id: String { host + ":" + root.path }
    var label: String { "\(host) · \(root.lastPathComponent)" }

    static func connectionURL(_ address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"),
              let parts = URLComponents(string: text.contains("://") ? text : "smb://" + text),
              parts.scheme?.lowercased() == "smb", let host = parts.host,
              !host.isEmpty, host.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil, parts.query == nil, !parts.path.contains(where: \.isNewline),
              !parts.path.split(separator: "/").contains("..") else { return nil }
        return parts.url
    }

    static func mounted() -> [Self] {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeURLForRemountingKey]
        let roots = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes
        ) ?? []
        return roots.compactMap { root -> Self? in
            guard let info = try? root.resourceValues(forKeys: keys), info.volumeIsLocal == false,
                  let host = info.volumeURLForRemounting?.host, !host.isEmpty else { return nil }
            return Self(host: host, root: root.resolvingSymlinksInPath())
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    func contains(_ url: URL) -> Bool {
        url.isFileURL && url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            .starts(with: root.standardizedFileURL.pathComponents)
    }

    func folder(at url: URL) -> ProjectFolder? {
        let path = url.resolvingSymlinksInPath()
        guard contains(path), let values = try? path.resourceValues(forKeys: [.isDirectoryKey, .volumeURLKey]),
              values.isDirectory == true, values.volume?.resolvingSymlinksInPath().path == root.path
        else { return nil }
        return .remote(host: host, path: path.path)
    }
}

struct FolderSelection {
    var remote = false
    var folder: ProjectFolder?
    var deviceID: String?
    var shares: [ConnectedShare] = []

    init(_ folder: ProjectFolder? = nil) {
        self.folder = folder
        if case .remote = folder { remote = true }
    }

    var device: ConnectedShare? { shares.first { $0.id == deviceID } }

    var valid: Bool {
        if !remote { return true }
        guard case .remote(let host, let path) = folder, let device else { return false }
        return host == device.host && device.contains(URL(fileURLWithPath: path))
    }

    mutating func refresh(_ devices: [ConnectedShare]) {
        shares = devices
        if case .remote(let host, let path) = folder {
            deviceID = shares.first { $0.host == host && $0.contains(URL(fileURLWithPath: path)) }?.id
        } else if device == nil {
            deviceID = nil
        }
    }
}

struct FolderPicker: View {
    @Binding var selection: FolderSelection
    @State private var server = ""
    @State private var issue: String?
    @State private var connecting = false
    private var notifications: NotificationCenter { NSWorkspace.shared.notificationCenter }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Location", selection: Binding(
                get: { selection.remote },
                set: { remote in
                    guard remote != selection.remote else { return }
                    selection = FolderSelection()
                    selection.remote = remote
                    issue = nil
                    if remote { refresh() }
                }
            )) {
                Label("Local", systemImage: "desktopcomputer").tag(false)
                Label("Remote", systemImage: "server.rack").tag(true)
            }.pickerStyle(.segmented).labelsHidden()

            if selection.remote { remoteControls }
            if !selection.remote || selection.device != nil {
                HStack {
                    Button(selection.folder == nil ? "Choose folder…" : "Change folder…") { chooseFolder() }
                    if let folder = selection.folder {
                        Text(folder.label).lineLimit(1).truncationMode(.middle).help(folder.label)
                        if !selection.remote {
                            Spacer()
                            Button { selection.folder = nil; issue = nil } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.plain).accessibilityLabel("Unlink folder")
                        }
                    } else {
                        Text(selection.remote ? "Required" : "Optional").foregroundStyle(.secondary)
                    }
                }
            }
            if let issue { Text(issue).foregroundStyle(.red).font(.callout) }
            if !selection.remote && selection.folder == nil {
                Text("Without a linked folder, chats stay in Chipmunk’s session folder.")
                Text((SessionStore.defaultDirectory.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
            } else if selection.folder != nil {
                Text("Chat history stays on this Mac. Project files aren’t sent to the model.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { refresh() }
        .onChange(of: selection.remote) { _ in refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(notifications.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var remoteControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !selection.shares.isEmpty {
                Picker("Device", selection: Binding<String?>(
                    get: { selection.deviceID },
                    set: { id in
                        guard id != selection.deviceID else { return }
                        selection.deviceID = id
                        selection.folder = nil
                        issue = nil
                    }
                )) {
                    Text("Choose a connected device").tag(nil as String?)
                    ForEach(selection.shares) { device in Text(device.label).tag(Optional(device.id)) }
                }
            } else {
                Text("Connect to a device in Finder, then choose a shared folder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if selection.folder != nil && selection.device == nil {
                Text("This device is offline. Reconnect to use its folder.").font(.callout)
            }
            if selection.shares.isEmpty || connecting {
                HStack {
                    TextField("smb://device.local/share", text: $server)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("SMB server")
                    Button("Connect") {
                        guard let url = ConnectedShare.connectionURL(server) else { return }
                        issue = NSWorkspace.shared.open(url) ? nil : "Finder couldn’t open this server."
                    }
                    .disabled(ConnectedShare.connectionURL(server) == nil)
                }
                Text("Sign in through Finder. Leave credentials out of the address.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Connect another device…") { connecting = true }.buttonStyle(.link)
            }
        }
    }

    private func refresh() {
        guard selection.remote else { return }
        let devices = ConnectedShare.mounted()
        if devices.count > selection.shares.count { connecting = false; server = "" }
        selection.refresh(devices)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = selection.device?.root
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        issue = nil
        if selection.remote {
            refresh()
            guard let folder = selection.device?.folder(at: url) else {
                issue = "Choose a folder on the selected device."
                return
            }
            selection.folder = folder
        } else {
            guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true else {
                issue = "Choose a folder on this Mac, or switch to Remote."
                return
            }
            selection.folder = .local(path: url.path)
        }
    }
}

struct LocationEditor: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection = FolderSelection()

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Folder location", systemImage: "folder").font(.title3.weight(.semibold))
            if let project = model.projects.project(for: model.current?.id) {
                Text("Applies to all chats in \(project.name).").foregroundStyle(.secondary)
            }
            FolderPicker(selection: $selection)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let chat = model.current {
                        model.projects.assign(selection.folder, toChat: chat.id)
                    } else if let folder = selection.folder {
                        Task { await model.newSession(folder: folder) }
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!selection.valid || model.isStreaming)
            }
        }
        .padding(22).frame(width: 445)
        .onAppear { selection = FolderSelection(model.projects.folder(for: model.current?.id)) }
    }
}
