import SwiftUI

private struct WorkspaceActionKey: EnvironmentKey {
    static let defaultValue: (WorkspaceCommand) -> Void = { _ in }
}

extension EnvironmentValues {
    var runWorkspaceCommand: (WorkspaceCommand) -> Void {
        get { self[WorkspaceActionKey.self] }
        set { self[WorkspaceActionKey.self] = newValue }
    }
}

struct ShortcutList: View {
    let choices: [ShortcutChoice]
    @Binding var index: Int
    var maxRows: Int
    let pick: (ShortcutChoice) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(choices.enumerated()), id: \.element.id) { i, row in
                        Button { pick(row) } label: {
                            HStack(spacing: 11) {
                                icon(row).frame(width: 24, height: 24)
                                Text(verbatim: row.title).font(.system(size: 13, weight: .medium))
                                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                Text(verbatim: row.detail).font(.system(size: 12))
                                    .lineLimit(1).foregroundStyle(Color.readableSecondary)
                                Spacer(minLength: 0)
                                if index == i {
                                    Image(systemName: "return").font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Color.readableSecondary)
                                }
                            }
                            .padding(.horizontal, 10).frame(height: 37).contentShape(Rectangle())
                            .background(Color.primary.opacity(index == i ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(index == i ? .isSelected : [])
                        .onHover { if $0 { index = i } }.id(i)
                    }
                }
            }
            .frame(height: 37 * CGFloat(min(maxRows, choices.count)))
            .onChange(of: index) { i in proxy.scrollTo(i) }
            .onChange(of: choices.map(\.id)) { _ in proxy.scrollTo(0, anchor: .top) }
        }
    }

    @ViewBuilder private func icon(_ row: ShortcutChoice) -> some View {
        switch row.id {
        case .command(.chip): ChipmunkMark(size: 19, monochrome: true)
        case .command(.team): MiniChipsIcon(size: 18)
        case .command(.review): PullRequestIcon()
        case .plugin(let plugin): plugin.icon.scaleEffect(0.5)
        default: Image(systemName: row.icon).font(.system(size: 14, weight: .medium))
        }
    }

    static func move(_ index: Int, count: Int, forward: Bool) -> Int {
        count == 0 ? 0 : (index + (forward ? 1 : count - 1)) % count
    }
}

