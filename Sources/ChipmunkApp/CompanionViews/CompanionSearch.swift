import SwiftUI

struct CompanionSearchIndex {
    struct Hit: Identifiable, Equatable {
        enum Source: String, Equatable {
            case openedCopy = "Opened copy · on this device"
            case mac = "Mac search"
            case catalog = "Last synced catalog"
        }
        let entry: SyncEntry
        let source: Source
        var excerpt = ""
        var blockID: String? = nil
        var revision: String? = nil
        var id: String { entry.id }
    }

    let hits: [Hit]

    init(query: String, catalog: SyncCatalog, opened: [SyncReadbackMatch], remote: [SyncEntry] = []) {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkspaceClient.validSearch(question) else { hits = []; return }
        var seen = Set<SyncRef>()
        var matches: [Hit] = []
        // Prefer an exact known block from opened documents. The remote
        // result protocol does not promise a particular message anchor.
        for item in opened where seen.insert(item.entry.ref).inserted {
            matches.append(Hit(entry: item.entry, source: .openedCopy, excerpt: item.excerpt,
                               blockID: item.blockID, revision: item.revision))
        }
        for item in remote where seen.insert(item.ref).inserted {
            matches.append(Hit(entry: item, source: .mac, excerpt: item.subtitle))
        }
        for entry in catalog.entries where !seen.contains(entry.ref) {
            if [entry.title, entry.subtitle, entry.ref.area.title].contains(where: {
                $0.localizedCaseInsensitiveContains(question)
            }) {
                seen.insert(entry.ref)
                matches.append(Hit(entry: entry, source: .catalog, excerpt: entry.subtitle))
            }
        }
        hits = matches
    }
}

struct CompanionSearch: View {
    private enum Scope: String, CaseIterable, Identifiable {
        case device = "Device only"
        case mac = "Mac + device"
        var id: String { rawValue }
    }
    private struct Request: Equatable {
        let query: String
        let scope: Scope
        let online: Bool
    }

    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @FocusState private var focused: Bool
    @State private var text = ""
    @State private var scope = Scope.device
    @State private var remote = [SyncEntry]()
    @State private var remoteQuery: String?
    @State private var searching = false

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var effectiveScope: Scope { client.codingMonitor ? .mac : scope }
    private var index: CompanionSearchIndex {
        CompanionSearchIndex(query: query, catalog: client.catalog, opened: client.searchOpenedCopies(query),
                             remote: effectiveScope == .mac && client.online && remoteQuery == query ? remote : [])
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                searchField
                if !client.codingMonitor { scopes }
                details
                results
            }.companionPage()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.companionPaper.ignoresSafeArea())
        .companionTitle(client.codingMonitor ? "Search coding activity" : "Search workspace")
        .onAppear { focused = true }
        #if os(iOS)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = false }
            }
        }
        #endif
        .task(id: Request(query: query, scope: effectiveScope, online: client.online)) {
            remote = []; remoteQuery = nil; searching = false
            let question = query
            guard effectiveScope == .mac, client.online, WorkspaceClient.validSearch(question) else { return }
            searching = true
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let matches = await client.searchWorkspace(question)
            guard !Task.isCancelled, query == question, effectiveScope == .mac else { return }
            remote = matches ?? []
            remoteQuery = matches == nil ? nil : question
            searching = false
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(client.codingMonitor ? "Search coding activity" : "Search workspace", text: $text)
                .textFieldStyle(.plain).companionInput().focused($focused)
                .submitLabel(.search).onSubmit { focused = false }
                .frame(minHeight: 48).accessibilityIdentifier("workspace-search-field")
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal, 13)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var scopes: some View {
        HStack(spacing: 8) {
            ForEach(Scope.allCases) { option in
                Button { scope = option } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option == .device ? "internaldrive" : "laptopcomputer")
                        Text(option.rawValue)
                    }
                    .font(.subheadline.weight(scope == option ? .semibold : .regular))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(scope == option ? Color.companionAccent : Color.primary)
                    .background(scope == option ? Color.companionAccent.opacity(0.13) : Color.primary.opacity(0.045), in: Capsule())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(scope == option ? .isSelected : [])
                    .accessibilityIdentifier("workspace-search-" + option.id)
            }
        }
    }

    private var details: some View {
        Group {
            if client.codingMonitor {
                Label(client.online ? "Live coding activity only; no conversations or offline copies." : "Reconnect for live coding activity. No offline copies.", systemImage: "lock.shield")
            } else if scope == .device {
                Label("Search itself sends no query to the Mac. Uses synced titles and previously opened items in memory.", systemImage: "lock.shield")
            } else if !client.online {
                Label("Mac offline. Showing local matches only.", systemImage: "wifi.slash")
            } else {
                Label("Searches your paired Mac and local copies. Does not start or change any work.", systemImage: "laptopcomputer")
            }
        }.font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var results: some View {
        let hits = index.hits
        if query.isEmpty {
            CompanionEmpty(symbol: "magnifyingglass", title: "Find your work",
                           hint: client.codingMonitor ? "Search only redacted live coding activity and shares approved for this device." : "Search titles, projects and opened text. Switch to Mac + device for live chat and message search.")
        } else if !WorkspaceClient.validSearch(query) {
            Text("Use a search of 256 bytes or fewer.").font(.callout).foregroundStyle(.red)
        } else if hits.isEmpty {
            if searching {
                ProgressView("Searching Mac…").frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                CompanionEmpty(symbol: "magnifyingglass", title: "No matches",
                               hint: effectiveScope == .device ? "Try another term or switch to Mac + device if your Mac is reachable."
                               : "Try another search term.")
            }
        } else {
            HStack {
                Text("\(hits.count) \(hits.count == 1 ? "result" : "results")")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if searching { ProgressView("Searching Mac…").controlSize(.small).font(.caption) }
            }
            ForEach(hits) { hit in
                Button {
                    focused = false
                    if let blockID = hit.blockID, let revision = hit.revision {
                        navigation.openMatch(hit.entry.ref, blockID: blockID, revision: revision)
                    } else { navigation.open(hit.entry.ref) }
                } label: { result(hit) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens this item without changing the Mac")
            }
        }
    }

    private func result(_ hit: CompanionSearchIndex.Hit) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: hit.entry.ref.area.symbol).font(.title3)
                .foregroundStyle(Color.companionAccent).frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(hit.entry.ref.area.title + " · " + hit.source.rawValue)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: hit.entry.title).font(.headline).lineLimit(3)
                if !hit.excerpt.isEmpty {
                    Text(verbatim: hit.excerpt).font(.subheadline)
                        .foregroundStyle(.secondary).lineLimit(5)
                }
                if hit.blockID != nil {
                    Label("Jump to matching passage", systemImage: "arrow.turn.down.right")
                        .font(.caption).foregroundStyle(Color.companionAccent)
                }
                CompanionFlags(flags: hit.entry.flags)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
