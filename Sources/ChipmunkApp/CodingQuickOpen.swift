import Foundation
import SwiftUI

/// Ephemeral navigation only. Search indexed relative names, never scan file
/// contents, expand shell syntax, or resolve a typed path outside the index.
/// The exact index and selected entry are rechecked before opening source.
enum CodingQuickOpen {
    static let maximumResults = 180
    static let maximumQueryBytes = 512

    struct Query: Equatable, Sendable {
        let path: String
        let line: Int?
        var currentFileOnly: Bool { path.isEmpty && line != nil }

        init(_ raw: String) throws {
            guard raw.utf8.count <= CodingQuickOpen.maximumQueryBytes,
                  !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw ProjectProblem("Use a single relative filename or path of up to 512 bytes.")
            }
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard text.utf8.first != 47, text.utf8.first != 126, !text.utf8.contains(92) else {
                throw ProjectProblem("Search relative paths in the current project index only.")
            }
            let parts = text.utf8.split(separator: 58, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            if parts.count == 2 {
                path = String(parts[0]).trimmingCharacters(in: .whitespaces)
                let suffix = parts[1]
                guard !suffix.isEmpty, suffix.utf8.allSatisfy({ (48...57).contains($0) }),
                      let number = Int(suffix), number > 0 else {
                    throw ProjectProblem("Use a positive line number, for example Source.swift:42 or :42.")
                }
                line = number
            } else if parts.count <= 1 {
                path = String(parts.first ?? "")
                line = nil
            } else {
                throw ProjectProblem("Use one optional :line suffix after a relative file name.")
            }
            // Neither traversal nor absolute paths have a navigation meaning.
            guard !ProjectFolderScope.rawPathParts(path).contains(where: { $0 == ".." || $0 == "." }) else {
                throw ProjectProblem("Search for an indexed relative path, not a traversal.")
            }
        }
    }

