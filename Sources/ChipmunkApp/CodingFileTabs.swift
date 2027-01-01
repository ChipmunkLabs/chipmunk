import Foundation
import SwiftUI

/// Bounded local navigation metadata only. No source text, file handles,
/// executable commands or disclosure permission are retained in an open tab.
struct CodingFileTabs: Equatable, Sendable {
    static let capacity = 12
    static let maxPinned = capacity - 1
    static let closedLimit = 8

    struct Item: Identifiable, Equatable, Sendable {
        let id: String
        var pinned: Bool
        var available: Bool
        var change: ProjectEntry.Change?
        var location: CodingNavigationTrail.Location
        fileprivate var visit: UInt64

        var basename: String { ProjectFolderScope.rawPathParts(id).last ?? id }
        var pathKey: Data { CodingExactPath.key(id) }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pathKey == rhs.pathKey && lhs.pinned == rhs.pinned && lhs.available == rhs.available &&
                lhs.change == rhs.change && lhs.location == rhs.location && lhs.visit == rhs.visit
        }
    }

    private(set) var root: ProjectFolderScope?
    private(set) var snapshot: UUID?
    private(set) var items: [Item] = []
    private(set) var recentlyClosed: [CodingNavigationTrail.Location] = []
    private var sequence: UInt64 = 0
    var pinnedCount: Int { items.filter(\.pinned).count }

    func isCurrent(_ index: ProjectIndex) -> Bool { root == index.root && snapshot == index.snapshot }
    func item(_ path: String) -> Item? { items.first { CodingExactPath.same($0.id, path) } }

    mutating func reconcile(in index: ProjectIndex) {
        if root != index.root {
            items = []; recentlyClosed = []; sequence = 0
        }
        root = index.root; snapshot = index.snapshot
        let entries = Dictionary(index.entries.map { (CodingExactPath.key($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        for i in items.indices {
            let candidate = entries[items[i].pathKey]
            items[i].available = candidate != nil && ProjectFolderScope.permitted(items[i].id)
            items[i].change = candidate?.change
        }
    }

    /// Called only after a current source/diff has successfully opened.
    /// Pinning reserves at most eleven slots, leaving one for new reads.
    mutating func visit(_ entry: ProjectEntry, location: CodingNavigationTrail.Location, in index: ProjectIndex) throws {
        try validate(index)
        guard index.entries.contains(where: { CodingExactPath.same($0.id, entry.id) && $0 == entry }), CodingExactPath.same(location.path, entry.id), ProjectFolderScope.permitted(entry.id) else {
            throw ProjectProblem("Open an indexed file in this project.")
        }
        sequence &+= 1
        if let i = items.firstIndex(where: { CodingExactPath.same($0.id, entry.id) }) {
            items[i].available = true; items[i].change = entry.change; items[i].location = location; items[i].visit = sequence
        } else {
            if items.count >= Self.capacity {
                guard let victim = items.indices.filter({ !items[$0].pinned }).min(by: { items[$0].visit < items[$1].visit }) else {
                    throw ProjectProblem("Unpin a file to open another tab.")
                }
                rememberClosed(items.remove(at: victim).location)
            }
            items.append(Item(id: entry.id, pinned: false, available: true, change: entry.change, location: location, visit: sequence))
        }
        recentlyClosed.removeAll { CodingExactPath.same($0.path, entry.id) }
    }

    mutating func remember(_ location: CodingNavigationTrail.Location) {
        guard let i = items.firstIndex(where: { CodingExactPath.same($0.id, location.path) }) else { return }
        items[i].location = location
    }

    mutating func togglePin(_ path: String, in index: ProjectIndex) throws {
        try validate(index)
        guard let i = items.firstIndex(where: { CodingExactPath.same($0.id, path) }) else { throw ProjectProblem("This file tab is no longer open.") }
        guard items[i].pinned || pinnedCount < Self.maxPinned else {
            throw ProjectProblem("Keep one tab available for new files. Unpin another tab first.")
        }
        items[i].pinned.toggle()
    }

    /// Close exactly the supplied tab and return a neighboring available tab
    /// only when the active reader was closed. Never restore old file bytes.
    @discardableResult mutating func close(_ path: String, active: String?, in index: ProjectIndex) throws -> String? {
        try validate(index)
        guard let i = items.firstIndex(where: { CodingExactPath.same($0.id, path) }) else { throw ProjectProblem("This file tab is no longer open.") }
        rememberClosed(items.remove(at: i).location)
        guard CodingExactPath.same(active, path) else { return active }
        return items.dropFirst(i).first(where: \.available)?.id ?? items.prefix(i).last(where: \.available)?.id
    }

    mutating func closeOtherUnpinned(keeping path: String, in index: ProjectIndex) throws {
        try validate(index)
        guard items.contains(where: { CodingExactPath.same($0.id, path) }) else { throw ProjectProblem("This file tab is no longer open.") }
        let closing = items.filter { !CodingExactPath.same($0.id, path) && !$0.pinned }
        items.removeAll { !CodingExactPath.same($0.id, path) && !$0.pinned }
        for item in closing { rememberClosed(item.location) }
    }

    func destination(from active: String?, forward: Bool) -> String? {
        let available = items.filter(\.available).map(\.id)
        guard !available.isEmpty else { return nil }
        guard let active, let i = available.firstIndex(where: { CodingExactPath.same($0, active) }) else { return forward ? available.first : available.last }
        guard available.count > 1 else { return nil }
        return available[(i + (forward ? 1 : available.count - 1)) % available.count]
    }

    func reopenCandidate(in index: ProjectIndex) -> CodingNavigationTrail.Location? {
        guard isCurrent(index) else { return nil }
        return recentlyClosed.first { location in
            ProjectFolderScope.permitted(location.path) &&
            index.entries.contains { CodingExactPath.same($0.id, location.path) } && !items.contains { CodingExactPath.same($0.id, location.path) }
        }
    }

    /// Disambiguate identical basenames with the shortest unique parent
    /// suffix, keeping the full relative path available for accessibility.
    func label(_ item: Item) -> (name: String, parent: String?) {
        let name = item.basename
        let collisions = items.filter { $0.basename == name && !CodingExactPath.same($0.id, item.id) }
        guard !collisions.isEmpty else { return (name, nil) }
        let parts = ProjectFolderScope.rawPathParts(item.id).dropLast().map { $0 }
        if collisions.contains(where: { other in
            Array(ProjectFolderScope.rawPathParts(other.id).dropLast().map { $0 }) == parts
        }) { return (name, "UTF-8 ID " + CodingExactPath.detail(item.id)) }
        if parts.isEmpty { return (name, "Project root") }
        for length in 1...parts.count {
            let suffix = Array(parts.suffix(length))
            let duplicate = collisions.contains { other in
                Array(ProjectFolderScope.rawPathParts(other.id).dropLast().map { $0 }.suffix(length)) == suffix
            }
            if !duplicate { return (name, suffix.joined(separator: "/")) }
        }
        return (name, parts.joined(separator: "/"))
    }

    private mutating func rememberClosed(_ location: CodingNavigationTrail.Location) {
        recentlyClosed.removeAll { CodingExactPath.same($0.path, location.path) }
        recentlyClosed.insert(location, at: 0)
        if recentlyClosed.count > Self.closedLimit { recentlyClosed.removeLast(recentlyClosed.count - Self.closedLimit) }
    }

    private func validate(_ index: ProjectIndex) throws {
        guard isCurrent(index) else { throw ProjectProblem("The project index changed. Reopen the file tab.") }
    }
}

struct CodingFileTabsBar: View {
    let tabs: CodingFileTabs
    let currentPath: String?
    let allowNavigate: Bool
    let open: (String) -> Void
    let close: (String) -> Void
    let togglePin: (String) -> Void
    let closeOthers: () -> Void
    let reopen: () -> Void
    let previous: () -> Void
    let next: () -> Void
    let canReopen: Bool

    var body: some View {
        HStack(spacing: 3) {
            Button(action: previous) { Image(systemName: "chevron.left").frame(width: 21, height: 29) }
                .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut("[", modifiers: [.command, .option])
                .accessibilityLabel("Previous file tab").help("Previous file tab (⌥⌘[)")
                .disabled(!allowNavigate || tabs.destination(from: currentPath, forward: false) == nil)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(tabs.items, id: \.pathKey) { item in
                            tabView(item).id(item.pathKey)
                        }
                    }.padding(.vertical, 3)
                }
                .onAppear { if let key = CodingExactPath.optionalKey(currentPath) { proxy.scrollTo(key) } }
                .onChange(of: CodingExactPath.optionalKey(currentPath)) { key in if let key { proxy.scrollTo(key) } }
                .onChange(of: tabs.items.map(\.pathKey)) { _ in if let key = CodingExactPath.optionalKey(currentPath) { proxy.scrollTo(key) } }
            }
            Button(action: next) { Image(systemName: "chevron.right").frame(width: 21, height: 29) }
                .buttonStyle(WorkspaceButtonStyle()).keyboardShortcut("]", modifiers: [.command, .option])
                .accessibilityLabel("Next file tab").help("Next file tab (⌥⌘])")
                .disabled(!allowNavigate || tabs.destination(from: currentPath, forward: true) == nil)
            Menu {
                if let currentPath, let item = tabs.item(currentPath) {
                    Button(item.pinned ? "Unpin current tab" : "Pin current tab") { togglePin(item.id) }
                        .disabled(!item.pinned && tabs.pinnedCount >= CodingFileTabs.maxPinned)
                    Button("Close current tab") { close(item.id) }
                    Button("Close other unpinned tabs", action: closeOthers)
                        .disabled(!tabs.items.contains { !CodingExactPath.same($0.id, currentPath) && !$0.pinned })
                    Divider()
                }
                Button("Reopen last closed file", action: reopen).disabled(!canReopen)
            } label: {
                Image(systemName: "ellipsis").font(.callout.weight(.medium)).frame(width: 22, height: 29)
            }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("File tab options").disabled(!allowNavigate)
        }.padding(.horizontal, 5)
            .background(Color.primary.opacity(0.035)).overlay(alignment: .bottom) { Divider() }
    }

    private func tabView(_ item: CodingFileTabs.Item) -> some View {
        let label = tabs.label(item), active = CodingExactPath.same(currentPath, item.id)
        return HStack(spacing: 3) {
            Button { open(item.id) } label: {
                HStack(spacing: 5) {
                    Image(systemName: item.pinned ? "pin.fill" : item.available ? "doc.text" : "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(item.pinned ? Color.warmAccent : item.available ? Color.readableSecondary : Color.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: label.name).font(.caption.weight(active ? .semibold : .medium)).lineLimit(1)
                        if let parent = label.parent {
                            Text(verbatim: parent).font(.caption2).foregroundStyle(Color.readableSecondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    if let change = item.change {
                        Circle().fill(change == .deleted || change == .conflicted ? Color.orange : Color.warmAccent)
                            .frame(width: 5, height: 5).accessibilityLabel(change.rawValue)
                    }
                }.padding(.leading, 7).padding(.vertical, 3).frame(minHeight: 29).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!allowNavigate || !item.available)
                .accessibilityLabel(item.id + (item.pinned ? ", pinned" : "") + (item.available ? "" : ", unavailable"))
                .accessibilityAddTraits(active ? .isSelected : [])
                .help(item.id + (item.available ? "" : " · Not in current index"))
            Button { close(item.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).frame(width: 20, height: 24)
                    .foregroundStyle(Color.readableSecondary)
            }.buttonStyle(WorkspaceButtonStyle()).disabled(!allowNavigate)
                .accessibilityLabel("Close " + item.id).help("Close file tab")
                .padding(.trailing, 3)
        }.background(Color.primary.opacity(active ? 0.10 : 0.035), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? Color.warmAccent.opacity(0.7) : Color.primary.opacity(0.06), lineWidth: 1))
            .contextMenu {
                Button(item.pinned ? "Unpin tab" : "Pin tab") { togglePin(item.id) }
                    .disabled(!allowNavigate || (!item.pinned && tabs.pinnedCount >= CodingFileTabs.maxPinned))
                Button("Close tab") { close(item.id) }.disabled(!allowNavigate)
            }
    }
}
