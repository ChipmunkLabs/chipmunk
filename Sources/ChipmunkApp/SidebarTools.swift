import SwiftUI
import UniformTypeIdentifiers

/// Only optional destinations can be moved. Keep the preference independent
/// of display names, fixed actions, chat pins and the current window's page.
enum SidebarTool: String, CaseIterable, Hashable {
    case artifacts, plugins, review, schedule, code, scratch, macLink, stats, activity

    var page: WorkspacePage {
        switch self {
        case .artifacts: return .artifacts
        case .plugins: return .plugins
        case .review: return .review
        case .schedule: return .schedule
        case .code: return .code
        case .scratch: return .scratch
        case .macLink: return .macLink
        case .stats: return .stats
        case .activity: return .activity
        }
    }

    var detail: String {
        switch self {
        case .artifacts: return "Documents, checklists and code"
        case .plugins: return "Search connected apps"
        case .review: return "Inspect pull requests and diffs"
        case .schedule: return "Tasks and results"
        case .code: return "Edit local files and run checks"
        case .scratch: return "Edit by voice or text"
        case .macLink: return "Continue on another Mac"
        case .stats: return "Usage, tokens and daily limits"
        case .activity: return "Reviews, tasks and work history"
        }
    }
}

struct SidebarPins: RawRepresentable, Equatable {
    // Keep the original storage key: old comma-separated pinned arrays migrate
    // without losing the existing visible tools or their order.
    static let key = "sidebar.pinnedTools.v1"
    static let fixed: [WorkspacePage] = [.chat, .chip, .miniChips]
    private(set) var order: [SidebarTool]
    private var visible: Set<SidebarTool>

    var pinned: [SidebarTool] { order.filter { visible.contains($0) } }
    var more: [SidebarTool] { order.filter { !visible.contains($0) } }
    // A fully pinned sidebar still needs access to Customize sidebar.
    var showsMore: Bool { true }
    var rawValue: String {
        "v2|" + order.map(\.rawValue).joined(separator: ",") + "|" + pinned.map(\.rawValue).joined(separator: ",")
    }

    init() { order = SidebarTool.allCases; visible = [.artifacts] }

    init(rawValue: String) {
        func tools(_ text: String) -> [SidebarTool] {
            var seen = Set<SidebarTool>()
            return text.split(separator: ",").compactMap { SidebarTool(rawValue: String($0)) }
                .filter { seen.insert($0).inserted }
        }
        let pieces = rawValue.split(separator: "|", omittingEmptySubsequences: false)
        if pieces.count == 3 && pieces[0] == "v2" {
            let saved = tools(String(pieces[1]))
            order = saved + SidebarTool.allCases.filter { !saved.contains($0) }
            visible = Set(tools(String(pieces[2])))
        } else {
            let saved = tools(rawValue)
            order = saved + SidebarTool.allCases.filter { !saved.contains($0) }
            visible = Set(saved)
        }
    }

    func contains(_ tool: SidebarTool) -> Bool { visible.contains(tool) }
    mutating func pin(_ tool: SidebarTool) { visible.insert(tool) }
    mutating func unpin(_ tool: SidebarTool) { visible.remove(tool) }
    mutating func setVisible(_ value: Bool, tool: SidebarTool) {
        if value { pin(tool) } else { unpin(tool) }
    }

    func canMove(_ tool: SidebarTool, by offset: Int) -> Bool {
        guard offset == -1 || offset == 1, let index = order.firstIndex(of: tool) else { return false }
        return order.indices.contains(index + offset)
    }
    mutating func move(_ tool: SidebarTool, by offset: Int) {
        guard canMove(tool, by: offset), let index = order.firstIndex(of: tool) else { return }
        order.swapAt(index, index + offset)
    }
    mutating func move(_ tool: SidebarTool, to target: SidebarTool) {
        guard let from = order.firstIndex(of: tool), let to = order.firstIndex(of: target), from != to else { return }
        order.remove(at: from)
        order.insert(tool, at: to)
    }
}

