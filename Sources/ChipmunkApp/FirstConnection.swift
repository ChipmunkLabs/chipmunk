import ChipmunkCore
import Darwin
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A fresh profile may open directly with the built-in local model. Once a
/// profile has made a choice (including no provider), never guess a new route.
enum FirstLaunchPolicy {
    static let evaluatedKey = "firstLocalProviderChoice.v1"

    static func initialEndpoint(saved: LocalAPIEndpoint?, alreadyEvaluated: Bool,
                                hasPriorConfiguration: Bool, freshLibrary: Bool,
                                available: Bool) -> LocalAPIEndpoint? {
        if let saved { return saved }
        guard !alreadyEvaluated, !hasPriorConfiguration, freshLibrary, available else { return nil }
        return .onDevice
    }

    static func initialEndpoint(preferences: UserDefaults, saved: LocalAPIEndpoint?,
                                hasPriorConfiguration: Bool, freshLibrary: Bool,
                                available: Bool) -> LocalAPIEndpoint? {
        let endpoint = initialEndpoint(saved: saved,
                                       alreadyEvaluated: preferences.object(forKey: evaluatedKey) != nil,
                                       hasPriorConfiguration: hasPriorConfiguration,
                                       freshLibrary: freshLibrary, available: available)
        preferences.set(true, forKey: evaluatedKey)
        return endpoint
    }

    static func initialEndpoint(preferences: UserDefaults?, libraryDirectory: URL?,
                                configured: LocalAPIEndpoint?, hasSavedCredential: Bool,
                                hasSuspendedProvider: Bool, appleAvailable: Bool,
                                autoLoad: Bool) -> LocalAPIEndpoint? {
        guard autoLoad, let preferences, let libraryDirectory else { return configured }
        return initialEndpoint(preferences: preferences, saved: configured,
                               hasPriorConfiguration: hasSavedCredential || hasSuspendedProvider,
                               freshLibrary: freshLibrary(libraryDirectory), available: appleAvailable)
    }

