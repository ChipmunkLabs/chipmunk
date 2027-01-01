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
              !parts.path.utf8.contains(0),
              !ProjectFolderScope.rawPathParts(parts.path).contains(where: { $0 == ".." || $0 == "." }) else { return nil }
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
        url.isFileURL && RawExternalPath.exactContains(url.resolvingSymlinksInPath().standardizedFileURL.path,
                                                       root: root.standardizedFileURL.path)
    }

    func folder(at url: URL) -> ProjectFolder? {
        let path = url.resolvingSymlinksInPath()
        guard contains(path), let values = try? path.resourceValues(forKeys: [.isDirectoryKey, .volumeURLKey]),
              values.isDirectory == true, CodingExactPath.same(values.volume?.resolvingSymlinksInPath().path, root.path)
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

    var device: ConnectedShare? { shares.first { CodingExactPath.same($0.id, deviceID) } }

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

/// Storage is independent of the optional project link. Never point a
/// temporary or restored library at the personal default directory.
struct ChatStorageNotice: Equatable {
    let message: String
    let help: String

    @MainActor init(_ library: LibraryLocations?) {
        if library?.isTemporary == true {
            message = "This chat history is removed on normal quit. Changes in project folders stay on disk."
            help = "Temporary library on this Mac"
        } else {
            message = "Chat history is stored in the active library on this Mac."
            let sessions = library?.directory.appendingPathComponent("sessions") ?? SessionStore.defaultDirectory
            help = (sessions.path as NSString).abbreviatingWithTildeInPath
        }
    }
}

struct FolderPicker: View {
    @Binding var selection: FolderSelection
    let storage: ChatStorageNotice
    @State private var server = ""
    @State private var issue: String?
    @State private var connecting = false
    private var notifications: NotificationCenter { NSWorkspace.shared.notificationCenter }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Location").font(.callout.weight(.medium))
                Spacer()
                CompactWorkspaceTabs(label: "Folder location", options: [false, true], selection: Binding(
                    get: { selection.remote },
                    set: { remote in
                        guard remote != selection.remote else { return }
                        selection = FolderSelection()
                        selection.remote = remote
                        issue = nil
                        connecting = false
                        if remote { refresh() }
                    }
                ), title: { $0 ? "Remote" : "This Mac" }, symbol: { $0 ? "server.rack" : "laptopcomputer" })
                .frame(width: 243)
            }
            if selection.remote { remoteControls }
            if !selection.remote || selection.device != nil {
                HStack(spacing: 4) {
                    Button(action: chooseFolder) {
                        HStack(spacing: 11) {
                            Image(systemName: selection.folder == nil ? "folder.badge.plus" : "folder.fill")
                                .font(.system(size: 17)).foregroundStyle(Color.warmAccent).frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(selection.folder == nil ? "Choose a folder" : "Linked folder").fontWeight(.medium)
                                Text(selection.folder?.label ?? (selection.remote ? "Required for remote projects" : "Optional"))
                                    .foregroundStyle(Color.readableSecondary).font(.callout)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }.padding(.horizontal, 13).frame(height: 59)
                    }
                    .buttonStyle(WorkspaceButtonStyle(radius: 12))
                    .help(selection.folder?.label ?? "Choose a folder")
                    if selection.folder != nil && !selection.remote {
                        Button { selection.folder = nil; issue = nil } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 29, height: 30)
                        }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Unlink folder").padding(.trailing, 8)
                    }
                }
                .background(Color.primary.opacity(0.026), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.13)).allowsHitTesting(false))
            }
            if let issue { Text(issue).foregroundStyle(.orange).font(.callout) }
            HStack(spacing: 7) {
                Image(systemName: "lock").font(.caption)
                Text(storage.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.readableSecondary)
            .help(storage.help)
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
                        .workspaceField().accessibilityLabel("SMB server")
                    Button("Connect") {
                        guard let url = ConnectedShare.connectionURL(server) else { return }
                        issue = NSWorkspace.shared.open(url) ? nil : "Finder couldn’t open this server."
                    }
                    .buttonStyle(ActionStyle()).disabled(ConnectedShare.connectionURL(server) == nil)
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
            SheetHeading(icon: "folder", title: "Folder location")
            if let project = model.projects.project(for: model.current?.id) {
                Text("Applies to all chats in \(project.name).").foregroundStyle(.secondary)
            }
            FolderPicker(selection: $selection, storage: ChatStorageNotice(model.libraries))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Apply") {
                    if let chat = model.current {
                        model.projects.assign(selection.folder, toChat: chat.id)
                    } else if let folder = selection.folder {
                        Task { await model.newSession(folder: folder) }
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary)).disabled(!selection.valid || model.isStreaming)
            }
        }
        .padding(26).frame(width: 478)
        .onAppear { selection = FolderSelection(model.projects.folder(for: model.current?.id)) }
    }
}
