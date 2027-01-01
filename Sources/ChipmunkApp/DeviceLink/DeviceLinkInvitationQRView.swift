#if os(macOS)
import SwiftUI

/// The owner supplies their existing private tunnel endpoint. Nothing here
/// discovers an address, binds another interface, provisions a tunnel, tests
/// connectivity or changes the host's one-time invitation.
struct DeviceLinkInvitationQRView: View {
    @ObservedObject var host: DeviceLinkHost
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var address = ""
    @State private var port: String
    @State private var prepared: Prepared?
    @State private var revealText = false
    @State private var issue: String?
    private struct Prepared {
        let payload: DeviceLinkInvitationPayload
        let image: CGImage
    }
    init(host: DeviceLinkHost) {
        self.host = host
        _port = State(initialValue: String(host.port ?? DeviceLinkWire.defaultPort))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Invitation QR", systemImage: "qrcode").font(.title2.bold())
            Text("Use this only with your own secure private tunnel to the Mac’s loopback host. Enter the numeric address and forwarded port that your other device already uses. Chipmunk will not expose a port or create a tunnel.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if host.hosting, host.code != nil, host.invitationExpires != nil {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                    GridRow {
                        Text("Private tunnel address")
                        TextField("10.0.0.2", text: $address).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Forwarded port")
                        TextField("52783", text: $port).textFieldStyle(.roundedBorder)
                    }
                }
                HStack {
                    Spacer()
                    Button("Show one-time QR") { prepare() }.buttonStyle(.borderedProminent)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || port.isEmpty)
                        .accessibilityIdentifier("show-private-invitation-qr")
                }
            } else {
                Label("Invitation unavailable. Close this sheet and create a current invitation.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                if let prepared, visible(prepared, at: timeline.date) {
                    VStack(spacing: 9) {
                        Image(decorative: prepared.image, scale: 1, orientation: .up)
                            .interpolation(.none).resizable().scaledToFit()
                            .frame(width: 245, height: 245)
                            .background(.white).privacySensitive()
                            .accessibilityHidden(true)
                        Text("One-time QR ready. Scan from the Chipmunk app on your other device.")
                            .font(.callout.weight(.medium)).multilineTextAlignment(.center)
                        Text("Expires \(prepared.payload.expires.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Show invitation text for manual import", isOn: $revealText)
                            .toggleStyle(.checkbox)
                        if revealText {
                            Text(verbatim: prepared.payload.encoded).font(.caption.monospaced())
                                .textSelection(.enabled).privacySensitive()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("This contains a secret. Transfer it only through a trusted channel and never log or post it.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }.padding(12).frame(maxWidth: .infinity)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                } else if prepared != nil {
                    Label("The QR is no longer current. Review the route and create a new QR from the current invitation.", systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("A scan only fills the pairing form. Compare the verification values and approve the device separately on this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Done") { clear(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 560)
            .onChange(of: host.code) { _ in clear() }
            .onChange(of: address) { _ in invalidateChangedRoute() }
            .onChange(of: port) { _ in invalidateChangedRoute() }
            .onChange(of: phase) { if $0 != .active { clear() } }
            .onDisappear { clear() }
    }

    private func visible(_ value: Prepared, at now: Date) -> Bool {
        guard phase == .active, host.hosting, let code = host.code, let expiry = host.invitationExpires,
              value.payload.current(at: now), value.payload.matches(code: code, expiry: expiry),
              value.payload.address == address, String(value.payload.port) == port else { return false }
        return true
    }
    private func invalidateChangedRoute() {
        if let prepared, prepared.payload.address != address || String(prepared.payload.port) != port { clear() }
    }
    private func clear() { prepared = nil; revealText = false; issue = nil }
    private func prepare() {
        clear()
        guard host.hosting, let code = host.code, let expiry = host.invitationExpires,
              let number = UInt16(port), number > 0 else {
            issue = "Enter your existing private tunnel’s IPv4 address and port; a current invitation is required."
            return
        }
        do {
            let value = try DeviceLinkInvitationPayload(address: address, port: number, code: code, expires: expiry)
            guard let image = DeviceLinkInvitationQR.image(value) else { throw DeviceLinkInvitationPayload.Problem.expired }
            address = value.address; port = String(value.port)
            prepared = Prepared(payload: value, image: image)
        } catch { issue = error.localizedDescription }
    }
}
#endif
