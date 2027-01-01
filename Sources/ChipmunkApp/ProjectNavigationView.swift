import SwiftUI

struct ProjectNavigationView: View {
    @ObservedObject var work: CodingWorkspace
    let index: ProjectIndex
    var allowOpen: () -> Bool = { true }
    var initialQuery = ""
    var initialPath = ""
    var initialMode = ProjectNavigationSearch.Mode.symbols
    var initialChangedOnly = false
    var onSelectionPresented: ((String?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var mode = ProjectNavigationSearch.Mode.symbols
    @State private var query = ""
    @State private var pathQuery = ""
    @State private var changedOnly = false
    @State private var selected: ProjectNavigationSearch.Hit.Identity?
    @State private var results: ProjectNavigationSearch.Results?
    @State private var cursor: ProjectNavigationSearch.Cursor?
    @State private var priorCursors: [ProjectNavigationSearch.Cursor?] = []
    @State private var finding = false
    @State private var issue: String?
    @State private var focused = true
    @State private var selectionRange: NSRange?
    @State private var scanID: UUID?
    @State private var task: Task<ProjectNavigationSearch.Results, Error>?

    private enum Direction { case start, next, previous }
    private var input: ProjectNavigationSearch.Scope {
        .init(query: query, path: pathQuery, mode: mode, changedOnly: changedOnly)
    }
    private var current: Bool { work.index?.snapshot == index.snapshot && work.root == index.root }
    private var ready: Bool {
        current && allowOpen() && !work.reading && !finding && results?.scope == input &&
            results?.indexID == index.snapshot && results?.root == index.root
    }
    private var selectedHit: ProjectNavigationSearch.Hit? { results?.hits.first { $0.identityKey == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "magnifyingglass", title: "Search project", detail: index.root.url.lastPathComponent)
            HStack {
                WorkspaceTabs(options: ProjectNavigationSearch.Mode.allCases, selection: $mode, title: { $0.rawValue })
                    .frame(width: 220)
                Spacer()
                Toggle("Changed files only", isOn: $changedOnly)
            }
            TextField("Indexed path or folder contains (optional)…", text: $pathQuery)
                .workspaceField().accessibilityIdentifier("coding-project-navigation-path")
                .onSubmit { if !finding { scan(.start) } }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary)
                ComposerField(text: $query, selection: $selectionRange, focused: $focused, fontSize: 14, lines: 1...1,
                              label: "Project search query", onKey: handle)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text(mode == .symbols ? "Find a declaration name or kind" : "Find literal text in files")
                                .foregroundStyle(Color.readablePlaceholder).allowsHitTesting(false)
                        }
                    }.accessibilityIdentifier("coding-project-navigation-query")
                Spacer(minLength: 0)
                if finding { ProgressView().controlSize(.small); Button("Stop") { stop() } }
                else {
                    Button(results?.scope == input ? "Restart search" : "Search scope") { scan(.start) }
                        .buttonStyle(ActionStyle(.primary, compact: true))
                        .disabled(!current || !allowOpen() || !input.valid)
                        .accessibilityIdentifier("coding-project-navigation-search")
                }
            }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            Text(mode == .symbols ? "Local lexical declaration search for Swift, Python, JavaScript/TypeScript, Java, Rust and Go, not semantic language-server references. Matches are filtered before result caps."
                 : "Case-insensitive literal matches, one result per matching line. Scope limits are applied to indexed file names before reading any text.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if !current {
                Label("The project index changed. Close this search and open it again.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.warmAccent)
            } else if let results, results.scope == input {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(results.coverageLabel).font(.callout.weight(.semibold))
                        Spacer()
                        Text("Page \(priorCursors.count + 1)").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                        Button { scan(.previous) } label: { Label("Previous", systemImage: "chevron.left") }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready || priorCursors.isEmpty)
                        Button { scan(.next) } label: { Label("Next page", systemImage: "chevron.right") }
                            .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready || results.continuation == nil)
                            .accessibilityIdentifier("coding-project-navigation-next")
                    }
                    Text("\(results.hits.count) locations this page · \(results.scannedFiles) files visited · \(results.readBudgetBytes / 1024) / \(ProjectNavigationSearch.maxBytes / 1024) KiB read budget")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if results.continuation != nil {
                        Text("More indexed paths or matching lines remain. Next page reads the next bounded slice.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    } else {
                        Text("End of the chosen indexed scope.").font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    if results.accumulatedSkippedFiles > 0 || results.indexPartial {
                        Label("\(results.accumulatedSkippedFiles) unreadable files or unsupported lexical regions skipped so far." + (results.indexPartial ? " The project index is also partial." : ""), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if results.hits.isEmpty {
                    Text(results.continuation == nil ? "No matching locations on this page." : "No matches on this page; continue or narrow the path scope.")
                        .foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(results.hits, id: \.identityKey) { hit in
                                    Button { selected = hit.identityKey } label: {
                                        HStack(alignment: .top, spacing: 9) {
                                            Image(systemName: hit.symbol?.kind.icon ?? "doc.text.magnifyingglass").foregroundStyle(Color.readableSecondary)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(verbatim: hit.title).font(.callout.weight(.medium))
                                                Text(verbatim: "\(hit.entry.id):\(hit.line)").font(.caption.monospaced()).foregroundStyle(Color.readableSecondary).lineLimit(1).truncationMode(.middle)
                                                if results.hits.contains(where: { $0.entry.id == hit.entry.id && !CodingExactPath.same($0.entry.id, hit.entry.id) }) {
                                                    Text("Distinct UTF-8 · " + CodingExactPath.detail(hit.entry.id)).font(.caption2.monospaced()).foregroundStyle(Color.readableSecondary)
                                                }
                                                Text(verbatim: hit.sample).font(.caption.monospaced()).lineLimit(2)
                                            }
                                            Spacer(minLength: 0)
                                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Color.primary.opacity(selected == hit.identityKey ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).disabled(!ready).id(hit.identityKey)
                                        .accessibilityAddTraits(selected == hit.identityKey ? .isSelected : [])
                                        .onTapGesture(count: 2) { if ready { open(hit) } }
                                }
                            }
                        }.onChange(of: selected) { if let selected = $0 { proxy.scrollTo(selected, anchor: .center) } }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass").font(.title).foregroundStyle(Color.readableSecondary)
                    Text(finding ? "Searching local indexed files…" : "Choose your scope, then search").font(.headline)
                    Text("Each page is bounded to 2,000 paths, 32 MiB, 500 locations and 40 matches per file. No source is read just by typing a query.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(Color.warmAccent) }
            HStack {
                Text("↑ ↓ Select   ↩ Search or open").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Done") { stop(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Open selected location") { if let selectedHit { open(selectedHit) } }
                    .buttonStyle(ActionStyle(.primary)).disabled(!ready || selectedHit == nil)
                    .accessibilityIdentifier("coding-project-navigation-open")
            }
        }.padding(22).frame(width: 790, height: 650).background(WorkspaceBackground())
            .onAppear { query = initialQuery; pathQuery = initialPath; mode = initialMode; changedOnly = initialChangedOnly; focused = true }
            .onChange(of: selected) { _ in onSelectionPresented?(selectedHit?.id) }
            .onDisappear { stop() }
            .onChange(of: input) { _ in
                stop(); results = nil; selected = nil; cursor = nil; priorCursors = []; issue = nil
            }
    }

    private func handle(_ key: ComposerField.Key) -> Bool {
        switch key {
        case .previous, .next:
            guard ready, let hits = results?.hits, !hits.isEmpty else { return true }
            let position = hits.firstIndex(where: { $0.identityKey == selected }) ?? 0
            selected = hits[ShortcutList.move(position, count: hits.count, forward: key == .next)].identityKey
        case .accept:
            if ready, let selectedHit { open(selectedHit) }
            else if !finding { scan(.start) }
        case .dismiss: stop(); dismiss()
        case .tab: return false
        }
        return true
    }

    private func scan(_ direction: Direction) {
        guard current, allowOpen(), !work.reading, !finding else { return }
        let request = input
        guard request.valid else { issue = "Enter a query and keep both filters under 512 UTF-8 bytes."; return }
        let target: ProjectNavigationSearch.Cursor?
        var history = priorCursors
        switch direction {
        case .start: target = nil; history = []
        case .next:
            guard ready, let next = results?.continuation else { return }
            target = next; history.append(cursor)
        case .previous:
            guard ready, !history.isEmpty else { return }
            target = history.removeLast()
        }
        stop(); issue = nil; finding = true
        let token = UUID(); scanID = token
        let captured = index
        let worker = Task.detached(priority: .userInitiated) {
            try await ProjectNavigationSearch.search(request.query, mode: request.mode, changedOnly: request.changedOnly,
                                                     index: captured, path: request.path, cursor: target)
        }
        task = worker
        Task { @MainActor in
            do {
                let value = try await worker.value
                guard scanID == token else { return }
                finding = false; task = nil
                guard current, input == request else { issue = "Project or filters changed. Start a new search."; return }
                results = value; selected = value.hits.first?.identityKey; cursor = target; priorCursors = history
            } catch {
                guard scanID == token else { return }
                finding = false; task = nil
                if !(error is CancellationError) { issue = error.localizedDescription }
            }
        }
    }
    private func stop() { scanID = nil; task?.cancel(); task = nil; finding = false }

    private func open(_ hit: ProjectNavigationSearch.Hit) {
        guard ready, let results else { return }
        do {
            try work.openNavigationResult(hit, results: results)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct CodingSourceOutlineView: View {
    @ObservedObject var work: CodingWorkspace
    let file: ProjectFile
    let snapshot: UUID
    let allowOpen: () -> Bool
    let onSelectionPresented: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var range: NSRange?
    @State private var focused = true
    @State private var selected: String?
    @State private var page: CodingSymbols.SearchPage?
    @State private var applied: Input?
    @State private var cursor: Input?
    @State private var history: [Int] = []
    @State private var finding = false
    @State private var issue: String?
    private static let pageLimit = 150

    init(work: CodingWorkspace, file: ProjectFile, snapshot: UUID, allowOpen: @escaping () -> Bool = { true },
         initialQuery: String = "", onSelectionPresented: @escaping (String?) -> Void = { _ in }) {
        self.work = work; self.file = file; self.snapshot = snapshot; self.allowOpen = allowOpen
        self.onSelectionPresented = onSelectionPresented; _query = State(initialValue: initialQuery)
    }

    private struct Input: Equatable, Sendable { let query: String; let afterLine: Int }
    private var input: Input {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return .init(query: term, afterLine: cursor?.query == term ? cursor?.afterLine ?? 0 : 0)
    }
    private var visible: [CodingSymbol] { applied == input ? page?.symbols ?? [] : [] }
    private var selection: CodingSymbol? { visible.first { $0.id == selected } }
    private var current: Bool { work.index?.snapshot == snapshot && work.file?.sameVersion(as: file) == true && allowOpen() }
    private var ready: Bool { current && !finding && applied == input }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "list.bullet.indent", title: "File outline", detail: file.id)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary)
                ComposerField(text: $query, selection: $range, focused: $focused, fontSize: 14, lines: 1...1,
                              label: "Find a declaration", onKey: handle)
                    .overlay(alignment: .leading) {
                        if query.isEmpty {
                            Text("Find a declaration name or kind").foregroundStyle(Color.readablePlaceholder).allowsHitTesting(false)
                        }
                    }.accessibilityIdentifier("coding-outline-query")
                if finding { ProgressView().controlSize(.small) }
            }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                Text("\(visible.count) declarations on this page").font(.callout.weight(.medium))
                Spacer()
                Text("Page \(history.count + 1)").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                Button { previous() } label: { Label("Previous", systemImage: "chevron.left") }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!ready || history.isEmpty)
                Button { next() } label: { Label("Next page", systemImage: "chevron.right") }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!ready || page?.more != true)
            }
            Text("Query-first lexical outline of this already-open source, not semantic references. Up to 150 matching declarations per page.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if page?.incomplete == true && applied == input {
                Label("A lexical region exceeded the safe scan bound. Later declarations may be unavailable.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
            }
            if !current {
                Label("The selected file, project or conversation changed. Close this outline.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.warmAccent).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                Text(finding ? "Filtering the open source…" : "No matching declarations on this page.")
                    .foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(visible) { symbol in
                                Button { selected = symbol.id } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: symbol.kind.icon).foregroundStyle(Color.readableSecondary)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: symbol.name).font(.callout.weight(.medium))
                                            Text(verbatim: symbol.signature).font(.caption.monospaced()).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                        Text("\(symbol.kind.rawValue) · \(symbol.line)").font(.caption).foregroundStyle(Color.readableSecondary)
                                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(selected == symbol.id ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!ready).id(symbol.id)
                                    .accessibilityAddTraits(selected == symbol.id ? .isSelected : [])
                                    .onTapGesture(count: 2) { if ready { open(symbol) } }
                            }
                        }
                    }.onChange(of: selected) { if let selected = $0 { proxy.scrollTo(selected, anchor: .center) } }
                }
            }
            if let issue { Text(verbatim: issue).foregroundStyle(Color.warmAccent).font(.callout) }
            HStack {
                Text("↑ ↓ Select   ↩ Jump").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Jump to declaration") { if let selection { open(selection) } }.buttonStyle(ActionStyle(.primary))
                    .disabled(!ready || selection == nil)
            }
        }.padding(22).frame(width: 650, height: 555).background(WorkspaceBackground())
            .onAppear { focused = true }
            .onChange(of: query) { _ in cursor = nil; history = [] }
            .onChange(of: selected) { onSelectionPresented($0) }
            .task(id: input) { await search(input) }
    }

    private func search(_ request: Input) async {
        guard current else { return }
        guard request.query.utf8.count <= 512 else { page = nil; applied = request; selected = nil; finding = false; issue = "Keep the filter within 512 UTF-8 bytes."; return }
        finding = true; issue = nil
        let captured = file, limit = Self.pageLimit
        let worker = Task.detached(priority: .userInitiated) {
            CodingSymbols.matching(captured, query: request.query, afterLine: request.afterLine, limit: limit)
        }
        let found = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
        guard current, !Task.isCancelled, input == request else { return }
        page = found; applied = request; selected = found.symbols.first?.id; finding = false
    }
    private func previous() {
        guard ready, let prior = history.popLast() else { return }
        cursor = .init(query: input.query, afterLine: prior)
    }
    private func next() {
        guard ready, page?.more == true, let line = visible.last?.line else { return }
        history.append(input.afterLine); cursor = .init(query: input.query, afterLine: line)
    }
    private func handle(_ key: ComposerField.Key) -> Bool {
        switch key {
        case .previous, .next:
            guard ready, !visible.isEmpty else { return true }
            let position = visible.firstIndex(where: { $0.id == selected }) ?? 0
            selected = visible[ShortcutList.move(position, count: visible.count, forward: key == .next)].id
        case .accept: if let selection { open(selection) }
        case .dismiss: dismiss()
        case .tab: return false
        }
        return true
    }
    private func open(_ symbol: CodingSymbol) {
        guard ready else { return }
        do { try work.openOutlineLocation(symbol, file: file, indexID: snapshot); dismiss() }
        catch { issue = error.localizedDescription }
    }
}