    /// Inspect only app-owned entry names. Empty folders/leases made during
    /// launch are not user data. Unreadable or redirected roots are never
    /// assumed fresh. No project folder, Keychain or provider is opened.
    static func freshLibrary(_ root: URL) -> Bool {
        // Only compiled app-owned lock filenames are metadata. Unknown
        // zero-byte files, nonempty/linked locks and uncertain archive
        // siblings remain evidence of previous state.
        let workspaceLocks: Set<String> = [
            ".schedule.json.lock", ".schedule-notifications.json.lock", ".coding-missions.json.lock",
            ".device-operations.json.lock", ".custom-mcp.json.lock", ".custom-mcp-audit.json.lock",
            ".provider-write-audit.json.lock", ".usage.json.lock", ".batch-recovery.json.lock", ".creation-recovery.json.lock",
            ".git-index-recovery.json.lock", ".code-subagents.json.lock", ".artifacts.json.lock",
            ".activity.json.lock", ".coding-workflows.json.lock", ".chats.json.lock",
            ".chip-history.json.lock", ".personal-desktop-pets.json.lock"
        ]
        let knownDirectories: [String: Set<String>] = [
            "sessions": [], "MiniChips": [".team.json.lock"], "Workspace": workspaceLocks, "Libraries": []
        ]
        func sameDirectory(_ before: stat, _ after: stat) -> Bool {
            before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
                before.st_mode == after.st_mode && before.st_uid == after.st_uid &&
                before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec &&
                before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        }
        func names(_ fd: Int32) -> [String]? {
            let duplicate = dup(fd)
            guard duplicate >= 0 else { return nil }
            guard let list = fdopendir(duplicate) else { close(duplicate); return nil }
            defer { closedir(list) }
            var result: [String] = [], seen = 0
            while true {
                errno = 0
                guard let entry = readdir(list) else { return errno == 0 ? result : nil }
                seen += 1
                guard seen <= 256 else { return nil }
                let count = Int(entry.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: entry.pointee.d_name, { bytes -> String? in
                    let raw = bytes.prefix(count), value = String(decoding: raw, as: UTF8.self)
                    return value.utf8.elementsEqual(raw) ? value : nil
                }) else { return nil }
                if name != "." && name != ".." { result.append(name) }
            }
        }
        func emptyOwnedLock(_ fd: Int32, _ name: String) -> Bool {
            var info = stat()
            return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
                info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid() && info.st_size == 0
        }
        do {
            let path = try WorkspaceArchiveFilesystem.path(root)
            guard let directory = try WorkspaceArchiveDirectory.openPath(path, create: false) else { return false }
            var before = stat(), after = stat()
            guard fstat(directory.fd, &before) == 0, let entries = names(directory.fd) else { return false }
            for name in entries {
                if name == ".library.lock" {
                    guard emptyOwnedLock(directory.fd, name) else { return false }
                    continue
                }
                guard let allowed = knownDirectories[name] else { return false }
                let child = openat(directory.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { return false }
                defer { close(child) }
                var original = stat(), current = stat(), named = stat()
                guard fstat(child, &original) == 0, original.st_mode & S_IFMT == S_IFDIR,
                      original.st_uid == geteuid(), original.st_dev == before.st_dev,
                      let members = names(child),
                      members.allSatisfy({ allowed.contains($0) && emptyOwnedLock(child, $0) }),
                      fstat(child, &current) == 0, sameDirectory(original, current),
                      fstatat(directory.fd, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                      sameDirectory(original, named) else { return false }
            }
            try directory.ensureNamed()
            guard fstat(directory.fd, &after) == 0, sameDirectory(before, after) else { return false }
            return true
        } catch { return false }
    }
}

enum FirstConnectionAvailability: Equatable {
    case ready, needsOS, needsDevice, needsEnablement, needsAssets, unavailable

    static var current: Self {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return .needsDevice
                case .appleIntelligenceNotEnabled: return .needsEnablement
                case .modelNotReady: return .needsAssets
                @unknown default: return .unavailable
                }
            @unknown default: return .unavailable
            }
        }
        #endif
        if #available(macOS 26.0, *) { return .unavailable }
        return .needsOS
    }

    var explanation: String {
        switch self {
        case .ready: return "Apple’s built-in model runs on this Mac with no per-request charge. No server, API key or paid cloud route. Context and device limits still apply."
        case .needsOS: return "Apple’s on-device model requires macOS 26 or later. A running local server can still provide chat."
        case .needsDevice: return "This Mac is not eligible for Apple’s on-device model. Use a supported local server instead."
        case .needsEnablement: return "Enable Apple Intelligence in System Settings to use its local model, or choose a local server."
        case .needsAssets: return "Apple’s language model isn’t ready yet. Check Apple Intelligence in System Settings or use a local server."
        case .unavailable: return AppleOnDevice.Issue.unavailable.localizedDescription
        }
    }
}

/// A real connection is required for AI generation. The prominent action
/// reflects the currently configured route; it never silently switches it.
struct ConnectionGuide: Equatable {
    enum Choice: Equatable { case apple, retryServer, localSettings }
    let primary: Choice
    let heading: String
    let detail: String
    let button: String

    init(endpoint: LocalAPIEndpoint?, availability: FirstConnectionAvailability, credentialIssue: Bool) {
        if let endpoint, !endpoint.isOnDevice {
            if credentialIssue {
                primary = .localSettings
                heading = "Your local API needs attention"
                detail = "Review the existing server address or API key in Settings. No other provider will be substituted."
                button = "Review settings"
            } else {
                primary = .retryServer
                heading = "Reconnect your local server"
                detail = "Start the server you configured, then retry the connection."
                button = "Retry connection"
            }
        } else if availability == .ready {
            primary = .apple
            heading = "Apple Intelligence"
            detail = "Available on this Mac. Runs locally, without a server, API key or per-request charge."
            button = endpoint?.isOnDevice == true ? "Reconnect Apple" : "Use Apple Intelligence"
        } else {
            primary = .localSettings
            heading = "Connect a local model"
            detail = "Use an OpenAI-compatible server you already run, such as oMLX, Ollama or LM Studio."
            button = "Local server settings"
        }
    }
}