    struct Hit: Equatable, Identifiable, Sendable {
        let entry: ProjectEntry
        let line: Int?
        let recent: Bool
        var id: String { entry.id }
        var pathKey: Data { CodingExactPath.key(entry.id) }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pathKey == rhs.pathKey && lhs.entry == rhs.entry && lhs.line == rhs.line && lhs.recent == rhs.recent
        }
    }

    struct Results: Sendable {
        let snapshot: UUID
        let root: ProjectFolderScope
        let query: Query
        let currentPath: String?
        let hits: [Hit]
        let matchCount: Int
        let indexPartial: Bool
        var partial: Bool { indexPartial || matchCount > CodingQuickOpen.maximumResults }
    }

    private struct Ranked {
        let hit: Hit
        let score: Int
        let recentRank: Int
        let sortKey: String
    }

    /// Ranking is deterministic (exact path/name, prefix, substring, then
    /// ordered characters), with recency used as a tiebreaker and the default
    /// ordering for an empty query. Bound output even for a large project.
    static func search(_ raw: String, index: ProjectIndex, recentPaths: [String],
                       currentPath: String?, changedOnly: Bool) throws -> Results {
        let query = try Query(raw)
        let normalized = normalize(query.path)
        let words = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        var recent: [Data: Int] = [:]
        for (rank, path) in recentPaths.prefix(CodingNavigationTrail.limit).enumerated() where recent[CodingExactPath.key(path)] == nil {
            recent[CodingExactPath.key(path)] = rank
        }
        var ranked: [Ranked] = []
        // An index ordinarily has at most ProjectFolderScope.maxFiles. Treat
        // larger synthetic or future indexes as partial rather than unbounded.
        let examined = index.entries.prefix(ProjectFolderScope.maxFiles)
        var seen = Set<Data>()
        for entry in examined {
            try Task.checkCancellation()
            guard ProjectFolderScope.permitted(entry.id), seen.insert(CodingExactPath.key(entry.id)).inserted,
                  !changedOnly || entry.change != nil,
                  query.line == nil || !entry.missing else { continue }
            let score: Int
            let path = normalize(entry.id)
            if query.currentFileOnly {
                guard CodingExactPath.same(entry.id, currentPath) else { continue }
                score = 0
            } else if normalized.isEmpty {
                score = 0
            } else {
                let name = normalize(entry.name)
                if let whole = rank(normalized, in: path, name: name) {
                    score = whole
                } else if words.count > 1 {
                    var values = [Int]()
                    for word in words {
                        guard let value = rank(word, in: path, name: name) else { break }
                        values.append(value)
                    }
                    guard values.count == words.count, let minimum = values.min() else { continue }
                    // Whole-path/name matches outrank distributed tokens.
                    score = max(1, minimum / 2)
                } else { continue }
            }
            let recentRank = recent[CodingExactPath.key(entry.id)] ?? Int.max
            ranked.append(Ranked(hit: Hit(entry: entry, line: query.line, recent: recentRank != Int.max),
                                 score: score, recentRank: recentRank, sortKey: path))
        }
        try Task.checkCancellation()
        ranked.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.recentRank != b.recentRank { return a.recentRank < b.recentRank }
            // Prefer a live source to a deleted entry only when the match
            // relevance and recency are otherwise identical.
            if a.hit.entry.missing != b.hit.entry.missing { return !a.hit.entry.missing }
            if a.sortKey != b.sortKey { return a.sortKey < b.sortKey }
            return a.hit.id.utf8.lexicographicallyPrecedes(b.hit.id.utf8)
        }
        try Task.checkCancellation()
        let count = ranked.count
        return Results(snapshot: index.snapshot, root: index.root, query: query, currentPath: currentPath,
                       hits: ranked.prefix(maximumResults).map(\.hit), matchCount: count,
                       indexPartial: index.partial || index.entries.count > ProjectFolderScope.maxFiles)
    }

    static func permitted(_ hit: Hit, in results: Results, current: ProjectIndex, currentPath: String?) -> Bool {
        results.snapshot == current.snapshot && results.root == current.root
            && results.hits.contains(hit) && current.entries.contains { CodingExactPath.same($0.id, hit.entry.id) && $0 == hit.entry }
            && ProjectFolderScope.permitted(hit.entry.id)
            && hit.line == results.query.line && (hit.line == nil || !hit.entry.missing)
            && (!results.query.currentFileOnly || (CodingExactPath.same(results.currentPath, currentPath) && CodingExactPath.same(hit.id, currentPath)))
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func rank(_ term: String, in path: String, name: String) -> Int? {
        if path == term { return 120_000 }
        if name == term { return 110_000 }
        if name.hasPrefix(term) { return 90_000 }
        if path.hasPrefix(term) { return 80_000 }
        if name.contains(term) { return 70_000 }
        if path.contains(term) { return 60_000 }
        if let quality = subsequence(term, in: name) { return 30_000 + quality }
        if let quality = subsequence(term, in: path) { return 10_000 + quality }
        return nil
    }

    /// Ordered characters in a normalized string, with a small preference for
    /// consecutive characters, component boundaries, and earlier matches.
    /// Fixed bounds avoid combinatorial edit-distance work for long paths.
    private static func subsequence(_ term: String, in candidate: String) -> Int? {
        let sought = Array(term.unicodeScalars)
        guard !sought.isEmpty else { return 0 }
        var matched = 0, score = 0, previous = -2, atBoundary = true
        for (offset, scalar) in candidate.unicodeScalars.enumerated() {
            if scalar == sought[matched] {
                if offset == previous + 1 { score += 12 }
                if atBoundary { score += 20 }
                if matched == 0 { score += max(0, 100 - offset) }
                previous = offset
                matched += 1
                if matched == sought.count { return min(9000, score) }
            }
            atBoundary = scalar == "/" || scalar == "." || scalar == "_" || scalar == "-" || scalar == " "
        }
        return nil
    }
}

/// A path/line trail, not a source snapshot or file cache. It never leaves the
/// open project or persists anything. A refresh can reopen the current bytes,
/// but moving back in history never restores an old file version.
struct CodingNavigationTrail: Equatable, Sendable {
    static let limit = 48

    struct Location: Equatable, Sendable {
        let path: String
        let line: Int?
        let changes: Bool
        static func == (lhs: Self, rhs: Self) -> Bool {
            CodingExactPath.same(lhs.path, rhs.path) && lhs.line == rhs.line && lhs.changes == rhs.changes
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.locations == rhs.locations && lhs.position == rhs.position &&
            lhs.recentPaths.map(CodingExactPath.key) == rhs.recentPaths.map(CodingExactPath.key)
    }

    private(set) var locations: [Location] = []
    private(set) var position: Int? = nil
    private(set) var recentPaths: [String] = []
    var current: Location? { position.flatMap { locations.indices.contains($0) ? locations[$0] : nil } }

    mutating func record(_ location: Location) {
        if current != location {
            if let position { locations = Array(locations.prefix(position + 1)) }
            else { locations.removeAll() }
            locations.append(location)
            if locations.count > Self.limit { locations.removeFirst(locations.count - Self.limit) }
            position = locations.count - 1
        }
        visitPath(location.path)
    }

