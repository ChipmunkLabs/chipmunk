#if os(macOS)
import SwiftUI

struct DeviceLinkHostView: View {
    @ObservedObject var host: DeviceLinkHost
    @State private var name = "My Mac"
    @State private var port = String(DeviceLinkWire.defaultPort)
    @State private var remember = false
    @State private var confirmForget = false
    @State private var showInvitationQR = false
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Host this workspace", systemImage: "desktopcomputer").font(.headline)
            if host.hosting {
                serving
            } else {
                setup
            }
            if let message = host.issue ?? notice {
                Text(verbatim: message).foregroundStyle(.orange)
            }
            Divider()
            Label("What devices can see", systemImage: "lock.shield").font(.headline)
            Text("Coding monitor receives only redacted coding activity and reviews, diagnostics or guided progress that you explicitly share. It cannot open chats, project metadata, documents, active review diffs or perform actions.")
            Text("Read workspace covers chats, projects, document history, team DMs, active review diffs and results, Scratchpad, Chip and tasks. Choose it only for a device you trust with your entire workspace.")
            Text("Control also lets the device make changes and run supported actions on this Mac. You must separately offer an edit before a device can approve it. Credentials, system permissions and raw files stay on this Mac.")
            Text("Keep the Mac awake and Chipmunk open. It listens only on 127.0.0.1. From another device, use your own secure private tunnel to this Mac’s local port.")
                .foregroundStyle(Color.readableSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Forget all saved devices for this workspace?", isPresented: $confirmForget,
                            titleVisibility: .visible) {
            Button("Forget saved devices", role: .destructive) { host.forgetAll(); notice = nil }
        } message: {
            Text("To connect again, each device will need a new invitation.")
        }
        .sheet(isPresented: $showInvitationQR) { DeviceLinkInvitationQRView(host: host) }
    }

    @ViewBuilder private var setup: some View {
        HStack {
            TextField("Mac name", text: $name).workspaceField().accessibilityLabel("Mac name")
            TextField("Port", text: $port).workspaceField().frame(width: 98).accessibilityLabel("Loopback port")
        }
        Toggle("Remember approved devices in Keychain", isOn: $remember)
        Text(remember ? "Resume manually after restarting Chipmunk. Access expires after 30 days."
             : "Temporary access ends when hosting stops or after 30 days.")
            .foregroundStyle(Color.readableSecondary)
        HStack {
            Button("Resume saved devices") {
                do { notice = try host.restore() ? nil : "No saved devices for this workspace." }
                catch { notice = error.localizedDescription }
            }.buttonStyle(ActionStyle())
            Spacer()
            Button("Start hosting") {
                guard let port = UInt16(port), port > 0 else {
                    notice = "Choose a port between 1 and 65535."
                    return
                }
                guard (try? DeviceLinkWire.label(name)) != nil else {
                    notice = "Use a Mac name with up to 40 letters, digits or spaces."
                    return
                }
                notice = nil
                host.start(name: name, port: port, remember: remember)
            }.buttonStyle(ActionStyle(.primary))
        }
        Button("Forget saved devices…") { confirmForget = true }.buttonStyle(.link)
    }

    @ViewBuilder private var serving: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: host.name).font(.headline)
                if let port = host.port {
                    Text(verbatim: "127.0.0.1:\(port)").font(.body.monospaced()).textSelection(.enabled)
                } else { ProgressView().controlSize(.small) }
            }
            Spacer()
            Button("Stop hosting") { host.stop() }.buttonStyle(ActionStyle())
        }
        Text(host.remembered ? "Saved devices can reconnect when you resume hosting."
             : "Stopping will remove all temporary access.")
            .foregroundStyle(Color.readableSecondary)
        if let fingerprint = host.fingerprint {
            VStack(alignment: .leading, spacing: 4) {
                Text("Mac fingerprint").font(.caption).foregroundStyle(Color.readableSecondary)
                Text(verbatim: fingerprint).font(.body.monospaced()).textSelection(.enabled)
            }
        }
        if let pending = host.pending {
            DeviceApproval(host: host, request: pending).id(pending.id)
        } else if let code = host.code {
            VStack(alignment: .leading, spacing: 9) {
                Text("One-time invitation").font(.headline)
                Text(verbatim: code).font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .privacySensitive().lineLimit(1).minimumScaleFactor(0.65).textSelection(.enabled)
                Text("Enter this private code within five minutes, or display a QR for your existing private tunnel.")
                Button("Show invitation QR…") { showInvitationQR = true }.buttonStyle(ActionStyle())
                    .accessibilityIdentifier("show-invitation-qr")
                Button("Cancel invitation") { host.cancelInvitation() }.buttonStyle(.link)
            }
            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
        } else if host.devices.count < 8 {
            Button("Invite device") { host.invite() }.buttonStyle(ActionStyle(.primary)).disabled(host.port == nil)
        } else {
            Text("Eight devices paired. Revoke one to invite another.")
        }
        ForEach(host.devices) { device in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: device.name).font(.headline)
                    Text(verbatim: "\(device.permissionLabel) · \(device.id.uuidString.prefix(8))")
                    Text("Last seen \(device.lastSeen.formatted()) · Expires \(device.expires.formatted())")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                Button("Revoke") { host.revoke(device.id) }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .accessibilityLabel("Revoke access for \(device.name)")
            }
        }
    }
}

private struct DeviceApproval: View {
    @ObservedObject var host: DeviceLinkHost
    let request: DeviceLinkHost.Pending
    @State private var matched = false
    @State private var access = DeviceLinkAccess.codingMonitor
    private var approvalTitle: String {
        switch access {
        case .codingMonitor: return "Approve coding monitor"
        case .read: return "Approve read workspace"
        case .control: return "Approve control workspace"
        }
    }
    private var explanation: String {
        switch access {
        case .codingMonitor: return "Read-only coding monitor. Only redacted coding activity and explicitly shared status or reports. No chats, project metadata, documents, raw active diffs, actions or offline drafts."
        case .read: return "Read-only entire workspace, including private conversations, documents and active review diffs."
        case .control: return "Read and change the entire workspace. Edit approvals still require a separate exact offer."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pair \(request.name)?").font(.headline)
            Text(verbatim: request.verification).font(.title2.monospaced().bold())
            Toggle("The code and Mac fingerprint match on both screens", isOn: $matched)
            Picker("Access for this device", selection: $access) {
                Text("Coding monitor (read only)").tag(DeviceLinkAccess.codingMonitor)
                Text("Read entire workspace").tag(DeviceLinkAccess.read)
                Text("Control entire workspace").tag(DeviceLinkAccess.control)
            }.pickerStyle(.radioGroup)
            Text(explanation).foregroundStyle(Color.readableSecondary)
            Text("To change the scope later, revoke this device and approve a new invitation.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            HStack {
                Button("Decline") { host.decline(request.id) }.buttonStyle(ActionStyle())
                Spacer()
                Button(approvalTitle) {
                    host.approve(request.id, access: access)
                }.buttonStyle(ActionStyle(.primary)).disabled(!matched)
            }
        }
        .padding(15).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