struct FirstConnection: View {
    @ObservedObject var model: ChatViewModel
    let setup: () -> Void
    let join: () -> Void
    private let availabilityOverride: FirstConnectionAvailability?
    @State private var availability: FirstConnectionAvailability
    @State private var more = false
    @State private var findingServers = false

    init(model: ChatViewModel, setup: @escaping () -> Void, join: @escaping () -> Void,
         availabilityOverride: FirstConnectionAvailability? = nil) {
        self.model = model
        self.setup = setup
        self.join = join
        self.availabilityOverride = availabilityOverride
        _availability = State(initialValue: availabilityOverride ?? .current)
    }

    private var guide: ConnectionGuide {
        ConnectionGuide(endpoint: model.endpoint, availability: availability, credentialIssue: model.credentialIssue != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "cpu")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color.warmAccent)
                    .frame(width: 39, height: 39)
                    .background(Color.warmAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set up your AI model").font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Choose where replies run. No paid cloud account required.")
                        .font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            primaryCard
            if guide.primary != .apple {
                Button { findingServers = true } label: {
                    Label("Find running local servers…", systemImage: "server.rack")
                }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!model.canChooseProviderModel)
                    .accessibilityIdentifier("first-connection-discover")
            }
            if availability != .ready {
                appleStatus
            } else if guide.primary != .apple {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Apple Intelligence is also available locally.")
                        .font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Switch to Apple") { perform(.apple) }
                        .buttonStyle(.link).font(.system(size: 13, weight: .medium))
                        .disabled(!model.canChooseProviderModel)
                }
            }
            DisclosureGroup("More connection options", isExpanded: $more) {
                VStack(alignment: .leading, spacing: 9) {
                    alternateRow(icon: "server.rack", title: "Local server", detail: "Use a running local server or enter its address.") {
                        Menu("Choose server") {
                            if model.endpoint == nil && model.savedLocalEndpoint == nil {
                                ForEach(LocalServerPreset.allCases, id: \.self) { preset in
                                    Button("Connect to \(preset.rawValue)") {
                                        guard model.endpoint == nil, model.canChooseProviderModel,
                                              let endpoint = LocalAPIEndpoint(preset.address) else { return }
                                        Task { await model.applyEndpoint(endpoint) }
                                    }
                                }
                                Divider()
                            }
                            Button("Local API settings…", action: setup)
                        }
                        .menuStyle(.button).buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(!model.canChooseProviderModel)
                        .help("Connect to an existing server. Chipmunk does not install a server or download a model.")
                    }
                    alternateRow(icon: "laptopcomputer", title: "Link another Mac", detail: "Pair explicitly to access that Mac's workspace.") {
                        Button("Pair device", action: join).buttonStyle(ActionStyle(.secondary, compact: true))
                    }
                }.padding(.top, 7)
            }
            .font(.system(size: 13, weight: .medium))
            Divider()
            Label("Saved chats, artifact editing and project inspection work without AI.", systemImage: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: 580, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color.primary.opacity(0.12)))
        .disabled(model.changingProvider || model.resetting || model.discoveringModels)
        .sheet(isPresented: $findingServers) {
            LocalServerDiscoveryView(selectionLabel: { row in
                row.state.ready && model.endpoint == nil && model.savedLocalEndpoint == nil ? "Connect" : "Copy address & settings"
            }, select: { row in
                if row.state.ready, model.endpoint == nil, model.savedLocalEndpoint == nil,
                   model.canChooseProviderModel, let endpoint = LocalAPIEndpoint(row.address) {
                    Task {
                        guard model.endpoint == nil, model.savedLocalEndpoint == nil, model.canChooseProviderModel else { return }
                        await model.applyEndpoint(endpoint)
                    }
                } else {
                    _ = MessageClipboard.copy(row.address); setup()
                }
            })
        }
        .onAppear { updateAvailability() }
        .onChange(of: model.connection.isConnected) { _ in updateAvailability() }
    }

    private var primaryCard: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                recommendation.frame(width: 260, alignment: .leading)
                Spacer(minLength: 0)
                primaryButton.fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                recommendation
                primaryButton.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(Color.warmAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.warmAccent.opacity(0.24)))
    }

    private var recommendation: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(guide.heading, systemImage: guide.primary == .apple ? "apple.logo" : "server.rack")
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(guide.detail).font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var primaryButton: some View {
        Button(guide.button) { perform(guide.primary) }
            .buttonStyle(ActionStyle(.primary))
            .disabled(!model.canChooseProviderModel)
            .accessibilityIdentifier("first-connection-primary")
    }

    private var appleStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Label("Apple Intelligence unavailable", systemImage: "exclamationmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if availability != .needsOS && availability != .needsDevice {
                    Button("Recheck") { updateAvailability() }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
                    .disabled(!model.canChooseProviderModel)
                    .help("Check local availability without installing or enabling anything")
                }
            }
            Text(availability.explanation).font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func alternateRow<Control: View>(icon: String, title: String, detail: String,
                                             @ViewBuilder control: () -> Control) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                alternateCopy(icon: icon, title: title, detail: detail).frame(minWidth: 180)
                Spacer(minLength: 0)
                control().fixedSize()
            }
            VStack(alignment: .leading, spacing: 7) {
                alternateCopy(icon: icon, title: title, detail: detail)
                control()
            }
        }
    }

    private func alternateCopy(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func updateAvailability() { availability = availabilityOverride ?? .current }

    private func perform(_ choice: ConnectionGuide.Choice) {
        guard model.canChooseProviderModel else { return }
        switch choice {
        case .apple: Task { await model.chooseAppleModel(forChip: false) }
        case .retryServer: Task { await model.refreshConnection() }
        case .localSettings: setup()
        }
    }
}

