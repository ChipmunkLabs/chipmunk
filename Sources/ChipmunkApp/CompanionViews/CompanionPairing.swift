import SwiftUI

struct CompanionInvitation {
    #if os(iOS)
    var name = "iPhone"
    var host = ""
    #else
    var name = "Mac"
    var host = "127.0.0.1"
    #endif
    var port = String(DeviceLinkWire.defaultPort)
    var code = ""
    var remember = false
    private var importedPayload: DeviceLinkInvitationPayload?

    init() {}

    var importedExpiry: Date? {
        guard let importedPayload, importedPayload.matchesForm(address: host, port: port, code: code) else { return nil }
        return importedPayload.expires
    }

    /// Only fills the editable draft. No client or network reference exists.
    mutating func useImported(_ payload: DeviceLinkInvitationPayload, now: Date = Date()) throws {
        guard payload.current(at: now) else { throw DeviceLinkInvitationPayload.Problem.expired }
        host = payload.address; port = String(payload.port); code = payload.code
        importedPayload = payload
    }
    mutating func clearCode() { code = ""; importedPayload = nil }
    mutating func discardImportIfChanged() {
        if importedPayload != nil && importedExpiry == nil { importedPayload = nil }
    }

    var problem: String? { problem(at: Date()) }
    func problem(at now: Date) -> String? {
        if let importedExpiry, importedExpiry <= now {
            return "The imported invitation expired. Ask the Mac for a fresh invitation."
        }
        guard (try? DeviceLinkWire.label(name)) != nil else {
            return "Use a device name of up to 40 letters, digits, spaces or basic punctuation."
        }
        guard (try? DeviceLinkWire.address(host)) != nil else {
            return "Enter your tunnel’s numeric private IPv4 address, not a public address or hostname."
        }
        guard let number = UInt16(port), number > 0 else {
            return "Choose a port between 1 and 65535."
        }
        guard (try? DeviceLinkWire.invitationKey(code)) != nil else {
            return "Enter all 32 hexadecimal characters (0–9 or A–F) from the Mac. Spaces and hyphens are optional."
        }
        return nil
    }
}