    func destination(forward: Bool, available: Set<String>) -> Int? {
        destination(forward: forward, availableExact: Set(available.map(CodingExactPath.key)))
    }

    func destination(forward: Bool, availableExact: Set<Data>) -> Int? {
        guard let position else { return nil }
        let step = forward ? 1 : -1
        var i = position + step
        while locations.indices.contains(i) {
            if availableExact.contains(CodingExactPath.key(locations[i].path)) { return i }
            i += step
        }
        return nil
    }

    /// Commit movement only once its source read succeeds. A failed or
    /// cancelled selection leaves the original history position intact.
    mutating func commit(_ destination: Int, expected: Location) {
        guard locations.indices.contains(destination), locations[destination] == expected else { return }
        position = destination
        visitPath(expected.path)
    }

    private mutating func visitPath(_ path: String) {
        recentPaths.removeAll(where: { CodingExactPath.same($0, path) })
        recentPaths.insert(path, at: 0)
        if recentPaths.count > Self.limit { recentPaths.removeLast(recentPaths.count - Self.limit) }
    }
}

struct CodingQuickOpenPresentation: Identifiable {
    let index: ProjectIndex
    let recentPaths: [String]
    let currentPath: String?
    var id: UUID { index.snapshot }
}

struct CodingQuickOpenView: View {
    @ObservedObject var work: CodingWorkspace
    let presentation: CodingQuickOpenPresentation
    var allowOpen: () -> Bool = { true }
    var initialQuery: String = ""
    // Optional presentation observation; does not change selection or opening.
    var onSelectionPresented: ((String?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var range: NSRange?
    @State private var focused = true
    @State private var changedOnly = false
    @State private var selectedID: Data?
    @State private var results: CodingQuickOpen.Results?
    @State private var applied: Input?
    @State private var issue: String?
    @State private var opening = false
    @State private var openingTask: Task<Void, Never>?

    private struct Input: Equatable, Sendable {
        let query: String
        let changedOnly: Bool
    }
    private var input: Input { Input(query: query, changedOnly: changedOnly) }
    private var current: Bool {
        work.index?.snapshot == presentation.index.snapshot && work.root == presentation.index.root
    }
    private var rows: [CodingQuickOpen.Hit] { current && applied == input ? results?.hits ?? [] : [] }
    private var selection: CodingQuickOpen.Hit? { rows.first(where: { $0.pathKey == selectedID }) }
    private var canOpen: Bool { current && !work.reading && !opening && allowOpen() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(Color.warmAccent).font(.title2)
                ComposerField(text: $query, selection: $range, focused: $focused, fontSize: 17, lines: 1...1,
                              label: "Quick open files", enabled: !opening, onKey: handle)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("Quick open a file…").font(.system(size: 17))
                                .foregroundStyle(Color.readablePlaceholder).allowsHitTesting(false)
                        }
                    }
                    .accessibilityIdentifier("coding-quick-open-query")
                Button("Esc") { openingTask?.cancel(); dismiss() }.buttonStyle(ActionStyle(.quiet, compact: true))
                    .keyboardShortcut(.cancelAction)
            }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            HStack(spacing: 10) {
                Label(presentation.index.root.url.lastPathComponent, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if presentation.index.branch != nil { Toggle("Changed only", isOn: $changedOnly).toggleStyle(.checkbox).disabled(opening) }
            }.font(.callout).foregroundStyle(Color.readableSecondary)
            Text("Type a filename, short path or ordered letters. Append :line to jump; :42 uses the current file.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                if !current { Text("Project index changed — reopen Quick Open.").foregroundStyle(.orange) }
                else if applied != input { ProgressView().controlSize(.small); Text("Filtering indexed names…") }
                else if let results {
                    Text("\(results.matchCount) \(results.matchCount == 1 ? "file" : "files")" +
                         (results.matchCount > CodingQuickOpen.maximumResults ? " · first \(CodingQuickOpen.maximumResults) shown" : "") +
                         (results.indexPartial ? " · project index partial" : ""))
                }
                Spacer(minLength: 0)
                if query.isEmpty && current { Text("Recent first") }
            }.font(.caption).foregroundStyle(Color.readableSecondary)
            if rows.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "doc.text.magnifyingglass").font(.title2).foregroundStyle(Color.readableSecondary)
                    Text(applied == input && current ? "No matching indexed files" : "Quick Open")
                        .font(.callout.weight(.medium))
                    Text("Hidden files, private files and links are outside the reader.").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(rows, id: \.pathKey) { hit in
                                Button { selectedID = hit.pathKey; open(hit) } label: { row(hit) }
                                    .buttonStyle(.plain).id(hit.pathKey).disabled(!canOpen)
                                    .accessibilityLabel(hit.id + (hit.line.map { ", line \($0)" } ?? ""))
                                    .accessibilityAddTraits(hit.pathKey == selectedID ? .isSelected : [])
                                    .onHover { if $0 { selectedID = hit.pathKey } }
                            }
                        }
                    }.onChange(of: selectedID) { if let id = $0 { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if opening {
                    ProgressView().controlSize(.small)
                    Text("Checking current indexed path…").font(.caption).foregroundStyle(Color.readableSecondary)
                } else {
                    Text("↑ ↓ Navigate   ↩ Open   Esc Close").font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 0)
                Button("Open file") { if let selection { open(selection) } }
                    .buttonStyle(ActionStyle(.primary, compact: true)).disabled(!canOpen || selection == nil)
            }
        }.padding(18).frame(width: 650, height: 485)
            .background(WorkspaceBackground())
            .onAppear { query = initialQuery; focused = true }
            .task(id: input) { await search(input) }
            .onChange(of: selectedID) { _ in onSelectionPresented?(selection?.id) }
            .onDisappear { openingTask?.cancel() }
    }

    private func row(_ hit: CodingQuickOpen.Hit) -> some View {
        HStack(spacing: 9) {
            Image(systemName: hit.entry.missing ? "doc.badge.minus" : "doc.text")
                .foregroundStyle(hit.entry.missing ? Color.orange : Color.readableSecondary).frame(width: 23)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: hit.entry.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: hit.id).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
                    .lineLimit(1).truncationMode(.middle)
                if rows.contains(where: { $0.id == hit.id && $0.pathKey != hit.pathKey }) {
                    Text("Distinct UTF-8 · " + CodingExactPath.detail(hit.id)).font(.caption2.monospaced())
                        .foregroundStyle(Color.readableSecondary)
                }
            }
            Spacer(minLength: 4)
            if let line = hit.line { Text("Line \(line)").font(.caption2.monospacedDigit()) }
            if let change = hit.entry.change { Text(change.rawValue).font(.caption2.weight(.medium)).foregroundStyle(.orange) }
            if CodingExactPath.same(hit.id, presentation.currentPath) { Text("Current").font(.caption2).foregroundStyle(Color.readableSecondary) }
            else if hit.recent && query.isEmpty { Text("Recent").font(.caption2).foregroundStyle(Color.readableSecondary) }
        }.padding(.horizontal, 9).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hit.pathKey == selectedID ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func search(_ request: Input) async {
        guard current else { return }
        issue = nil
        guard !Task.isCancelled else { return }
        let index = presentation.index, recent = presentation.recentPaths, path = presentation.currentPath
        let worker = Task.detached(priority: .userInitiated) {
            try CodingQuickOpen.search(request.query, index: index, recentPaths: recent,
                                       currentPath: path, changedOnly: request.changedOnly)
        }
        do {
            let found = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard current, !Task.isCancelled, request == input else { return }
            let previous = applied == request ? selectedID : nil
            results = found; applied = request
            if let previous, found.hits.contains(where: { $0.pathKey == previous }) { selectedID = previous }
            else if found.query.path.isEmpty && found.query.line == nil {
                selectedID = (found.hits.first(where: { !CodingExactPath.same($0.id, presentation.currentPath) }) ?? found.hits.first)?.pathKey
            } else { selectedID = found.hits.first?.pathKey }
        } catch {
            guard current, !Task.isCancelled, request == input else { return }
            results = nil; applied = request; selectedID = nil; issue = error.localizedDescription
        }
    }

    private func handle(_ key: ComposerField.Key) -> Bool {
        switch key {
        case .previous, .next:
            guard !opening, !rows.isEmpty else { return true }
            let index = rows.firstIndex(where: { $0.pathKey == selectedID }) ?? 0
            selectedID = rows[ShortcutList.move(index, count: rows.count, forward: key == .next)].pathKey
        case .accept: if let selection { open(selection) }
        case .dismiss: openingTask?.cancel(); dismiss()
        case .tab: return false
        }
        return true
    }

    private func open(_ hit: CodingQuickOpen.Hit) {
        guard canOpen, let results, applied == input else { return }
        let request = input
        opening = true; issue = nil
        openingTask = Task { @MainActor in
            defer { opening = false; openingTask = nil }
            do {
                try await work.openQuickFile(hit, results: results, stillAllowed: {
                    current && request == input && allowOpen()
                })
                try Task.checkCancellation()
                dismiss()
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription; focused = true }
            }
        }
    }
}