struct LocalSetupSheet: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SheetHeading(icon: "cpu", title: "Run on this Mac")
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 25, height: 25) }
                    .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }
            Text("The built-in Apple route works on supported Macs. Local server presets connect to an existing server; they never install software or download a model.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            LocalAPISettings(model: model)
        }
        .padding(.horizontal, 22).padding(.top, 19).frame(width: 495)
        .onChange(of: model.discoveringModels) { checking in
            if !checking && !model.models.isEmpty { dismiss() }
        }
    }
}

/// A nonblocking snapshot of known readiness. This is not a service probe,
/// install check, credential unlock, permission grant or folder scan.
struct WorkspaceReadiness: Equatable {
    enum ModelState: Equatable {
        case localReady, serverSelected, checking, needsModel, unavailable, credentialBlocked

        var title: String {
            switch self {
            case .localReady: return "Apple Intelligence ready"
            case .serverSelected: return "Local model selected"
            case .checking: return "Checking local model"
            case .needsModel: return "Choose an AI model"
            case .unavailable: return "Model unavailable"
            case .credentialBlocked: return "Local API needs attention"
            }
        }

        var ready: Bool { self == .localReady || self == .serverSelected }
    }

    let model: ModelState
    let workspaceNeedsAttention: Bool

    init(endpoint: LocalAPIEndpoint?, connected: Bool, selectedModelAvailable: Bool,
         checking: Bool, credentialIssue: Bool, appleAvailable: Bool, workspaceNeedsAttention: Bool) {
        if credentialIssue { model = .credentialBlocked }
        else if checking { model = .checking }
        else if let endpoint {
            if endpoint.isOnDevice && !appleAvailable { model = .unavailable }
            else if !connected { model = .unavailable }
            else if !selectedModelAvailable { model = .needsModel }
            else { model = endpoint.isOnDevice ? .localReady : .serverSelected }
        } else { model = .needsModel }
        self.workspaceNeedsAttention = workspaceNeedsAttention
    }

