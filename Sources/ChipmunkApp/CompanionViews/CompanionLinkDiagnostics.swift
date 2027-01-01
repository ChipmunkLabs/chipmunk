import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// An allow-listed support report. There is intentionally no field for
/// host address/name, fingerprint, peer or action IDs, invitation,
/// credentials, models, routes, draft text, prompt or file names.
struct CompanionLinkDiagnosticSnapshot {
    enum Pairing: String { case none = "Not paired", temporary = "Temporary", remembered = "Saved" }
    enum Reachability: String {
        case unverified = "Not verified"
        case current = "Authenticated host responded"
        case notCurrent = "Not currently reachable or verified"
    }
    enum ModelReadiness: String { case available = "Available", unavailable = "Unavailable", unknown = "Unknown" }

    let version: String
    let build: String
    let platform: String
    let osVersion: String
    let protocolVersion: Int
    let pairing: Pairing
    let reachability: Reachability
    let access: DeviceLinkAccess?
    let scope: DeviceLinkPeerScope?
    let model: ModelReadiness
    let lastAttempt: Date?
    let lastResponse: Date?
    let problem: LinkDiagnosticIssue?
    let pending: Bool

    var report: String {
        [
            "Chipmunk " + version + " (" + build + ")",
            "Platform: " + platform + " " + osVersion,
            "Link protocol: " + String(protocolVersion),
            "Pairing: " + pairing.rawValue,
            "Connection: " + reachability.rawValue,
            "Access: " + (scope == .codingMonitor || access == .codingMonitor ? "Coding monitor (read only)" : access == .control ? "Control" : access == .read ? "Read only" : "None"),
            "Mac model readiness: " + model.rawValue,
            "Last check: " + (lastAttempt?.ISO8601Format() ?? "None"),
            "Last authenticated response: " + (lastResponse?.ISO8601Format() ?? "None"),
            "Diagnostic category: " + (problem?.title ?? "None recorded"),
            "Unconfirmed action: " + (pending ? "Yes" : "No")
        ].joined(separator: "\n")
    }

    @MainActor init(client: WorkspaceClient) {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        #if os(iOS)
        let platform = "iOS"
        #else
        let platform = "macOS"
        #endif
        let ready: ModelReadiness
        if client.online && client.lastConnectionDiagnostic != .incompatible {
            switch client.catalog.status {
            case "Local model available": ready = .available
            case "Mac model unavailable": ready = .unavailable
            default: ready = .unknown
            }
        } else { ready = .unknown }
        self.init(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown",
                  build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown",
                  platform: platform, osVersion: os, protocolVersion: SyncRequest.current,
                  pairing: !client.connected ? .none : client.link.remembered ? .remembered : .temporary,
                  reachability: client.online ? .current : client.connected ? .notCurrent : .unverified,
                  access: client.connected ? client.link.peer?.access : nil, model: ready,
                  lastAttempt: client.lastConnectionAttempt, lastResponse: client.lastHostResponse,
                  problem: client.lastConnectionDiagnostic, pending: client.unconfirmed, scope: client.link.peer?.scope)
    }

    init(version: String, build: String, platform: String, osVersion: String, protocolVersion: Int,
         pairing: Pairing, reachability: Reachability, access: DeviceLinkAccess?, model: ModelReadiness,
         lastAttempt: Date?, lastResponse: Date?, problem: LinkDiagnosticIssue?, pending: Bool, scope: DeviceLinkPeerScope? = nil) {
        self.version = version; self.build = build; self.platform = platform; self.osVersion = osVersion
        self.protocolVersion = protocolVersion; self.pairing = pairing; self.reachability = reachability
        self.access = access; self.scope = scope; self.model = scope == .codingMonitor || access == .codingMonitor ? .unknown : model; self.lastAttempt = lastAttempt; self.lastResponse = lastResponse
        self.problem = problem; self.pending = pending
    }
}

struct CompanionLinkDiagnostics: View {
    @ObservedObject var client: WorkspaceClient
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var copiedReport: String?

