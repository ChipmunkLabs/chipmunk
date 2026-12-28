import SwiftUI

struct ModelControl: View {
    @ObservedObject var model: ChatViewModel
    @Environment(\.workspaceTheme) private var theme
    @State private var expanded = false
    @State private var showingModels = false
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
        model.selectedModel.isEmpty ? "Choose model" : model.selectedModel
    }

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 4) {
                if model.endpoint == nil {
                    Image(systemName: "lock").font(.caption)
                    Text("Model")
                } else {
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
        .disabled(!model.canPickModel)
        .onChange(of: model.canPickModel) { enabled in
            if !enabled { showingModels = false; expanded = false }
        }
        .help(model.endpoint == nil
              ? "To choose a model, set a custom provider in Settings → Local API."
              : summary)
        .accessibilityLabel(levels.isEmpty ? "Model" : "Model and effort")
        .accessibilityValue(model.endpoint == nil ? "Requires a custom local API" : summary)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            effortPanel
        }
    }

    private var effortPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showingModels.toggle() } label: {
                HStack(spacing: 9) {
                    ChipmunkMark(size: 22)
                    Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9).frame(height: 36)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(WorkspaceButtonStyle(radius: 10))
            .accessibilityLabel("Choose model").accessibilityValue(name)
            .help(name)
            .popover(isPresented: $showingModels, arrowEdge: .leading) { modelList }
            if let effort = model.selectedEffort, let index = levels.firstIndex(of: effort) {
                VStack(spacing: 4) {
                    HStack {
                        Text("Effort").font(.callout)
                        Spacer()
                        Text(label(effort)).font(.callout.weight(.semibold)).foregroundStyle(theme.color)
                            .lineLimit(1)
                    }
                    if levels.count > 1 { track(levels: levels, index: index) }
                }
                .padding(.horizontal, 6)
            } else if levels.isEmpty {
                VStack(spacing: 4) {
                    HStack {
                        Text("Effort").font(.callout)
                        Spacer()
                        Text("Unavailable").font(.callout.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    track(levels: ["low", "medium", "high"], index: 0)
                        .grayscale(1)
                        .opacity(0.45)
                        .disabled(true)
                        .accessibilityValue("Unavailable for this model")
                        .help("This model does not advertise effort levels.")
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(10).frame(width: 260)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.selectedEffort)
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Local models").font(.callout.weight(.medium))
                Spacer()
                Button {
                    Task { await model.refreshConnection() }
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Refresh models")
            }
            if model.models.isEmpty {
                Text("No models available").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.models) { item in
                            Button {
                                showingModels = false
                                expanded = false
                                model.selectedModel = item.name
                            } label: {
                                HStack {
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if item.name == model.selectedModel { Image(systemName: "checkmark") }
                                }
                                .padding(.horizontal, 6).frame(height: 30)
                            }
                            .buttonStyle(WorkspaceButtonStyle()).help(item.name)
                        }
                    }
                }.frame(height: min(192, CGFloat(model.models.count) * 32))
            }
        }
        .padding(12).frame(width: 280)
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