    var headline: String {
        if workspaceNeedsAttention { return "Workspace setup and recovery" }
        return model.ready ? "Ready on this Mac" : "Workspace tools and setup"
    }
}

struct WorkspaceReadinessView: View {
    @ObservedObject var model: ChatViewModel
    let setup: () -> Void
    let open: (WorkspacePage) -> Void
    @State private var expanded = false

    private var state: WorkspaceReadiness {
        WorkspaceReadiness(endpoint: model.endpoint, connected: model.connection.isConnected,
                           selectedModelAvailable: model.selectedModelInfo != nil,
                           checking: model.discoveringModels || model.changingProvider,
                           credentialIssue: model.credentialIssue != nil,
                           appleAvailable: AppleOnDevice.available,
                           workspaceNeedsAttention: model.history.issue != nil || model.artifacts.loadFailed ||
                               model.schedule.loadFailed || model.miniChips.loadFailed || model.chip.storageIssue != nil || model.usage.issue != nil)
    }

    var body: some View {
        let value = state
        DisclosureGroup(isExpanded: $expanded) {
            ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                readinessRow(icon: value.model.ready ? "checkmark.circle.fill" : "cpu",
                             title: value.model.title,
                             detail: modelDetail(value.model),
                             link: "Models", action: setup)
                readinessRow(icon: value.workspaceNeedsAttention ? "exclamationmark.circle" : "square.and.pencil",
                             title: value.workspaceNeedsAttention ? "Saved data needs attention" : "Offline workspace",
                             detail: "Open saved chats, edit artifacts and use Scratchpad without a model. Read/write access to your library is still required.",
                             link: "Artifacts") { open(.artifacts) }
                readinessRow(icon: "chevron.left.forwardslash.chevron.right",
                             title: "Code",
                             detail: "Select a local folder to inspect files. Running tests requires an installed Swift, Node, Python, Rust or Go runner and your approval.",
                             link: "Code") { open(.code) }
                readinessRow(icon: "puzzlepiece",
                             title: "Connected services",
                             detail: "Plugins need explicit connection and project permission. Writes need their own review.",
                             link: "Plugins") { open(.plugins) }
                readinessRow(icon: "laptopcomputer.and.arrow.down",
                             title: "Mac and iPhone",
                             detail: "Pair a device explicitly before sharing or remote control.",
                             link: "Mac Link") { open(.macLink) }
                readinessRow(icon: "lock.shield",
                             title: "Cloud models",
                             detail: "Optional paid routes are never automatically connected or substituted.",
                             link: "Settings") { open(.settings) }
            }
            .padding(.top, 9)
            }.frame(maxHeight: 225)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: value.model.ready && !value.workspaceNeedsAttention ? "checkmark.circle" : "info.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(value.model.ready && !value.workspaceNeedsAttention ? Color.green : Color.readableSecondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(value.headline).font(.system(size: 14, weight: .semibold))
                    Text(value.model.ready ? value.model.title : "AI: " + value.model.title)
                        .font(.system(size: 13)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.accessibilityElement(children: .combine)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
        .frame(maxWidth: 580)
    }

    private func modelDetail(_ status: WorkspaceReadiness.ModelState) -> String {
        switch status {
        case .localReady: return "Built-in local inference, no key or per-request charge. Context and device limits apply."
        case .serverSelected: return "Last provider check succeeded. The selected local server must remain running."
        case .checking: return "Wait for the current provider check. Other workspace tools remain accessible."
        case .needsModel: return "Choose the built-in Apple model when available or connect an existing local server."
        case .unavailable: return "The configured local provider isn't ready. Retry it or choose another provider explicitly."
        case .credentialBlocked: return "Resolve the existing local API credential in Settings; there is no automatic keyless or cloud fallback."
        }
    }

    private func readinessRow(icon: String, title: String, detail: String, link: String,
                              action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon).frame(width: 15).foregroundStyle(Color.readableSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 3)
            Button(link, action: action).buttonStyle(.link).disabled(model.resetting || model.changingProvider)
        }
    }
}
