import SwiftUI
import ChipmunkCore

/// Shared formatting and list content for the regular composer and Chip model
/// pickers. Keeping the full model ID as the label makes compact controls and
/// popup rows identify the exact local model, even when names are long.
enum ModelPickerText {
    static let lockedTitle = "Model"
    static let placeholder = "Choose model"
    static let chipPlaceholder = "Choose a model"
    static let listTitle = "Local models"
    static let emptyTitle = "No models available"
    static let appleTitle = "Apple Intelligence"
    static let appleAvailableDetail = "Free on-device inference · No server or API key"

    static func appleDetail(available: Bool) -> String {
        available ? appleAvailableDetail : AppleOnDevice.Issue.unavailable.localizedDescription
    }

    static func displayName(_ modelID: String) -> String {
        modelID == AppleOnDevice.modelID ? appleTitle : modelID
    }

    static func effort(_ level: String) -> String {
        switch level {
        case "xhigh": return "Extra high"
        default:
            return level.replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .capitalized
        }
    }

    static func regularTitle(selectedModel: String) -> String {
        selectedModel.isEmpty ? placeholder : displayName(selectedModel)
    }

    static func chipTitle(available: Bool, modelID: String) -> String {
        available ? displayName(modelID) : chipPlaceholder
    }

    static func regularSummary(name: String, effort: String?) -> String {
        guard let effort else { return name }
        return "\(name) · \(effort)"
    }

    static func optionNames(_ models: [ModelInfo]) -> [String] {
        models.map(\.name)
    }
}

/// The exact content rendered by the shared model-list popup. Keeping this
/// separate makes full-name labels, ordering, selection, and empty state
/// directly testable without duplicating presentation logic.
struct ModelPickerListContent: Equatable {
    let title: String
    let options: [String]
    let selectedModel: String
    let emptyMessage: String

    init(models: [ModelInfo], selectedModel: String) {
        title = ModelPickerText.listTitle
        options = ModelPickerText.optionNames(models)
        self.selectedModel = selectedModel
        emptyMessage = ModelPickerText.emptyTitle
    }
}

/// A Chipmunk-styled model list shared by both pickers. Rows stay compact —
/// one middle-truncated line each — with the full name available on hover
/// and to accessibility tools.
struct ModelMenuPopover: View {
    @ObservedObject var model: ChatViewModel
    let selectedModel: String
    let select: (String) -> Void
    var forChip = false
    var dismiss: () -> Void = {}
    @State private var query = ""

    static let width: CGFloat = 280
    static let rowHeight: CGFloat = 30
    static let listMaxHeight: CGFloat = 192

    private var content: ModelPickerListContent {
        ModelPickerListContent(models: model.models.filter { !(model.endpoint?.isOnDevice == true && $0.name == AppleOnDevice.modelID) }, selectedModel: selectedModel)
    }

    var body: some View {
        let content = content
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(content.title).font(.callout.weight(.medium))
                Spacer()
                Button {
                    Task { await model.refreshConnection() }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .accessibilityLabel("Refresh models")
                .help("Refresh models")
            }
            if content.options.count > 6 { TextField("Filter models", text: $query).workspaceField() }
            let shown = content.options.filter { query.isEmpty || $0.localizedStandardContains(query) }
            AppleProviderRows(model: model, selectedModel: selectedModel, forChip: forChip, query: query, dismiss: dismiss)
            if shown.isEmpty && model.endpoint?.isOnDevice != true && model.savedLocalEndpoint == nil {
                Text(query.isEmpty ? "No local server models available" : "No matching local server models")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.readableSecondary)
                    .padding(.vertical, 8)
            } else if !shown.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown, id: \.self) { name in
                            option(name)
                        }
                    }
                }
                .frame(height: Self.listHeight(for: shown))
            }
        }
        .padding(12)
        .frame(width: Self.width)
    }

    private func option(_ name: String) -> some View {
        let selected = name == content.selectedModel
        return Button { select(name) } label: {
            HStack {
                Text(verbatim: name)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 6).frame(height: Self.rowHeight)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(selected ? Text("Selected") : Text(""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("model-option-\(name)")
        .help(name)
    }

    /// Fixed-height rows keep the catalog compact; the list scrolls once it
    /// outgrows the cap.
    static func listHeight(for names: [String]) -> CGFloat {
        guard !names.isEmpty else { return 0 }
        return min(listMaxHeight, CGFloat(names.count) * (rowHeight + 2))
    }
}


/// Explicit routes are kept separate from server-supplied model IDs. The Apple
/// row is present even with no local server, and never sends to a network API.
struct AppleProviderRows: View {
    @ObservedObject var model: ChatViewModel
    let selectedModel: String
    let forChip: Bool
    var query = ""
    var dismiss: () -> Void = {}

    private var appleMatches: Bool {
        query.isEmpty || ModelPickerText.appleTitle.localizedStandardContains(query) || AppleOnDevice.modelID.localizedStandardContains(query)
    }

    var body: some View {
        if appleMatches {
            let available = AppleOnDevice.available
            let selected = model.endpoint?.isOnDevice == true && selectedModel == AppleOnDevice.modelID
            Button {
                dismiss()
                Task { await model.chooseAppleModel(forChip: forChip) }
            } label: {
                route(title: ModelPickerText.appleTitle,
                      detail: ModelPickerText.appleDetail(available: available) + (available && model.endpoint?.isOnDevice != true && model.endpoint != nil ? " Switches this workspace; your local server is saved." : ""), icon: "apple.logo", selected: selected)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(!model.canChooseProviderModel || !available)
            .accessibilityLabel(ModelPickerText.appleTitle)
            .accessibilityValue(selected ? "Selected" : available ? "Available on this Mac" : "Unavailable")
            .accessibilityIdentifier("model-option-apple-intelligence")
            .help(ModelPickerText.appleDetail(available: available))
        }
        if model.endpoint?.isOnDevice == true, let local = model.savedLocalEndpoint,
           query.isEmpty || "Local server".localizedStandardContains(query) || local.label.localizedStandardContains(query) {
            Button {
                dismiss()
                Task { await model.chooseSavedLocalProvider() }
            } label: {
                route(title: "Local server", detail: local.label, icon: "server.rack", selected: false)
            }
            .buttonStyle(WorkspaceButtonStyle())
            .disabled(!model.canChooseProviderModel)
            .accessibilityLabel("Return to local server")
            .accessibilityIdentifier("model-option-return-local-server")
            .help(local.label)
        }
    }

    private func route(title: String, detail: String, icon: String, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).frame(width: 18, height: 22).foregroundStyle(Color.readableSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 3)
            if selected { Image(systemName: "checkmark").padding(.top, 2) }
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(selected ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 8))
    }
}
