import SwiftUI

/// A read-only projection of the authenticated catalog plus this device's
/// own draft references. No inbox row itself is a host mutation or grant.
struct CompanionInboxIndex {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", attention = "Review", unread = "Unread", shared = "Shared", running = "Running", drafts = "Drafts", history = "History"
        var id: String { rawValue }
    }

    enum Group: Int, CaseIterable, Identifiable {
        case attention, unread, shared, running, drafts, history
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .attention: return "Needs attention"
            case .unread: return "Unread results"
            case .shared: return "Live shares with this device"
            case .running: return "In progress"
            case .drafts: return "Drafts on this device"
            case .history: return "Previous results"
            }
        }
    }

    struct Row: Identifiable, Equatable {
        let entry: SyncEntry
        let draft: Bool
        var id: String { entry.id }
        var liveShare: Bool { entry.ref.isReadOnlyCodingShare }
        var requiresAttention: Bool {
            !liveShare && (entry.flags.contains(.waiting) || (entry.flags.contains(.failed) && entry.flags.contains(.unread)))
        }
        var primaryGroup: Group {
            if liveShare { return .shared }
            if requiresAttention { return .attention }
            if entry.flags.contains(.unread) { return .unread }
            if entry.flags.contains(.running) { return .running }
            if draft { return .drafts }
            return .history
        }
        func matches(_ filter: Filter) -> Bool {
            switch filter {
            case .all: return true
            case .attention: return requiresAttention
            case .unread: return !liveShare && entry.flags.contains(.unread)
            case .shared: return liveShare
            case .running: return !liveShare && entry.flags.contains(.running)
            case .drafts: return draft
            case .history: return entry.ref.area == .inbox && !entry.flags.contains(.running)
            }
        }
    }

    let rows: [Row]

    init(catalog: SyncCatalog, drafts: [SyncRef]) {
        let local = Set(drafts.filter(\.acceptsLocalDraft))
        var seen = Set<SyncRef>()
        var items: [Row] = []
        let hasExactRunningCheck = catalog.entries.contains {
            $0.ref.area == .code && $0.ref.id.hasPrefix("activity:") && $0.flags.contains(.running)
        }
        for entry in catalog.entries {
            // The specific receipt is a better running-task destination than
            // the general Code dashboard. Do not duplicate it in the Inbox.
            if hasExactRunningCheck && entry.ref == SyncRef(area: .code, id: "main") && !local.contains(entry.ref) { continue }
            guard entry.ref.isReadOnlyCodingShare || entry.ref.area == .inbox || local.contains(entry.ref) ||
                  entry.flags.contains(.waiting) || entry.flags.contains(.unread) || entry.flags.contains(.running) else { continue }
            guard seen.insert(entry.ref).inserted else { continue }
            items.append(Row(entry: entry, draft: local.contains(entry.ref)))
        }
        // A locally written draft may not be in the bounded offline
        // catalog. Preserve its exact opaque ref but don't guess its title.
        for ref in local where seen.insert(ref).inserted {
            items.append(Row(entry: SyncEntry(ref: ref, title: "Local draft", subtitle: ref.area.title), draft: true))
        }
        rows = items.sorted {
            if $0.primaryGroup != $1.primaryGroup { return $0.primaryGroup.rawValue < $1.primaryGroup.rawValue }
            let lhs = $0.entry.date ?? .distantPast, rhs = $1.entry.date ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            return $0.id < $1.id
        }
    }

    var badgeCount: Int { rows.filter { !$0.liveShare && ($0.requiresAttention || $0.entry.flags.contains(.unread)) }.count }

    func visible(_ filter: Filter, query: String = "") -> [Row] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter {
            $0.matches(filter) && (query.isEmpty || [$0.entry.title, $0.entry.subtitle, $0.entry.ref.area.title].contains {
                $0.localizedCaseInsensitiveContains(query)
            })
        }
    }
}

struct CompanionInbox: View {
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var filter = CompanionInboxIndex.Filter.all
    @State private var search = ""

