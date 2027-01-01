import SwiftUI

/// Distinguish a granted edit from a live check and a historical coded
/// receipt. A generic activity lock means the Mac must review it, not that
/// another device has permission to decide.
struct CompanionCodingIndex {
    enum Filter: String, CaseIterable, Identifiable {
        case overview = "Overview", shared = "Shared", activity = "Activity"
        var id: String { rawValue }
    }
    let workspace: [SyncEntry]
    let offered: [SyncEntry]
    let sharedReports: [SyncEntry]
    let sharedDiagnostics: [SyncEntry]
    let sharedGuided: [SyncEntry]
    let sharedSources: [SyncEntry]
    let sharedGit: [SyncEntry]
    let running: [SyncEntry]
    let awaitingMac: [SyncEntry]
    let history: [SyncEntry]
    var sharedCount: Int { sharedItems.count }
    var activityCount: Int { activityItems.count }
    private var sharedItems: [SyncEntry] { offered + sharedReports + sharedSources + sharedDiagnostics + sharedGuided + sharedGit }
    private var activityItems: [SyncEntry] { running + awaitingMac + history }
    func visible(_ filter: Filter) -> [SyncEntry] {
        switch filter {
        case .overview: return workspace + sharedItems + activityItems
        case .shared: return sharedItems
        case .activity: return activityItems
        }
    }

    init(entries: [SyncEntry]) {
        var seen = Set<SyncRef>()
        let code = entries.filter { $0.ref.area == .code && seen.insert($0.ref).inserted }
        func sorted(_ items: [SyncEntry]) -> [SyncEntry] {
            items.sorted {
                let left = $0.date ?? .distantPast, right = $1.date ?? .distantPast
                return left == right ? $0.ref.key < $1.ref.key : left > right
            }
        }
        workspace = code.filter { $0.ref.id == "main" }
        offered = sorted(code.filter { $0.ref.id.hasPrefix("offer:") && $0.flags.contains(.waiting) })
        sharedReports = sorted(code.filter { $0.ref.id.hasPrefix("report:") })
        sharedDiagnostics = sorted(code.filter { $0.ref.id.hasPrefix("diagnostics:") })
        sharedGuided = sorted(code.filter { $0.ref.id.hasPrefix("guided:") })
        sharedSources = sorted(code.filter { $0.ref.id.hasPrefix("source:") })
        sharedGit = sorted(code.filter { $0.ref.id.hasPrefix("git:") })
        let receipts = sorted(code.filter { $0.ref.id.hasPrefix("activity:") })
        running = receipts.filter { $0.flags.contains(.running) }
        awaitingMac = receipts.filter { !$0.flags.contains(.running) && $0.flags.contains(.locked) }
        history = receipts.filter { !$0.flags.contains(.running) && !$0.flags.contains(.locked) }
    }
}

struct CompanionLibrary: View {
    let area: SyncArea
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @State private var search = ""
    @State private var searching = false
    @State private var archived = false
    @State private var codingFilter = CompanionCodingIndex.Filter.overview

    private struct SearchState: Equatable {
        let query: String
        let online: Bool
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var entries: [SyncEntry] {
        let all = client.catalog.entries(in: area)
        guard !query.isEmpty else { return all }
        let local = all.filter { ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(query) }
        guard area == .chats, !searching, client.online, client.matchesQuery == query else { return local }
        let known = Set(local.map(\.id))
        return local + client.matches.filter { $0.ref.area == area && !known.contains($0.id) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(area.title).font(.system(.largeTitle, design: .serif, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let action = area.creation, client.catalog.actions.contains(action) {
                        Button { navigation.form(action) } label: {
                            Label(action.label, systemImage: area == .chats ? "square.and.pencil" : "plus")
                                .labelStyle(.iconOnly).font(.title3.weight(.medium))
                                .frame(width: 46, height: 46)
                                .background(Color.companionAccent.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.borderless).disabled(!client.canAct)
                        .accessibilityIdentifier(action.rawValue)
                    }
                }
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(area == .chats && client.online ? "Search chats and messages" : "Search \(area.title)",
                              text: $search)
                        .textFieldStyle(.plain).companionInput().frame(minHeight: 44)
                    if searching {
                        ProgressView().controlSize(.small)
                    } else if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 36, height: 44)
                        }.accessibilityLabel("Clear search").buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .background(Color.primary.opacity(0.055), in: Capsule())
                if area == .code {
                    CompanionCodingFilterBar(index: CompanionCodingIndex(entries: client.catalog.entries(in: .code)),
                                              online: client.online, selection: $codingFilter)
                    if query.isEmpty {
                        if !client.codingMonitor && codingFilter == .overview { moreRow(.reviews) }
                        codingSections(entries)
                    } else {
                        sections(CompanionCodingIndex(entries: entries).visible(codingFilter))
                    }
                } else { sections(entries) }
            }.companionPage()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.companionPaper.ignoresSafeArea())
        .refreshable { await client.refresh() }
        .task(id: SearchState(query: query, online: client.online)) {
            guard area == .chats, client.online else { searching = false; return }
            let current = query
            searching = !current.isEmpty
            if !current.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            await client.search(current)
            if !Task.isCancelled { searching = false }
        }
    }