    var body: some View {
        let snapshot = CompanionLinkDiagnosticSnapshot(client: client)
        NavigationStack {
            Form {
                Section("Connection check") {
                    LabeledContent("Pairing", value: snapshot.pairing.rawValue)
                    LabeledContent("Host", value: snapshot.reachability.rawValue)
                    LabeledContent("Mac model", value: snapshot.scope == .codingMonitor ? "Not shared" : snapshot.model.rawValue)
                    if let date = snapshot.lastAttempt {
                        LabeledContent("Last check", value: date.formatted())
                    }
                    if let date = snapshot.lastResponse {
                        LabeledContent("Last verified response", value: date.formatted())
                    }
                    if let issue = snapshot.problem {
                        Label(issue.title, systemImage: "exclamationmark.circle")
                            .foregroundStyle(Color.companionAccent)
                        Text(issue.nextStep).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Connection readiness and model readiness are separate. A reachable Mac may not have a working model.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if client.connected {
                        Button {
                            Task {
                                checking = true
                                await client.refresh()
                                checking = false
                            }
                        } label: {
                            if checking { ProgressView("Checking paired Mac…") }
                            else { Label("Check paired Mac", systemImage: "arrow.clockwise") }
                        }.disabled(checking || client.busy || client.loading)
                            .accessibilityIdentifier("diagnostics-check")
                        Text("A check reads the current catalog through the saved or temporary pairing. It doesn't send prompts, approve edits or repeat unconfirmed actions.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("No unpaired host probe is sent. Return to Pair with a Mac or reconnect to a saved Mac when you're ready.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Check setup") {
                    step("1. Mac awake and hosting", symbol: "laptopcomputer",
                         description: "Open Chipmunk on your Mac. In Mac Link, start hosting and keep the app running. A sleeping or shut-down Mac cannot serve requests.")
                    step("2. Private tunnel connected", symbol: "network",
                         description: "The Chipmunk host listens only on Mac loopback. Your private tunnel must forward to that host and port. Enter the tunnel's numeric IPv4 and port, not an arbitrary public address. Chipmunk doesn't configure the tunnel.")
                    #if os(iOS)
                    step("3. Local Network permission", symbol: "lock.shield",
                         description: "If your tunnel requires local network access, check Settings → Privacy & Security → Local Network → Chipmunk. Permission status cannot be reliably inferred from a failed connection alone.")
                    Button("Open Chipmunk settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    #else
                    step("3. Network permission", symbol: "lock.shield",
                         description: "If your Mac restricts app network access, review its Privacy & Security and tunnel settings. Do not disable network protections just to connect.")
                    #endif
                    step("4. Verify identity and access", symbol: "person.badge.shield.checkmark",
                         description: "Use a current invitation from the Mac you trust. Compare the verification code and fingerprint on both screens before approving. Check the granted access and expiry in Mac Link.")
                    step("5. Compatible app versions", symbol: "arrow.triangle.2.circlepath",
                         description: "Install compatible versions on both devices. A physical iPhone still needs a signed build; tunnel and access settings are separate from installation.")
                }
                if snapshot.pending {
                    Section("Unconfirmed action") {
                        Label("Check Recovery before repeating any operation.", systemImage: "clock.badge.exclamationmark")
                            .foregroundStyle(Color.companionAccent)
                        Text("The Mac may already have applied the action even if this device didn't receive the receipt.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Share a safe diagnostic summary") {
                    Text("Includes app and OS versions, connection categories and times only. No host address, device name, fingerprint, invitation, key, item ID, or workspace contents. Nothing is uploaded.")
                        .font(.footnote).foregroundStyle(.secondary)
                    DisclosureGroup("Preview summary") {
                        Text(verbatim: snapshot.report).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        #if os(iOS)
                        UIPasteboard.general.string = snapshot.report
                        #else
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snapshot.report, forType: .string)
                        #endif
                        copiedReport = snapshot.report
                    } label: {
                        Label(copiedReport == snapshot.report ? "Copied summary" : "Copy diagnostic summary",
                              systemImage: copiedReport == snapshot.report ? "checkmark" : "doc.on.doc")
                    }.accessibilityIdentifier("diagnostics-copy")
                }
            }.formStyle(.grouped)
                .companionTitle("Connection diagnostics")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }

    private func step(_ title: String, symbol: String, description: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.callout.weight(.semibold))
            Text(description).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }
}
