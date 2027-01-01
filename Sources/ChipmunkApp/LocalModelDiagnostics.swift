import AppKit
import ChipmunkCore
import SwiftUI

/// A support snapshot of the app's configured local route, not an inference
/// benchmark or a claim that a third-party server never forwards requests.
/// Deliberately contains no endpoint URL, model identifiers or raw errors.
struct LocalModelDiagnostic: Equatable {
    enum Route: String { case unconfigured = "None", apple = "Apple on-device", server = "Loopback API" }
    enum Selection: String { case none = "Not selected", available = "In catalog", missing = "Not in catalog", unchecked = "Catalog unconfirmed" }
    enum State: Equatable {
        case noRoute, checking, credential, appleUnavailable(FirstConnectionAvailability), appleCatalogUnconfirmed
        case unauthorized(Int), wrongEndpoint(Int), refusedRedirect(Int), rateLimited, serverError(Int), httpError(Int)
        case incompatibleCatalog, unreachable, noModels, ready

        var title: String {
            switch self {
            case .noRoute: return "No local route configured"
            case .checking: return "Checking model catalog"
            case .credential: return "Saved local API credential unavailable"
            case .appleUnavailable(let availability):
                switch availability {
                case .needsOS: return "macOS version unsupported"
                case .needsDevice: return "Mac not eligible"
                case .needsEnablement: return "Apple Intelligence disabled"
                case .needsAssets: return "Apple model assets not ready"
                case .ready, .unavailable: return "Apple model unavailable"
                }
            case .appleCatalogUnconfirmed: return "Apple model catalog not confirmed"
            case .unauthorized(let code): return "Local server rejected authorization (HTTP \(code))"
            case .wrongEndpoint(let code): return "Model catalog endpoint unavailable (HTTP \(code))"
            case .refusedRedirect(let code): return "Local server redirected the request (HTTP \(code))"
            case .rateLimited: return "Local server temporarily limited requests (HTTP 429)"
            case .serverError(let code): return "Local server reported an error (HTTP \(code))"
            case .httpError(let code): return "Model catalog request failed (HTTP \(code))"
            case .incompatibleCatalog: return "Model catalog returned an incompatible format"
            case .unreachable: return "Local route not confirmed"
            case .noModels: return "Connected · no models found"
            case .ready: return "Model catalog available"
            }
        }

        var guidance: String {
            switch self {
            case .noRoute: return "Choose Apple Intelligence or configure a running local server. No paid account is required."
            case .checking: return "Wait for the current model discovery to finish."
            case .credential: return "Review your saved key in Local models. If the saved key is inaccessible, re-enter it yourself. Chipmunk will not fall back to an unauthenticated or cloud route."
            case .appleUnavailable(let availability): return availability.explanation
            case .appleCatalogUnconfirmed: return "The Apple model reports available, but discovery has not succeeded. Try rechecking or review Apple Intelligence in System Settings."
            case .unauthorized: return "Verify your local server’s API key or access policy and enter the correct key in Local models. Do not paste a key into a support report."
            case .wrongEndpoint: return "Check the base API address and that OpenAI-compatible model listing is enabled. Chipmunk appends /models to the base (normally /v1)."
            case .refusedRedirect: return "Use the correct loopback API address directly. Chipmunk does not follow redirects to avoid forwarding local requests."
            case .rateLimited: return "Wait and check the local server’s queue or settings. No provider reset time was reported."
            case .serverError: return "Check the server application’s own status and model setup. The server, not Chipmunk, returned an error."
            case .httpError: return "Check the configured server’s API address and OpenAI-compatible model listing support."
            case .incompatibleCatalog: return "The server responded, but the model list was not in a supported catalog format. Enable its OpenAI-compatible API and verify the base address."
            case .unreachable: return "Start the configured server, check its loopback port and protocol, then recheck. No reliable connection result is available."
            case .noModels: return "The API responded but exposed no usable model entries. In your local server, install or expose a chat model, then recheck."
            case .ready: return "Catalog discovery succeeded. That does not prove the selected model can generate a reply, fit the prompt, or run at a particular speed."
            }
        }

        var symbol: String {
            switch self {
            case .ready: return "checkmark.circle.fill"
            case .checking: return "hourglass"
            case .noRoute: return "info.circle"
            default: return "exclamationmark.circle"
            }
        }
    }

