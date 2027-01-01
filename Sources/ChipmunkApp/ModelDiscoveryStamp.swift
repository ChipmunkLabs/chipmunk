import Foundation
import SwiftUI
import ChipmunkCore

/// Exact ephemeral route context for an owner-opened model discovery sheet.
/// A returned catalog never silently replaces another configured route.
struct ModelDiscoveryStamp: Identifiable {
    let id = UUID()
    let endpoint: LocalAPIEndpoint?
    let saved: LocalAPIEndpoint?
    let clientID: UUID?
    let session: String?
    let resetEpoch: Int
    let modelID: String

    enum Selection: Equatable {
        case connect(LocalAPIEndpoint)
        case settings(String)
    }

    @MainActor init(model: ChatViewModel) {
        endpoint = model.endpoint; saved = model.savedLocalEndpoint; clientID = model.reviewedLocalClientID
        session = model.current?.id; resetEpoch = model.resetEpoch; modelID = model.selectedModel
    }

    @MainActor func current(model: ChatViewModel) -> Bool {
        model.canChooseProviderModel && model.resetEpoch == resetEpoch &&
            CodingExactPath.same(model.endpoint?.url.absoluteString, endpoint?.url.absoluteString) &&
            CodingExactPath.same(model.savedLocalEndpoint?.url.absoluteString, saved?.url.absoluteString) &&
            model.reviewedLocalClientID == clientID && model.current?.id == session &&
            model.selectedModel.utf8.elementsEqual(modelID.utf8)
    }

    func selection(_ row: LocalServerDiscovery.Item) -> Selection? {
        guard row.state.canSelect, LocalServerPreset.allCases.contains(where: { $0.address.utf8.elementsEqual(row.address.utf8) }),
              let candidate = LocalAPIEndpoint(row.address) else { return nil }
        if row.state.ready, endpoint == nil, saved == nil { return .connect(candidate) }
        return .settings(row.address)
    }

    func label(_ row: LocalServerDiscovery.Item) -> String {
        if case .connect? = selection(row) { return "Connect" }
        return "Copy address & settings"
    }
}

struct ModelControlSetupRows: View {
    let enabled: Bool
    let settings: () -> Void
    let discover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: settings) { Label("Local model settings…", systemImage: "gearshape") }
                .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!enabled)
                .accessibilityIdentifier("model-picker-settings")
            Button(action: discover) { Label("Find running local servers…", systemImage: "server.rack") }
                .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!enabled)
                .accessibilityIdentifier("model-picker-discovery")
                .help("Check common loopback model catalogs only after you choose to scan. No prompts, keys or model downloads.")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