    @ViewBuilder private func codingSections(_ entries: [SyncEntry]) -> some View {
        let index = CompanionCodingIndex(entries: entries)
        if codingFilter == .overview { rows(index.workspace) }
        if codingFilter != .activity {
            if !index.offered.isEmpty {
                Text("Edits offered to this device").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.offered)
            }
            if !index.sharedReports.isEmpty {
                Text("Shared code reviews").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.sharedReports)
            }
            if !index.sharedSources.isEmpty {
                Text("Shared source excerpts").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.sharedSources)
            }
            if !index.sharedDiagnostics.isEmpty {
                Text("Shared check diagnostics").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.sharedDiagnostics)
            }
            if !index.sharedGuided.isEmpty {
                Text("Shared guided checkpoints").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.sharedGuided)
            }
            if !index.sharedGit.isEmpty {
                Text("Shared Git status snapshots").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.sharedGit)
            }
        }
        if codingFilter != .shared {
            if !index.running.isEmpty {
                Text("Running checks on Mac").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.running)
            }
            if !index.awaitingMac.isEmpty {
                Text("Awaiting review on Mac").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.awaitingMac)
            }
            if !index.history.isEmpty {
                Text("Recent coding receipts").font(.headline).accessibilityAddTraits(.isHeader)
                rows(index.history)
            }
        }
        let noShares = index.sharedCount == 0, noActivity = index.activityCount == 0
        if codingFilter == .shared && noShares {
            CompanionEmpty(symbol: "lock.shield", title: client.online ? "No coding shares" : "Live shares unavailable",
                hint: client.online ? "Ask the Mac owner to review and share a specific item with this device." : "Reconnect for current grants. Shared content is never opened offline.")
        } else if codingFilter == .activity && noActivity {
            CompanionEmpty(symbol: "checklist", title: client.online ? "No recorded requests" : "Live activity unavailable",
                hint: client.online ? "Run a reviewed local check or edit on the Mac to see its redacted receipt." : "Reconnect to see the current receipt list.")
        } else if codingFilter == .overview && noShares && noActivity {
            CompanionEmpty(symbol: "checklist", title: client.online ? "No coding activity yet" : "No live coding receipts",
                hint: client.online ? "Run a reviewed check on the Mac or share a specific coding item." : "Coding receipts and offered changes are live-only.")
        }
    }

    @ViewBuilder private func sections(_ entries: [SyncEntry]) -> some View {
        let visible = entries.filter { !$0.flags.contains(.archived) }
        let history = entries.filter { $0.flags.contains(.archived) }
        if !query.isEmpty {
            rows(entries)
            if entries.isEmpty && !searching {
                CompanionEmpty(symbol: "magnifyingglass", title: "No matches", hint: area == .code ? "Try a different coding filter or search term." : "Try a different search term.")
            }
        } else if entries.isEmpty {
            CompanionEmpty(symbol: area.symbol, title: area == .inbox ? "All caught up" : "Nothing here yet",
                           hint: area.emptyHint)
            if let action = area.creation, client.catalog.actions.contains(action) {
                Button(action.label) { navigation.form(action) }.buttonStyle(CompanionPrimary())
                    .disabled(!client.canAct)
            }
        } else {
            let pinned = visible.filter { $0.flags.contains(.pinned) }
            let recent = visible.filter { !$0.flags.contains(.pinned) }
            if !pinned.isEmpty {
                Text("Pinned").font(.headline)
                rows(pinned)
                if !recent.isEmpty { Text("Unpinned").font(.headline) }
            }
            rows(recent)
            if !history.isEmpty {
                DisclosureGroup("Archived (\(history.count))", isExpanded: $archived) {
                    rows(history)
                }
            }
        }
    }

    @ViewBuilder private func rows(_ entries: [SyncEntry]) -> some View {
        ForEach(entries) { entry in
            Button { navigation.open(entry.ref) } label: {
                CompanionEntry(entry: entry, draft: client.hasDraft(for: entry.ref))
            }.buttonStyle(.plain)
        }
    }
}

struct CompanionEntry: View {
    let entry: SyncEntry
    var draft = false
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: entry.title).font(.headline).lineLimit(2)
                if !entry.subtitle.isEmpty {
                    Text(verbatim: entry.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 8) {
                    if draft { Text("Draft").foregroundStyle(Color.companionAccent) }
                    if let date = entry.date { Text(date, style: .relative).foregroundStyle(.secondary) }
                }.font(.caption)
                CompanionFlags(flags: entry.flags)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).companionCard()
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct CompanionFlags: View {
    let flags: [SyncFlag]
    private var items: [String] {
        flags.compactMap { flag in
            switch flag {
            case .active: return "Active"
            case .pinned, .archived: return nil
            case .unread: return "Unread"
            case .running: return "Running"
            case .waiting: return "Waiting"
            case .paused: return "Paused"
            case .failed: return "Failed"
            case .connected: return "Connected"
            case .locked: return "Locked"
            case .localOnly: return "Local only"
            case .partial: return "Partial view"
            }
        }
    }
    var body: some View {
        if !items.isEmpty {
            Text(items.joined(separator: " · ")).font(.caption.weight(.medium))
                .foregroundStyle(flags.contains(.failed) ? Color.red : .companionAccent)
        }
    }
}

struct CompanionMore: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("More").font(.system(.largeTitle, design: .serif, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                group([.projects, .chip, .miniChips, .scratchpad])
                group([.reviews, .schedules, .plugins, .settings])
            }.companionPage()
        }.background(Color.companionPaper.ignoresSafeArea())
    }

    private func group(_ areas: [SyncArea]) -> some View {
        VStack(spacing: 0) {
            ForEach(areas) { area in
                if area != areas.first { Divider() }
                moreRow(area)
            }
        }.companionCard(padding: 10)
    }
}

private func moreRow(_ area: SyncArea) -> some View {
    NavigationLink(value: CompanionPage.area(area)) {
        HStack(spacing: 12) {
            Image(systemName: area.symbol).font(.title3)
                .foregroundStyle(Color.companionAccent).frame(width: 32)
            Text(area.title).font(.headline)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8).frame(minHeight: 49).contentShape(Rectangle())
    }.buttonStyle(.plain)
}