    let route: Route
    let state: State
    let modelCount: Int?
    let chatSelection: Selection
    let chipSelection: Selection
    let contextWindow: Int?
    let effortControl: Bool?
    let credentialConfigured: Bool?
    let checkedAt: Date?

    init(endpoint: LocalAPIEndpoint?, connected: Bool, checking: Bool,
         credentialIssue: Bool, hasAPIKey: Bool, availability: FirstConnectionAvailability,
         models: [ModelInfo], selected: String, chipSelected: String,
         notice: ChatErrorNotice?, checkedAt: Date? = nil) {
        route = endpoint == nil ? .unconfigured : endpoint?.isOnDevice == true ? .apple : .server
        let state: State
        if route == .unconfigured { state = .noRoute }
        else if checking { state = .checking }
        else if route == .apple && availability != .ready { state = .appleUnavailable(availability) }
        else if route == .server && credentialIssue { state = .credential }
        else if connected { state = models.isEmpty ? .noModels : .ready }
        else if route == .apple { state = .appleCatalogUnconfirmed }
        else { state = Self.catalogFailure(notice) }
        self.state = state
        self.checkedAt = checkedAt
        credentialConfigured = route == .server ? hasAPIKey : nil
        let catalogKnown = state == .ready || state == .noModels
        modelCount = catalogKnown ? models.count : nil
        chatSelection = Self.selection(selected, in: catalogKnown ? models : nil)
        chipSelection = Self.selection(chipSelected, in: catalogKnown ? models : nil)
        let info = catalogKnown ? models.first { $0.name == selected } : nil
        // A value here is provider-advertised, not a measured capacity.
        contextWindow = info?.maxModelLen.flatMap { $0 > 0 ? $0 : nil }
        effortControl = info.map { !$0.effortLevels.isEmpty }
    }

    private static func selection(_ id: String, in models: [ModelInfo]?) -> Selection {
        guard !id.isEmpty else { return .none }
        guard let models else { return .unchecked }
        return models.contains { $0.name == id } ? .available : .missing
    }

    private static func catalogFailure(_ notice: ChatErrorNotice?) -> State {
        guard let notice, notice.action == .retryConnection, let detail = notice.detail else { return .unreachable }
        if detail == "unexpected /v1/models response" { return .incompatibleCatalog }
        // Accept the fixed error-code prefix from ChatViewModel, never any
        // server body or localized transport content into a support report.
        guard detail.hasPrefix("HTTP ") else { return .unreachable }
        let tail = detail.dropFirst(5)
        let prefix = tail.prefix(while: { $0.isASCII && $0.isNumber })
        guard prefix.count == 3, prefix.count == tail.count || tail.dropFirst(prefix.count).first == ":",
              let status = Int(prefix), (100...599).contains(status) else { return .unreachable }
        switch status {
        case 401, 403: return .unauthorized(status)
        case 404, 405: return .wrongEndpoint(status)
        case 300...399: return .refusedRedirect(status)
        case 429: return .rateLimited
        case 500...599: return .serverError(status)
        default: return .httpError(status)
        }
    }

    /// Generated solely from typed, bounded metadata. Never include raw
    /// URL, path, credential, model ID, error string, prompts or user data.
    var redactedReport: String {
        var fields = [
            "Chipmunk local model diagnostics",
            "Route: " + route.rawValue,
            "Status: " + state.title,
            "Catalog entries: " + (modelCount.map(String.init) ?? "Unavailable"),
            "Chat model: " + chatSelection.rawValue,
            "Chip model: " + chipSelection.rawValue,
            "Advertised context: " + (contextWindow.map { "\($0) tokens" } ?? "Unknown"),
            "Effort control: " + (effortControl.map { $0 ? "Available" : "Not advertised" } ?? "Unknown"),
            "Local API key: " + (credentialConfigured.map { $0 ? "Configured" : "Not configured" } ?? "Not applicable"),
            "Check: " + (checkedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "Current app state; no manual recheck in this sheet"),
            "Next step: " + state.guidance,
            "No secret keys, route addresses, model IDs, prompts, server responses or logs included."
        ]
        if state == .ready && chipSelection == .missing { fields.append("Choose an available model in Chip before sending.") }
        if state == .ready && chatSelection != .available { fields.append("Choose an available model in Chat before sending.") }
        return fields.joined(separator: "\n")
    }
}

