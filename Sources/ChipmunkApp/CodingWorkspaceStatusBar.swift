import SwiftUI
import ChipmunkCore

/// Known model route state only. This never probes or auto-selects a model.
struct CodingRouteReadiness: Equatable {
    let modelState: WorkspaceReadiness.ModelState
    let activeTask: Bool
    let routeLabel: String?
    init(endpoint: LocalAPIEndpoint?, connected: Bool, selectedModelAvailable: Bool,
         checking: Bool, credentialIssue: Bool, appleAvailable: Bool, activeTask: Bool) {
        modelState = WorkspaceReadiness(endpoint: endpoint, connected: connected,
                                        selectedModelAvailable: selectedModelAvailable, checking: checking,
                                        credentialIssue: credentialIssue, appleAvailable: appleAvailable,
                                        workspaceNeedsAttention: false).model
        self.activeTask = activeTask; routeLabel = endpoint?.label
    }
    var title: String {
        if activeTask && modelState.ready { return "Model in use" }
        if modelState.ready { return "Model connected" }
        return modelState.title
    }
    var detail: String {
        let route = routeLabel.map { $0 + ". " } ?? ""
        if modelState.ready { return route + "Selected model is available in the current catalog; individual tasks still depend on provider capacity and review." }
        return route + "Browse, search, edit, and review local checks without a model. Choose a ready model for AI-assisted tasks."
    }
}

struct CodingWorkspaceStatusBar: View {
    @ObservedObject var model: ChatViewModel
    let canChangeModel: Bool
    let showModelSettings: () -> Void
    let showSafety: () -> Void

    private var readiness: CodingRouteReadiness {
        .init(endpoint: model.endpoint, connected: model.connection.isConnected,
              selectedModelAvailable: !model.selectedModel.isEmpty && model.models.contains { $0.name == model.selectedModel },
              checking: model.discoveringModels || model.changingProvider, credentialIssue: model.credentialIssue != nil,
              appleAvailable: AppleOnDevice.available, activeTask: model.isGenerating)
    }

    var body: some View {
        let value = readiness
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                route(value)
                Spacer(minLength: 4)
                safety
            }
            VStack(alignment: .leading, spacing: 3) {
                route(value)
                HStack(spacing: 4) {
                    Text("Local inspection needs no model").font(.caption2).foregroundStyle(Color.readableSecondary)
                    Spacer(minLength: 2)
                    safety
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 4)
            .background(Color.primary.opacity(0.018))
            .overlay(alignment: .bottom) { Divider() }
    }
    private func route(_ value: CodingRouteReadiness) -> some View {
        HStack(spacing: 4) {
            Image(systemName: value.modelState.ready ? "checkmark.circle" : "cpu")
                .foregroundStyle(value.modelState.ready ? Color.warmAccent : Color.readableSecondary)
            Text(value.title).font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
                .lineLimit(1).truncationMode(.middle)
            Divider().frame(height: 15)
            ModelControl(model: model).disabled(!canChangeModel)
                .accessibilityIdentifier("coding-model-picker")
            if !value.modelState.ready {
                Button(action: showModelSettings) {
                    Image(systemName: "gearshape").frame(width: 23, height: 24)
                }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Open model settings")
                    .help("Choose or configure a model").disabled(!canChangeModel)
            }
        }.help(value.detail)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Coding model status: " + value.title)
            .accessibilityHint(value.detail)
    }
    private var safety: some View {
        Button(action: showSafety) {
            Label(CodingExecutionSafety.compactTitle, systemImage: "exclamationmark.shield")
                .font(.caption.weight(.medium)).foregroundStyle(Color.warmAccent)
                .lineLimit(1).fixedSize()
        }.buttonStyle(ActionStyle(.quiet, compact: true))
            .accessibilityLabel(CodingExecutionSafety.title)
            .accessibilityHint("Show the exact trusted-project checks and Mac permissions explanation")
            .accessibilityIdentifier("coding-execution-safety")
    }
}
