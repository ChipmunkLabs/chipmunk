import ChipmunkCore
import SwiftUI

/// The first Code screen remains useful offline. Recommendations describe
/// the existing route; discovery and provider connection are explicit owner
/// actions, never automatic alternatives or paid fallbacks.
struct CodingStartModelGuide: Equatable {
    enum Action: Equatable { case apple, retry, settings }
    let title: String
    let detail: String
    let primary: Action?
    let primaryLabel: String?
    let canDiscover: Bool
    let checking: Bool

    init?(endpoint: LocalAPIEndpoint?, connected: Bool, selected: Bool,
          checking: Bool, credentialIssue: Bool, availability: FirstConnectionAvailability) {
        let readiness = WorkspaceReadiness(endpoint: endpoint, connected: connected,
            selectedModelAvailable: selected, checking: checking,
            credentialIssue: credentialIssue, appleAvailable: availability == .ready,
            workspaceNeedsAttention: false).model
        guard !readiness.ready else { return nil }
        self.checking = readiness == .checking
        if readiness == .checking {
            title = "Checking the current model"
            detail = "You can still open a project, inspect source and edit working copies. Model suggestions wait for this connection check."
            primary = nil; primaryLabel = nil; canDiscover = false
        } else if readiness == .needsModel, endpoint != nil, connected {
            title = "Choose an available model"
            detail = "The current provider responded, but no available model is selected. Use the model picker above or review Local Models settings."
            primary = .settings; primaryLabel = "Model settings"; canDiscover = false
        } else {
            let guide = ConnectionGuide(endpoint: endpoint, availability: availability, credentialIssue: credentialIssue)
            title = guide.heading
            switch guide.primary {
            case .apple:
                detail = guide.detail + " Context and device limits apply."
                primary = .apple
            case .retryServer:
                detail = guide.detail + " No other provider is substituted."
                primary = .retry
            case .localSettings:
                detail = guide.detail + (availability == .ready || endpoint?.isOnDevice == false ? "" : " " + availability.explanation)
                primary = .settings
            }
            primaryLabel = guide.button; canDiscover = true
        }
    }
}

struct CodingStartModelCard: View {
    let guide: CodingStartModelGuide
    let enabled: Bool
    let perform: (CodingStartModelGuide.Action) -> Void
    let discover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Label(guide.title, systemImage: guide.primary == .apple ? "apple.logo" : "cpu")
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if guide.checking { ProgressView().controlSize(.small) }
                Text("Optional AI").font(.caption2.weight(.medium)).foregroundStyle(Color.readableSecondary)
            }
            Text(guide.detail).font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if guide.primary != nil || guide.canDiscover {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { controls; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 7) { controls }
                }
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
            .accessibilityIdentifier("coding-start-model-guide")
    }

    @ViewBuilder private var controls: some View {
        if let action = guide.primary, let label = guide.primaryLabel {
            Button(label) { perform(action) }.buttonStyle(ActionStyle(.secondary, compact: true))
                .disabled(!enabled).accessibilityIdentifier("coding-start-model-primary")
        }
        if guide.canDiscover {
            Button("Find running local servers…", action: discover).buttonStyle(ActionStyle(.quiet, compact: true))
                .disabled(!enabled).accessibilityIdentifier("coding-start-model-discovery")
        }
    }
}