struct LocalModelDiagnosticsSheet: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject private var chip: ChipConversation
    @Environment(\.dismiss) private var dismiss
    @State private var checkedAt: Date?
    @State private var checking = false
    @State private var copied = false
    @State private var showingReadiness = false
    @State private var recheckTask: Task<Void, Never>?

    init(model: ChatViewModel) {
        self.model = model
        self.chip = model.chip
    }

    private var snapshot: LocalModelDiagnostic {
        LocalModelDiagnostic(endpoint: model.endpoint, connected: model.connection.isConnected,
                             checking: checking || model.discoveringModels || model.changingProvider,
                             credentialIssue: model.credentialIssue != nil, hasAPIKey: model.hasAPIKey,
                             availability: model.endpoint?.isOnDevice == true ? .current : .unavailable,
                             models: model.models, selected: model.selectedModel, chipSelected: chip.modelID,
                             notice: model.errorNotice, checkedAt: checkedAt)
    }

    var body: some View {
        let info = snapshot
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                SheetHeading(icon: "stethoscope", title: "Local model diagnostics")
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 26, height: 26) }
                    .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close diagnostics")
            }
            Label(info.state.title, systemImage: info.state.symbol).font(.headline)
                .foregroundStyle(info.state == .ready ? Color.green : Color.primary)
            Text(info.state.guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                row("Route", info.route.rawValue)
                row("Models in catalog", info.modelCount.map(String.init) ?? "Unknown")
                row("Chat model", info.chatSelection.rawValue)
                row("Chip model", info.chipSelection.rawValue)
                row("Advertised context", info.contextWindow.map { "\($0) tokens" } ?? "Unknown")
                row("Effort control", info.effortControl.map { $0 ? "Available" : "Not advertised" } ?? "Unknown")
                row("Last manual catalog check", info.checkedAt?.formatted(date: .omitted, time: .shortened) ?? "Not checked in this sheet")
            }
            .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            if info.state == .ready && info.chipSelection == .missing {
                Text("Choose an available model inside Chip before sending.").font(.callout)
            }
            Text("A recheck only runs Apple availability or the configured loopback model-list request, using your existing key if needed. It does not send a prompt, install a model, or contact a cloud account. The local server’s own data handling depends on its configuration.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Text("The support report omits addresses, model names, keys, prompts, error bodies and logs. Copy only when you want to share it.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Model readiness checks…") { showingReadiness = true }
                .buttonStyle(ActionStyle(.secondary))
                .disabled(info.state != .ready || !model.canPickModel)
                .accessibilityIdentifier("local-model-readiness")
            HStack {
                Button(copied ? "Copied redacted report" : "Copy redacted report") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(info.redactedReport, forType: .string)
                }.buttonStyle(ActionStyle(.secondary)).disabled(checking || model.discoveringModels || model.changingProvider)
                Spacer()
                Button(checking ? "Checking…" : "Recheck catalog") { recheck() }
                    .buttonStyle(ActionStyle(.primary))
                    .disabled(model.endpoint == nil || !model.canChooseProviderModel || checking)
            }
        }
        .padding(20).frame(width: 455)
        .onChange(of: model.endpoint) { _ in checkedAt = nil; copied = false; recheckTask?.cancel() }
        .onChange(of: model.resetEpoch) { _ in checkedAt = nil; copied = false; recheckTask?.cancel() }
        .sheet(isPresented: $showingReadiness) { LocalModelReadinessSheet(model: model) }
        .onDisappear { recheckTask?.cancel() }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.readableSecondary)
            Spacer()
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }.font(.callout)
    }

    private func recheck() {
        guard let endpoint = model.endpoint, model.canChooseProviderModel, !checking else { return }
        let epoch = model.resetEpoch
        checking = true; copied = false; checkedAt = nil
        recheckTask = Task { @MainActor in
            defer { checking = false; recheckTask = nil }
            await model.refreshConnection()
            guard !Task.isCancelled, endpoint == model.endpoint, epoch == model.resetEpoch else { return }
            checkedAt = Date()
        }
    }
}