struct SidebarTools: View {
    @ObservedObject var model: ChatViewModel
    let page: WorkspacePage
    let open: (WorkspacePage) -> Void
    let newChat: () -> Void
    @AppStorage(SidebarPins.key) private var pins = SidebarPins()
    @State private var showingMore = false
    @State private var customizing = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 1) {
            ForEach(SidebarPins.fixed, id: \.self) { item in row(item) }
            if customizing {
                SidebarCustomize(pins: $pins, done: closeMore)
                    .padding(.top, 4)
                    .onExitCommand { closeMore() }
            } else {
                ForEach(pins.pinned, id: \.self) { tool in row(tool.page) }
                if pins.showsMore { moreButton }
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.9) : Color.black.opacity(0.83))
        .padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 8)
        .onChange(of: page) { _ in closeMore() }
    }

    private func row(_ item: WorkspacePage) -> some View {
        let current = item != .chat && page == item
        return Button {
            if item == .chat { newChat() } else { open(item) }
        } label: {
            HStack(spacing: 10) {
                item.icon.frame(width: 18).accessibilityHidden(true)
                Text(item.rawValue).lineLimit(1)
                Spacer(minLength: 2)
                if item == .chat {
                    Text("⌘N").font(.caption).foregroundStyle(.secondary)
                } else {
                    ToolActivity(model: model, page: item)
                }
            }
            .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            .background(Color.primary.opacity(current ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 8))
        .accessibilityAddTraits(current ? .isSelected : [])
        .disabled(item == .chat && model.isStreaming)
    }

    private func closeMore() { showingMore = false; customizing = false }

    private var moreButton: some View {
        let tools = pins.more
        let current = tools.contains { $0.page == page }
        return Button {
            if showingMore { closeMore() } else { customizing = false; showingMore = true }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "ellipsis.circle").frame(width: 18).accessibilityHidden(true)
                Text("More")
                Spacer(minLength: 1)
                if current {
                    Text(page.rawValue).font(.caption).lineLimit(1).truncationMode(.tail)
                        .foregroundStyle(Color.readableSecondary)
                }
                if let active = model.workspaceGeneration, tools.contains(where: { $0.page == active }) {
                    ProgressView().controlSize(.small).accessibilityLabel("Working")
                } else if tools.contains(.schedule) {
                    ScheduleBadge(book: model.schedule)
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
            .background(Color.primary.opacity(showingMore || current ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 8))
        .accessibilityValue(showingMore ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("sidebar-more")
        .help("More tools and sidebar customization")
        .popover(isPresented: $showingMore, arrowEdge: .trailing) {
            SidebarMore(model: model, tools: tools, page: page, choose: { tool in
                closeMore(); open(tool.page)
            }, customize: {
                // Dismissing the overflow popover does not end customization.
                showingMore = false
                customizing = true
            }).onExitCommand { showingMore = false }
        }
    }
}

private struct ToolActivity: View {
    @ObservedObject var model: ChatViewModel
    let page: WorkspacePage
    var body: some View {
        if model.workspaceGeneration == page {
            ProgressView().controlSize(.small).accessibilityLabel("Working")
        } else if page == .schedule {
            ScheduleBadge(book: model.schedule)
        }
    }
}

/// The normal overflow menu does not change sidebar preferences. It only
/// opens currently hidden destinations, or switches to explicit customization.
struct SidebarMore: View {
    @ObservedObject var model: ChatViewModel
    let tools: [SidebarTool]
    let page: WorkspacePage
    let choose: (SidebarTool) -> Void
    let customize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(tools, id: \.self) { tool in
                let current = page == tool.page
                Button { choose(tool) } label: {
                    HStack(spacing: 10) {
                        tool.page.icon.font(.system(size: 15, weight: .medium))
                            .frame(width: 24).accessibilityHidden(true)
                        Text(tool.page.rawValue).font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 4)
                        ToolActivity(model: model, page: tool.page)
                    }
                    .padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
                    .background(Color.primary.opacity(current ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(WorkspaceButtonStyle(radius: 8))
                .accessibilityHint(tool.detail)
                .accessibilityAddTraits(current ? .isSelected : [])
                .accessibilityIdentifier("sidebar-more-\(tool.rawValue)")
            }
            if !tools.isEmpty { Divider().padding(.vertical, 5) }
            Button(action: customize) {
                HStack(spacing: 10) {
                    Image(systemName: "sidebar.left").frame(width: 24).accessibilityHidden(true)
                    Text("Customize sidebar").font(.system(size: 13, weight: .medium))
                    Spacer()
                }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(WorkspaceButtonStyle(radius: 8))
                .accessibilityIdentifier("sidebar-customize")
        }.foregroundStyle(Color.primary).padding(7).frame(width: 250)
    }
}

/// All optional tools stay in one persisted order whether shown or hidden.
/// Drag tokens are scoped to this panel and process; untrusted text or file
/// drags cannot mutate the order. Keyboard buttons perform the same moves.
struct SidebarCustomize: View {
    @Binding var pins: SidebarPins
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: DragToken?
    private struct DragToken { let id = UUID(); let tool: SidebarTool }
    private static let dragType = UTType(exportedAs: "app.chipmunk.sidebar-reorder", conformingTo: .data)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Text("Customize sidebar").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 2)
                Button("Done", action: done).buttonStyle(ActionStyle(.primary, compact: true))
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("sidebar-customize-done")
            }.padding(.horizontal, 5)
            Text("Choose the tools to show and drag to reorder them.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(pins.order, id: \.self) { tool in customizeRow(tool) }
                }
            }.frame(maxHeight: CGFloat(pins.order.count) * 31 - 2)
                .accessibilityLabel("Sidebar tools")
            Divider()
            Text("New chat, Chip and MiniChips always stay at the top.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityIdentifier("sidebar-customize-inline")
        .onDisappear { drag = nil }
    }

    private func customizeRow(_ tool: SidebarTool) -> some View {
        HStack(spacing: 3) {
            Toggle(isOn: Binding(get: { pins.contains(tool) }, set: { visible in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { pins.setVisible(visible, tool: tool) }
            })) {
                HStack(spacing: 5) {
                    tool.page.icon.frame(width: 16).accessibilityHidden(true)
                    Text(tool.page.rawValue).lineLimit(1)
                }
            }.toggleStyle(.checkbox)
                .accessibilityLabel("Show \(tool.page.rawValue) in sidebar")
                .accessibilityIdentifier("sidebar-show-\(tool.rawValue)")
            Spacer(minLength: 1)
            moveButton(tool, by: -1)
            moveButton(tool, by: 1)
            Image(systemName: "line.3.horizontal").font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.readableSecondary).frame(width: 19, height: 25).contentShape(Rectangle())
                .onDrag { dragProvider(tool) }
                .help("Drag \(tool.page.rawValue) to change its position")
                .accessibilityHidden(true)
        }
        .font(.system(size: 12)).padding(.horizontal, 2).frame(height: 29).contentShape(Rectangle())
        .onDrop(of: [Self.dragType], isTargeted: nil) { items in accept(items, target: tool) }
    }

    private func moveButton(_ tool: SidebarTool, by position: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { pins.move(tool, by: position) }
        } label: {
            Image(systemName: position < 0 ? "chevron.up" : "chevron.down")
                .font(.system(size: 9, weight: .medium)).frame(width: 17, height: 24).contentShape(Rectangle())
                .foregroundStyle(Color.readableSecondary)
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 5)).disabled(!pins.canMove(tool, by: position))
        .accessibilityLabel("Move \(tool.page.rawValue) \(position < 0 ? "up" : "down")")
        .accessibilityIdentifier("sidebar-move-\(tool.rawValue)-\(position < 0 ? "up" : "down")")
    }

    private func dragProvider(_ tool: SidebarTool) -> NSItemProvider {
        let token = DragToken(tool: tool)
        drag = token
        let provider = NSItemProvider()
        let payload = Data(token.id.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: Self.dragType.identifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }

    private func accept(_ items: [NSItemProvider], target: SidebarTool) -> Bool {
        guard let token = drag, token.tool != target, items.count == 1, let provider = items.first,
              provider.hasItemConformingToTypeIdentifier(Self.dragType.identifier) else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: Self.dragType.identifier) { data, _ in
            guard let data, data == Data(token.id.uuidString.utf8) else { return }
            Task { @MainActor in
                guard drag?.id == token.id else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { pins.move(token.tool, to: target) }
                drag = nil
            }
        }
        return true
    }
}