struct CommandPalette: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let codeFirst: Bool
    let surfaceBusy: Bool
    let prepareCode: (CodingPaletteAction) throws -> Void
    let perform: (WorkspaceCommand) -> Void
    @State private var query = ""
    @State private var category = PaletteCategory.all
    @State private var selected: PaletteAction?
    @State private var range: NSRange?
    @State private var focused = true
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(model: ChatViewModel, codeFirst: Bool = false, surfaceBusy: Bool = false,
         initialQuery: String = "", initialCategory: PaletteCategory = .all,
         prepareCode: @escaping (CodingPaletteAction) throws -> Void = { _ in throw ProjectProblem("Open Code first.") },
         perform: @escaping (WorkspaceCommand) -> Void) {
        self.model = model; self.work = model.coding; self.actions = model.projectActions
        self.codeFirst = codeFirst; self.surfaceBusy = surfaceBusy; self.prepareCode = prepareCode; self.perform = perform
        _query = State(initialValue: initialQuery); _category = State(initialValue: initialCategory)
    }

    private var choices: [PaletteRow] {
        let context = CodingPaletteContext(model: model, surfaceBusy: surfaceBusy)
        let catalog = PaletteCatalog.rows(context: context, workspaceBlocked: context.routingBlocked, streaming: model.isStreaming, codeFirst: codeFirst)
        return PaletteCatalog.search(catalog, query: query, category: category)
    }
    private var highlighted: PaletteRow? { choices.first { $0.id == selected } }

    var body: some View {
        let rows = choices
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(Color.readableSecondary)
                ComposerField(text: $query, selection: $range, focused: $focused, fontSize: 17, lines: 1...1,
                              label: "Search commands", onKey: handle)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("Search commands…").font(.system(size: 17)).foregroundStyle(Color.readablePlaceholder)
                                .allowsHitTesting(false)
                        }
                    }
                Button { dismiss() } label: { Text("esc") }.buttonStyle(ActionStyle(.quiet, compact: true))
                    .keyboardShortcut(.cancelAction).accessibilityLabel("Close command palette")
            }.padding(.horizontal, 8).padding(.top, 3)
            WorkspaceTabs(options: PaletteCategory.allCases, selection: $category, title: { $0.rawValue })
            HStack(spacing: 5) {
                Image(systemName: work.index == nil ? "folder" : "folder.fill").foregroundStyle(Color.readableSecondary)
                Text(verbatim: work.root?.url.lastPathComponent ?? "No project open")
                    .font(.caption.weight(.medium)).lineLimit(1)
                Spacer()
                Text("\(rows.count) \(rows.count == 1 ? "command" : "commands")").font(.caption).foregroundStyle(Color.readableSecondary)
            }.padding(.horizontal, 7)
            Divider()
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 25)).foregroundStyle(Color.readableSecondary)
                    Text("No matching commands").font(.headline)
                    Text("Try another term or choose All.").font(.callout).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(rows) { row in
                                Button { pick(row) } label: { rowLabel(row) }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selected == row.id ? .isSelected : [])
                                    .accessibilityHint(row.disabledReason ?? "Open this command")
                                    .onHover { if $0 { selected = row.id; issue = nil } }
                                    .id(row.id)
                            }
                        }.padding(.vertical, 2)
                    }
                    .onChange(of: selected) { id in if let id { proxy.scrollTo(id) } }
                    .onChange(of: rows.map(\.id)) { _ in if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) } }
                }
            }
            Divider()
            if let issue = issue ?? highlighted?.disabledReason {
                Label(issue, systemImage: "info.circle").font(.caption).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 7)
            } else {
                Text("Commands open tools or prepare drafts. Nothing is sent or run without review.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).padding(.horizontal, 7)
            }
            HStack {
                Text("↑ ↓  Navigate       ↩  Choose")
                Spacer()
                Text("⌘K")
            }.font(.caption).foregroundStyle(Color.readableSecondary).padding(.horizontal, 7)
        }
        .padding(14).frame(width: 620, height: 480)
        .onAppear(perform: resetSelection)
        .onChange(of: query) { _ in resetSelection() }
        .onChange(of: category) { _ in resetSelection() }
        .onChange(of: rows.map(\.id)) { ids in if selected.map(ids.contains) != true { resetSelection() } }
    }

    private func rowLabel(_ row: PaletteRow) -> some View {
        HStack(spacing: 11) {
            Image(systemName: row.icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(row.disabledReason == nil ? Color.warmAccent : Color.readableSecondary)
                .frame(width: 30, height: 30)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.title).font(.callout.weight(.medium)).lineLimit(1)
                    .foregroundStyle(row.disabledReason == nil ? Color.primary : Color.readableSecondary)
                Text(verbatim: row.detail).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
            }.layoutPriority(1)
            Spacer(minLength: 4)
            Text(row.category.rawValue).font(.caption2).foregroundStyle(Color.readableSecondary)
            if let shortcut = row.shortcut {
                Text(verbatim: shortcut).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.readableSecondary).frame(minWidth: 40, alignment: .trailing)
            }
            if row.disabledReason != nil {
                Image(systemName: "info.circle").foregroundStyle(Color.readableSecondary).font(.caption)
            } else if selected == row.id {
                Image(systemName: "return").foregroundStyle(Color.readableSecondary).font(.caption)
            } else {
                Color.clear.frame(width: 12)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6).contentShape(Rectangle())
        .background(Color.primary.opacity(selected == row.id ? 0.085 : 0), in: RoundedRectangle(cornerRadius: 9))
    }

    private func resetSelection() {
        let rows = choices
        selected = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? rows.first(where: { $0.disabledReason == nil })?.id ?? rows.first?.id : rows.first?.id
        issue = nil
    }
    private func pick(_ supplied: PaletteRow) {
        guard let row = choices.first(where: { $0.id == supplied.id }) else { return }
        selected = row.id
        guard row.disabledReason == nil else { issue = row.disabledReason; return }
        switch row.id {
        case .workspace(let action):
            dismiss()
            DispatchQueue.main.async { perform(action) }
        case .code(let action):
            do { try prepareCode(action); dismiss() }
            catch { issue = error.localizedDescription }
        }
    }
    private func handle(_ key: ComposerField.Key) -> Bool {
        switch key {
        case .previous, .next:
            let rows = choices
            guard !rows.isEmpty else { return true }
            let index = selected.flatMap { id in rows.firstIndex(where: { $0.id == id }) }
            let next = index.map { ($0 + (key == .next ? 1 : rows.count - 1)) % rows.count } ?? 0
            selected = rows[next].id; issue = nil
        case .accept, .tab:
            if let highlighted { pick(highlighted) }
        case .dismiss: dismiss()
        }
        return true
    }
}
