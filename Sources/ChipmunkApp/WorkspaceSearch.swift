import SwiftUI

/// A user-triggered local search. Neither the search term nor saved snippets
/// are ever sent to a model or plugin. Results carry only an exact local ID.
enum WorkspaceSearchScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all = "All", chats = "Chats", artifacts = "Artifacts", chip = "Chip", team = "MiniChips", schedule = "Schedule"
    var id: Self { self }
    var icon: String {
        switch self {
        case .all: return "magnifyingglass"
        case .chats: return "bubble.left"
        case .artifacts: return "square.on.square"
        case .chip: return "person.crop.circle"
        case .team: return "person.2"
        case .schedule: return "calendar"
        }
    }
}

enum ScheduleLookupTarget: Equatable { case task(UUID), result(UUID) }
struct WorkspaceSearchResult: Identifiable, Hashable, Sendable {
    enum Destination: Hashable, Sendable {
        case chat(String, UUID?), artifact(UUID), chip(UUID), team(UUID), scheduleTask(UUID), scheduleRun(UUID)
    }
    let destination: Destination
    let scope: WorkspaceSearchScope
    let title: String
    let detail: String
    let snippet: String
    var id: Destination { destination }
}

struct WorkspaceSearchCandidate: Sendable {
    let destination: WorkspaceSearchResult.Destination
    let scope: WorkspaceSearchScope
    let title: String
    let detail: String
    let text: [String]

    func result(for term: String) -> WorkspaceSearchResult? {
        guard !Task.isCancelled else { return nil }
        let searchable = [title, detail] + text
        for item in searchable {
            guard let range = item.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            let start = item.index(range.lowerBound, offsetBy: -28, limitedBy: item.startIndex) ?? item.startIndex
            let preview = item[start...].prefix(145).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let snippet = (start == item.startIndex ? "" : "…") + preview
            return WorkspaceSearchResult(destination: destination, scope: scope, title: title, detail: detail, snippet: snippet)
        }
        return nil
    }
}

extension ChatViewModel {
    /// Capture bounded immutable local search candidates. Chip is limited to
    /// the selected provider and excludes separately stored personal notes.
    /// Team results select the room, not an unverified automatic task action.
    @MainActor func workspaceSearchCandidates(scope: WorkspaceSearchScope) -> [WorkspaceSearchCandidate] {
        let includes: (WorkspaceSearchScope) -> Bool = { scope == .all || scope == $0 }
        var results: [WorkspaceSearchCandidate] = []
        if includes(.artifacts) {
            for item in artifacts.items.sorted(by: { $0.modified > $1.modified }).prefix(200) {
                results.append(.init(destination: .artifact(item.id), scope: .artifacts, title: item.displayTitle,
                                     detail: item.kind.rawValue, text: [item.body]))
            }
        }
        if includes(.chip) {
            for thread in chip.history.prefix(200) {
                results.append(.init(destination: .chip(thread.id), scope: .chip, title: thread.title,
                                     detail: "Current provider · Personal conversation",
                                     text: thread.messages.suffix(40).reversed().map(\.content)))
            }
        }
        if includes(.team) {
            let team = miniChips
            let rooms = [MiniChipArchive.teamID] + team.members.map(\.id)
            for id in rooms {
                let name = id == MiniChipArchive.teamID ? "Team room" : team.members.first(where: { $0.id == id })?.name ?? "MiniChip"
                var excerpts: [String] = []
                for task in (team.archive.rooms[id] ?? []).suffix(25).reversed() {
                    excerpts.append(task.prompt)
                    excerpts.append(contentsOf: task.turns.map(\.text))
                }
                results.append(.init(destination: .team(id), scope: .team, title: name,
                                     detail: "MiniChips room · Recent tasks", text: excerpts))
            }
        }
        if includes(.schedule) {
            for job in schedule.tasks {
                results.append(.init(destination: .scheduleTask(job.id), scope: .schedule, title: job.title,
                                     detail: job.paused ? "Paused task" : "Scheduled task", text: [job.prompt]))
            }
            for run in schedule.runs.reversed() where run.state != .running {
                results.append(.init(destination: .scheduleRun(run.id), scope: .schedule, title: run.title,
                                     detail: "Saved result · " + run.state.rawValue, text: [run.prompt, run.output]))
            }
        }
        return results
    }

    @MainActor func searchWorkspace(_ query: String, scope: WorkspaceSearchScope, limit: Int = 12) async -> [WorkspaceSearchResult] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.count <= 512, limit > 0, limit <= 30, !resetting else { return [] }
        let version = resetEpoch
        let candidates = workspaceSearchCandidates(scope: scope)
        let scan = Task.detached(priority: .userInitiated) {
            var counts: [WorkspaceSearchScope: Int] = [:], output: [WorkspaceSearchResult] = []
            for candidate in candidates {
                guard !Task.isCancelled else { return [] as [WorkspaceSearchResult] }
                guard counts[candidate.scope, default: 0] < limit, let hit = candidate.result(for: term) else { continue }
                counts[candidate.scope, default: 0] += 1
                output.append(hit)
            }
            return output
        }
        let other = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        guard !Task.isCancelled, version == resetEpoch, !resetting else { return [] }
        if scope == .all || scope == .chats {
            let conversations = await searchConversations(term, limit: limit)
            guard !Task.isCancelled, version == resetEpoch, !resetting else { return [] }
            return conversations.map { match in
                WorkspaceSearchResult(destination: .chat(match.session.id, match.messageID), scope: .chats,
                    title: match.session.displayTitle, detail: history.index.archived.contains(match.session.id) ? "Archived chat" : "Saved chat",
                    snippet: match.excerpt ?? match.session.displayTitle)
            } + other
        }
        return other
    }
}

