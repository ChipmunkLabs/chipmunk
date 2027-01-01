import SwiftUI
import ChipmunkCore

struct ModelControl: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.workspaceTheme) private var theme
    @State private var expanded = false
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var stagedDiscovery: ModelDiscoveryStamp?
    @State private var stagedSettings = false
    @State private var discovery: ModelDiscoveryStamp?
    @State private var discoverySelection: (stamp: ModelDiscoveryStamp, selection: ModelDiscoveryStamp.Selection)?
    @State private var discoveryChanged = false
    @State private var discoveryInvalidated = false

    @State private var query = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var levels: [String] { model.selectedModelInfo?.effortLevels ?? [] }

    private func label(_ level: String) -> String {
        switch level {
        case "xhigh": return "Extra high"
        default: return level.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ").capitalized
        }
    }

    private var summary: String {
        guard let effort = model.selectedEffort else { return name }
        return "\(name) · \(label(effort))"
    }

    private var name: String {
        ModelPickerText.regularTitle(selectedModel: model.selectedModel)
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 4) {
                if model.endpoint == nil {
                    Image(systemName: "cpu").font(.caption)
                    Text(name)
                } else {
                    if !model.selectedModel.isEmpty && model.selectedModelInfo == nil && !model.discoveringModels {
                        Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.orange)
                            .accessibilityHidden(true)
                    }
                    Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 205).fixedSize(horizontal: true, vertical: false)
                    if let effort = model.selectedEffort {
                        Text(label(effort)).foregroundStyle(Color.readableSecondary)
                            .lineLimit(1).frame(maxWidth: 90).fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.83))
            .padding(.horizontal, 8).frame(height: 30)
            .background(Color.primary.opacity(expanded ? 0.09 : 0), in: Capsule())
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 15))
        .disabled(!model.canChooseProviderModel)
        .onChange(of: model.canChooseProviderModel) { enabled in
            if !enabled { expanded = false }
        }
        .help(model.endpoint == nil
              ? "Choose Apple Intelligence or configure a local server in Settings → Local models."
              : summary)
        .accessibilityLabel(levels.isEmpty ? "Model" : "Model and effort")
        .accessibilityValue(model.endpoint == nil ? "Choose a model" : summary)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            effortPanel
        }
        .sheet(item: $discovery, onDismiss: finishDiscovery) { stamp in
            LocalServerDiscoveryView(selectionLabel: stamp.label, select: { row in
                guard stamp.current(model: model), let selection = stamp.selection(row) else {
                    discoveryInvalidated = true; return
                }
                discoverySelection = (stamp, selection)
            })
        }
        .alert("Local model setup changed", isPresented: $discoveryChanged) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The selected chat or model route changed while discovery was open. Open the model picker again; no provider was changed by this selection.")
        }
    }

    private var effortPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            modelList
            Divider()
            VStack(spacing: 4) {
                let selected = model.selectedEffort.flatMap { levels.firstIndex(of: $0) }
                HStack {
                    Text("Effort").font(.callout)
                    Spacer()
                    Text(model.selectedEffort.map(label) ?? "Unavailable").font(.callout.weight(.semibold))
                        .foregroundStyle(selected == nil ? Color.readableSecondary : theme.color)
                        .lineLimit(1)
                }
                if let selected, levels.count > 1 {
                    track(levels: levels, index: selected)
                } else {
                    Slider(value: .constant(0.5), in: 0...1).disabled(true).tint(.gray)
                        .frame(height: 26).accessibilityLabel("Reasoning effort")
                        .accessibilityValue(selected == nil ? "Unavailable" : "Fixed")
                        .help("This model doesn’t offer adjustable effort.")
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(12).frame(width: 290)
        .onDisappear { query = ""; finishSetupHandoff() }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.selectedEffort)
    }

    private var modelList: some View {
        let localItems = model.models.filter { !(model.endpoint?.isOnDevice == true && $0.name == AppleOnDevice.modelID) }
        let items = localItems.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Local models").font(.callout.weight(.medium))
                Spacer()
                Button {
                    Task { await model.refreshConnection() }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Refresh models")
            }
            if let message = model.localCatalogMessage {
                Label { Text(verbatim: message).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "info.circle")
                }.font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if localItems.count > 6 { TextField("Filter models", text: $query).workspaceField() }
            AppleProviderRows(model: model, selectedModel: model.selectedModel, forChip: false, query: query) { expanded = false }
            if items.isEmpty && model.endpoint?.isOnDevice != true {
                Text(query.isEmpty ? "No local server models available" : "No matching local server models").foregroundStyle(.secondary)
            } else if !items.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items) { item in
                            Button {
                                expanded = false
                                model.selectedModel = item.name
                            } label: {
                                HStack {
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if item.name.utf8.elementsEqual(model.selectedModel.utf8) { Image(systemName: "checkmark") }
                                }
                                .padding(.horizontal, 9).frame(height: 32)
                                .background(Color.primary.opacity(item.name.utf8.elementsEqual(model.selectedModel.utf8) ? 0.065 : 0), in: RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(WorkspaceButtonStyle()).help(item.name)
                        }
                    }
                }.frame(height: min(226, CGFloat(items.count) * 34))
            }
            Divider()
            ModelControlSetupRows(enabled: model.canChooseProviderModel, settings: {
                guard model.canChooseProviderModel, stagedDiscovery == nil else { return }
                stagedSettings = true; expanded = false
            }, discover: {
                guard model.canChooseProviderModel, discovery == nil, stagedDiscovery == nil, !stagedSettings else { return }
                discoverySelection = nil; discoveryChanged = false; discoveryInvalidated = false
                stagedDiscovery = ModelDiscoveryStamp(model: model); expanded = false
            })
        }
    }

    /// Open the next presentation only after the popover disappeared;
    /// choosing a setup row must not race a still-presented model picker.
    private func finishSetupHandoff() {
        let settings = stagedSettings, stamp = stagedDiscovery
        stagedSettings = false; stagedDiscovery = nil
        guard settings || stamp != nil else { return }
        Task { @MainActor in
            guard !expanded, model.canChooseProviderModel else { return }
            if settings { navigate(.models); return }
            guard let stamp, stamp.current(model: model), discovery == nil else { discoveryChanged = true; return }
            discovery = stamp
        }
    }

    private func finishDiscovery() {
        if discoveryInvalidated {
            discoveryInvalidated = false; discoverySelection = nil; discoveryChanged = true
            return
        }
        guard let reviewed = discoverySelection else { return }
        discoverySelection = nil
        guard reviewed.stamp.current(model: model) else { discoveryChanged = true; return }
        switch reviewed.selection {
        case .connect(let endpoint):
            Task { @MainActor in
                guard reviewed.stamp.current(model: model), model.endpoint == nil, model.savedLocalEndpoint == nil else {
                    discoveryChanged = true; return
                }
                await model.applyEndpoint(endpoint)
            }
        case .settings(let address):
            _ = MessageClipboard.copy(address); navigate(.models)
        }
    }

    private func track(levels: [String], index: Int) -> some View {
        let last = levels.count - 1
        func select(_ target: Int) {
            model.selectEffort(levels[max(0, min(last, target))])
        }
        return GeometryReader { geometry in
            let step = max(1, geometry.size.width - 18) / CGFloat(last)
            let position = CGFloat(index) * step
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.13)).frame(height: 5)
                Capsule().fill(theme.color).frame(width: position + 9, height: 5)
                ForEach(levels.indices, id: \.self) { tick in
                    Circle().fill(tick <= index ? theme.color : Color.primary.opacity(0.28))
                        .frame(width: 7, height: 7).offset(x: 5.5 + CGFloat(tick) * step)
                }
                Circle().fill(theme.color).frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1).offset(x: position)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                select(Int(((event.location.x - 9) / step).rounded()))
            })
        }
        .frame(height: 26)
        .accessibilityRepresentation {
            Slider(value: Binding(get: { Double(index) }, set: { select(Int($0)) }),
                   in: 0...Double(last), step: 1) { Text("Reasoning effort") }
                .accessibilityValue(label(levels[index]))
        }
    }
}