    private var index: CompanionInboxIndex {
        CompanionInboxIndex(catalog: client.catalog, drafts: client.draftReferences)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                header
                searchField
                filters
                if client.pending != nil && filter == .all && search.isEmpty {
                    Button { navigation.openRecovery() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.badge.exclamationmark").font(.title3)
                                .foregroundStyle(Color.companionAccent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Unconfirmed action").font(.headline)
                                Text("Check the original receipt in Recovery.").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                    }.buttonStyle(.plain).accessibilityIdentifier("inbox-recovery")
                }
                results
            }.companionPage()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.companionPaper.ignoresSafeArea())
        .refreshable { await client.retryConnection() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Inbox").font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Task { await client.retryConnection() }
                } label: {
                    Label("Refresh Inbox", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly).font(.title3)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.borderless).disabled(client.busy || client.loading)
                    .accessibilityIdentifier("inbox-refresh")
            }
            Text(client.online ? "Review requests, open live shares, follow running work and pick up drafts."
                                : "Showing last known items and this device's drafts. Reconnect for current status.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if client.online && !client.control {
                Label("Read only · Actions require access granted on the Mac.", systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search Inbox", text: $search)
                .textFieldStyle(.plain).companionInput().frame(minHeight: 44)
                .accessibilityIdentifier("inbox-search")
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 36, height: 44)
                }.accessibilityLabel("Clear Inbox search").buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).background(Color.primary.opacity(0.055), in: Capsule())
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                ForEach(CompanionInboxIndex.Filter.allCases) { choice in
                    Button { filter = choice } label: {
                        let count = index.visible(choice).count
                        HStack(spacing: 4) {
                            Text(choice.rawValue).fontWeight(filter == choice ? .semibold : .regular)
                            if count > 0 && choice != .all { Text(String(count)).font(.caption2) }
                        }
                        .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44)
                        .foregroundStyle(filter == choice ? Color.companionAccent : Color.primary)
                        .background(filter == choice ? Color.companionAccent.opacity(0.12) : Color.primary.opacity(0.045), in: Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(filter == choice ? .isSelected : [])
                        .accessibilityIdentifier("inbox-filter-" + choice.rawValue.lowercased())
                }
            }
        }.scrollIndicators(.hidden)
    }

    @ViewBuilder private var results: some View {
        let found = index.visible(filter, query: search)
        if found.isEmpty {
            if filter == .shared && search.isEmpty {
                CompanionEmpty(symbol: "lock.shield", title: client.online ? "No live shares" : "Live shares unavailable",
                               hint: client.online ? "Exact content shared for this device will appear here. It does not create an unread result."
                               : "Reconnect for authorized live shares. These items are never opened from an offline cache.")
            } else {
                CompanionEmpty(symbol: "tray", title: !search.isEmpty ? "No matches" : !client.online ? "No cached items" :
                                filter == .all ? "All caught up" : "Nothing in this filter",
                               hint: !search.isEmpty ? "Try a different search." : !client.online ? "Reconnect to check current activity on the Mac."
                               : "New requests, results and drafts will appear here.")
            }
        } else {
            ForEach(CompanionInboxIndex.Group.allCases) { group in
                let rows = found.filter { filter == .all ? $0.primaryGroup == group :
                    group.rawValue == selectedGroup.rawValue }
                if !rows.isEmpty {
                    Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(rows) { row in
                        Button { navigation.open(row.entry.ref) } label: {
                            inboxRow(row)
                        }.buttonStyle(.plain)
                            .accessibilityHint(row.liveShare ? "Opens this exact live owner share. Does not approve or change the Mac." : "Opens the referenced item. Does not apply changes.")
                    }
                }
            }
        }
    }

    private var selectedGroup: CompanionInboxIndex.Group {
        switch filter {
        case .all, .attention: return .attention
        case .unread: return .unread
        case .shared: return .shared
        case .running: return .running
        case .drafts: return .drafts
        case .history: return .history
        }
    }

    private func inboxRow(_ row: CompanionInboxIndex.Row) -> some View {
        HStack(spacing: 12) {
            Image(systemName: row.liveShare ? "lock.shield" : row.entry.ref.area.symbol).font(.title3)
                .foregroundStyle(row.requiresAttention ? Color.orange : Color.companionAccent)
                .frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.liveShare ? "Live share · read only" : row.entry.ref.area == .inbox ? "Schedule result" : row.entry.ref.area.title)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: row.entry.title).font(.headline).lineLimit(3)
                if !row.entry.subtitle.isEmpty {
                    Text(verbatim: row.entry.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
                CompanionFlags(flags: row.liveShare ? row.entry.flags.filter { $0 == .partial || $0 == .failed } : row.entry.flags)
                if row.draft { Text("Draft on this device").font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent) }
                if let date = row.entry.date {
                    if !row.liveShare && row.entry.flags.contains(.waiting) {
                        Text("Review expires \(date, style: .relative)").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).companionCard()
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