struct WorkspaceSearchView: View {
    @ObservedObject var model: ChatViewModel
    let open: (WorkspaceSearchResult) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var scope: WorkspaceSearchScope = .all
    @State private var results: [WorkspaceSearchResult] = []
    @State private var searching = false
    @State private var selecting = false
    @State private var selection: WorkspaceSearchResult.Destination?
    @State private var issue: String?

    private struct SearchKey: Hashable { let query: String; let scope: WorkspaceSearchScope; let epoch: Int }
    private var key: SearchKey { .init(query: query, scope: scope, epoch: model.resetEpoch) }

    init(model: ChatViewModel, initialQuery: String = "", open: @escaping (WorkspaceSearchResult) async -> Bool) {
        self.model = model; self.open = open; _query = State(initialValue: initialQuery)
    }

    static func movedSelection(in results: [WorkspaceSearchResult], current: WorkspaceSearchResult.Destination?, forward: Bool) -> WorkspaceSearchResult.Destination? {
        guard !results.isEmpty else { return nil }
        guard let index = results.firstIndex(where: { $0.id == current }) else { return results.first?.id }
        return results[(index + (forward ? 1 : results.count - 1)) % results.count].id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .medium)).foregroundStyle(Color.readableSecondary)
                TextField("Search your workspace…", text: $query).textFieldStyle(.plain)
                    .font(.system(size: 19, weight: .medium)).focused($focused)
                    .accessibilityIdentifier("workspace-search-input")
                    .onSubmit { if !searching, let hit = results.first(where: { $0.id == selection }) ?? results.first { choose(hit) } }
                if searching { ProgressView().controlSize(.small) }
                Button("Close") { dismiss() }.buttonStyle(ActionStyle(.quiet, compact: true)).keyboardShortcut(.cancelAction)
            }.padding(12).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
            CompactWorkspaceTabs(label: "Search area", options: WorkspaceSearchScope.allCases, selection: $scope, title: { $0.rawValue }, symbol: { $0.icon })
            if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.warmAccent) }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass.circle").font(.system(size: 38)).foregroundStyle(Color.readableSecondary)
                    Text("Find a saved conversation, document or task").font(.headline)
                    Text("Search stays on this Mac. No model or web request is made.")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searching {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                    Text("Searching saved workspace…").font(.callout).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Searching local workspace")
            } else if results.isEmpty {
                VStack(spacing: 8) {
                    Text("No matches").font(.headline)
                    Text("Try a different word or choose a search area.").foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(WorkspaceSearchScope.allCases.filter { $0 != .all }) { group in
                            let hits = results.filter { $0.scope == group }
                            if !hits.isEmpty {
                                Text(group.rawValue).font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary).padding(.leading, 8)
                                ForEach(hits) { hit in
                                    Button { choose(hit) } label: {
                                        HStack(alignment: .top, spacing: 10) {
                                            Image(systemName: hit.scope.icon).frame(width: 23, height: 26).foregroundStyle(Color.warmAccent)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(verbatim: hit.title).font(.callout.weight(.semibold)).lineLimit(1)
                                                Text(verbatim: hit.detail).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                                                Text(verbatim: hit.snippet).font(.callout).foregroundStyle(Color.readableSecondary).lineLimit(2)
                                            }
                                            Spacer(minLength: 0)
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.readableSecondary)
                                        }.padding(9).contentShape(Rectangle())
                                        .background(Color.primary.opacity(selection == hit.id ? 0.08 : 0.025), in: RoundedRectangle(cornerRadius: 9))
                                    }.buttonStyle(WorkspaceButtonStyle(radius: 9))
                                    .accessibilityAddTraits(selection == hit.id ? .isSelected : []).disabled(selecting || searching).id(hit.id)
                                }
                            }
                        }
                    }.padding(.trailing, 2)
                }
                .onChange(of: selection) { if let id = $0 { reader.scrollTo(id, anchor: .center) } }
                }
            }
            Text("↑ ↓ select · Return opens · Up to 12 matches per area · Current Chip provider · Recent team tasks and saved results. Search doesn’t import or send content.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }.padding(18).frame(width: 720, height: 530)
            .onAppear { focused = true }
            .onMoveCommand { direction in
                guard !searching, !selecting else { return }
                switch direction {
                case .up: selection = Self.movedSelection(in: results, current: selection, forward: false)
                case .down: selection = Self.movedSelection(in: results, current: selection, forward: true)
                default: break
                }
            }
            .task(id: key) { await lookup(key) }
    }

    private func lookup(_ request: SearchKey) async {
        results = []; selection = nil; issue = nil
        let term = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { searching = false; return }
        guard term.utf8.count <= 512 else { searching = false; issue = "Use a shorter search term."; return }
        searching = true
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let found = await model.searchWorkspace(term, scope: request.scope)
        guard !Task.isCancelled, request == key else { return }
        results = found; selection = found.first?.id; searching = false
    }

    private func choose(_ hit: WorkspaceSearchResult) {
        guard !selecting, !searching else { return }
        selecting = true
        Task {
            if await open(hit) { dismiss() }
            else { issue = "The destination changed or is busy. Search again or finish the current task."; selecting = false }
        }
    }
}