struct CompanionPairing: View {
    @ObservedObject var client: WorkspaceClient
    @ObservedObject var link: DeviceLinkClient
    @State private var invitation = CompanionInvitation()
    @State private var submitted = false
    @State private var showDiagnostics = false
    @State private var showInvitationImport = false
    @State private var forgetSaved = false
    @State private var retryCacheCleanup = false
    @State private var importIssue: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 8) {
                        CompanionMark(size: space.size.height < 610 ? 50 : 76)
                            .shadow(color: .black.opacity(0.09), radius: 8, y: 4)
                        Text("Chipmunk").font(.system(.largeTitle, design: .serif, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Pick up where you left off on your Mac.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    if client.busy || link.verification != nil {
                        verification
                    } else {
                        CompanionReceiptLauncher()
                        form
                    }
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 20).padding(.vertical, 26)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showDiagnostics) { CompanionLinkDiagnostics(client: client) }
        .confirmationDialog("Forget the saved Mac on this device?", isPresented: $forgetSaved, titleVisibility: .visible) {
            Button("Forget saved Mac", role: .destructive) { client.forgetDisconnectedSaved() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Remove only this device's verified saved pairing and its exact encrypted cache. The app won't contact the Mac. Revoke the device there too, and inspect any earlier uncertain actions before repeating them.")
        }
        .confirmationDialog("Retry the previous local cache cleanup?", isPresented: $retryCacheCleanup, titleVisibility: .visible) {
            Button("Retry exact cleanup", role: .destructive) { client.retryPreviousCacheCleanup() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Only the exact previous peer's encrypted cache will be checked and, if safe, removed. No other files or Mac connection are involved.")
        }
        .sheet(isPresented: $showInvitationImport) {
            CompanionInvitationImport { payload in
                do { try invitation.useImported(payload); importIssue = nil; submitted = false }
                catch { importIssue = error.localizedDescription }
            }
        }
        .task(id: invitation.importedExpiry) {
            guard let expiry = invitation.importedExpiry else { return }
            try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            guard !Task.isCancelled, invitation.importedExpiry == expiry else { return }
            invitation.clearCode()
            importIssue = "The imported invitation expired. Ask the Mac for a fresh invitation."
        }
        .onChange(of: invitation.host) { _ in invitation.discardImportIfChanged() }
        .onChange(of: invitation.port) { _ in invitation.discardImportIfChanged() }
        .onChange(of: invitation.code) { _ in invitation.discardImportIfChanged() }
        .onChange(of: phase) { current in
            if current == .background { invitation.clearCode(); showInvitationImport = false; importIssue = nil }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let receipt = client.lastForgetReceipt {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Previous pairing cleanup", systemImage: "lock.shield")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Text(receipt.summary).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if receipt.remote == .notContacted {
                        Text("If an earlier action was unresolved, inspect it on the Mac before repeating it.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if client.canRetryPreviousCacheCleanup {
                        Text("Keep this session open to retry this exact local cleanup after correcting storage.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Retry previous local cache cleanup…", role: .destructive) { retryCacheCleanup = true }
                            .font(.callout).buttonStyle(.borderless).accessibilityIdentifier("retry-exact-forgotten-cache")
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("previous-pairing-cleanup")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Pair with a Mac").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Open Device Link on your Mac, choose Host workspace, start hosting and invite a device.")
                    .foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { showInvitationImport = true; importIssue = nil } label: {
                Label("Scan or import invitation", systemImage: "qrcode.viewfinder")
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered).accessibilityIdentifier("import-mac-invitation")
            Text("Or enter the invitation details manually below.")
                .font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                field("This device", icon: "person.crop.circle") {
                    TextField("Device name", text: $invitation.name)
                }
                Divider()
                field("Address", icon: "network") {
                    #if os(iOS)
                    TextField("Private IPv4", text: $invitation.host).keyboardType(.numbersAndPunctuation)
                    #else
                    TextField("Private IPv4", text: $invitation.host)
                    #endif
                }
                Divider()
                field("Port", icon: "arrow.left.arrow.right") {
                    #if os(iOS)
                    TextField("Port", text: $invitation.port).keyboardType(.numberPad)
                    #else
                    TextField("Port", text: $invitation.port)
                    #endif
                }
                Divider()
                field("Code", icon: "key") {
                    SecureField("One-time code", text: $invitation.code)
                        .privacySensitive()
                }
            }
            .textFieldStyle(.plain).companionInput()
            .padding(.horizontal, 15).companionCard(padding: 0)
            if let expires = invitation.importedExpiry {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Label(timeline.date < expires ? "Imported invitation · expires " + expires.formatted(date: .omitted, time: .shortened)
                          : "Imported invitation expired. Use a fresh invite.",
                          systemImage: timeline.date < expires ? "clock" : "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let importIssue { Text(importIssue).font(.callout).foregroundStyle(.orange) }
            Toggle("Remember this Mac", isOn: $invitation.remember)
                .toggleStyle(.switch)
                .accessibilityHint("Saves this pairing in Keychain on this device.")
            if invitation.remember {
                Text("This pairing stays in Keychain on this device. A new saved pairing replaces the previous one.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if submitted, let reason = invitation.problem {
                Label(reason, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(Color.companionAccent)
            }
            Button("Pair with Mac", action: submit)
                .buttonStyle(CompanionPrimary())
                .accessibilityIdentifier("pair-device")
            Button { Task { await client.restore() } } label: {
                Label("Reconnect to a saved Mac", systemImage: "arrow.clockwise")
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderless).accessibilityIdentifier("restore-device")
            Button("Forget saved Mac on this device…", role: .destructive) { forgetSaved = true }
                .font(.callout).buttonStyle(.borderless).accessibilityIdentifier("forget-saved-device")
            Button { showDiagnostics = true } label: {
                Label("Connection setup and diagnostics", systemImage: "questionmark.circle")
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.borderless).accessibilityIdentifier("pairing-diagnostics")
            Text("Use a private tunnel to the Mac's loopback-only host. Chipmunk does not create or expose a tunnel for you.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ title: String, icon: String, @ViewBuilder input: () -> some View) -> some View {
        let vertical = typeSize.isAccessibilitySize
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                              : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Label(title, systemImage: icon)
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            input().multilineTextAlignment(vertical ? .leading : .trailing)
                .frame(maxWidth: .infinity, minHeight: 40)
                .accessibilityLabel(title)
        }
        .padding(.vertical, vertical ? 10 : 5)
    }

    private func submit() {
        submitted = true
        guard invitation.problem == nil, let port = UInt16(invitation.port) else { return }
        let values = invitation
        invitation.clearCode()
        submitted = false
        Task {
            await client.pair(host: values.host, port: port, code: values.code,
                              name: values.name, remember: values.remember)
        }
    }

    private var verification: some View {
        VStack(spacing: 18) {
            if let verification = link.verification {
                Label("Verify your Mac", systemImage: "lock.shield").font(.headline)
                Text(verbatim: verification)
                    .font(.system(.title2, design: .monospaced, weight: .semibold))
                    .foregroundStyle(Color.companionAccent)
                if let fingerprint = link.pendingFingerprint {
                    Text("Mac fingerprint").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: fingerprint).font(.callout.monospaced())
                }
                Text("Compare these values on both screens. Approve on the Mac only if they match.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView("Connecting to your Mac…")
            }
            Button("Cancel") { client.cancelPairing() }.buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .companionCard()
    }
}

struct CompanionConnection: View {
    @ObservedObject var client: WorkspaceClient
    @ObservedObject var link: DeviceLinkClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var forget = false
    @State private var disconnect = false
    @State private var showDiagnostics = false

    var body: some View {
        Form {
            Section("Host") {
                LabeledContent("Mac", value: link.hostName ?? "Mac")
                LabeledContent("Connection", value: client.online ? "Online" : "Offline")
                if let date = client.lastHostResponse {
                    LabeledContent("Last host response", value: date.formatted())
                } else {
                    Text("No verified host response on this connection yet.").font(.footnote).foregroundStyle(.secondary)
                }
                if !client.catalog.status.isEmpty {
                    Text(verbatim: client.catalog.status).font(.callout)
                }
                if let fingerprint = link.fingerprint {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Mac fingerprint").foregroundStyle(.secondary)
                        Text(verbatim: fingerprint).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                Button(client.online ? "Refresh" : "Reconnect") {
                    Task { await client.retryConnection() }
                }.disabled(client.busy || client.loading)
            }
            if let peer = link.peer {
                Section("This device") {
                    LabeledContent("Name", value: peer.name)
                    LabeledContent("Access", value: peer.permissionLabel)
                    if client.codingMonitor {
                        Text("Coding monitor cannot open conversations, project metadata, documents or active diffs, or perform actions. Only selected live coding items are visible. Revoke and pair again to change scope.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent("Expires", value: peer.expires.formatted())
                    LabeledContent("Pairing", value: link.remembered ? "Saved in Keychain" : "Temporary")
                    Text("Manage other devices and revoke access in Mac Link on the host.")
                        .foregroundStyle(.secondary).font(.footnote)
                }
            }
            if !client.codingMonitor {
                Section("Recovery") {
                    Button { navigation.openRecovery() } label: {
                        Label("Drafts and pending actions", systemImage: "tray.full")
                    }.accessibilityIdentifier("connection-recovery")
                    if client.unconfirmed {
                        Text("An operation is awaiting confirmation. Review its receipt before retrying.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Offline") { CompanionReceiptLauncher() }
            Section("Troubleshooting") {
                Button { showDiagnostics = true } label: {
                    Label("Connection setup and diagnostics", systemImage: "stethoscope")
                }.accessibilityIdentifier("connection-diagnostics")
                Text("Check connection readiness without exposing invitation codes or workspace contents.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("Disconnect") { disconnect = true }
                Button("Forget Mac", role: .destructive) { forget = true }
            }
        }
        .formStyle(.grouped).companionTitle("Connection")
        .sheet(isPresented: $showDiagnostics) { CompanionLinkDiagnostics(client: client) }
        .confirmationDialog("Disconnect from this Mac?", isPresented: $disconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { client.disconnect() }
        } message: {
            Text(link.remembered ? "You can reconnect using the saved pairing."
                 : client.unconfirmed
                 ? "This temporary pairing and its unsaved drafts will be lost. The unconfirmed action may already have reached the Mac; check the Mac before repeating it. You’ll need a new invitation."
                 : "This is a temporary pairing. Unsaved drafts will be lost and you’ll need a new invitation.")
        }
        .confirmationDialog("Forget this Mac?", isPresented: $forget, titleVisibility: .visible) {
            Button("Forget Mac", role: .destructive) { Task { await client.forget() } }
        } message: {
            Text(client.codingMonitor ? "Remove the local monitor pairing. If offline, also revoke this device on the Mac."
                 : client.unconfirmed
                 ? "Remove the local pairing and drafts. The unconfirmed action may have already happened; check the Mac before repeating it. If offline, also revoke this device in Mac Link on the Mac."
                 : "Remove the local pairing and drafts. If offline, also revoke this device in Mac Link on the Mac.")
        }
    }
}
