import Foundation
import SwiftUI

/// Literal find in a loaded, immutable text preview. No regular expressions,
/// source reads, subprocesses or model calls occur during a query.
enum CodingSourceSearch {
    static let maximumMatches = 1000
    static let maximumQueryBytes = 256

    struct Query: Hashable, Sendable {
        let text: String
        let matchCase: Bool

        init(text: String, matchCase: Bool) throws {
            guard text.utf8.count <= CodingSourceSearch.maximumQueryBytes,
                  !text.contains(where: \.isNewline), !text.utf8.contains(0) else {
                throw ProjectProblem("Find a single literal line of up to 256 bytes.")
            }
            self.text = text
            self.matchCase = matchCase
        }
    }

    struct Match: Identifiable, Equatable, Sendable {
        let line: Int
        /// A UTF-16 range within the line; exact for the loaded source only.
        let range: NSRange
        /// A one-based display column in Swift Character units.
        let column: Int
        var id: String { "\(line):\(range.location):\(range.length)" }
    }

    struct Results: Equatable, Sendable {
        let version: CodingSourceVersion
        let query: Query
        let matches: [Match]
        let partial: Bool
    }

    static func lines(_ source: String) -> [String] {
        let parts = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        return parts.isEmpty ? [""] : parts.map(String.init)
    }

    static func search(_ query: Query, in file: ProjectFile) throws -> Results {
        let version = CodingSourceVersion(file)
        guard !query.text.isEmpty else { return Results(version: version, query: query, matches: [], partial: false) }
        var matches: [Match] = []
        let comparison: NSString.CompareOptions = query.matchCase ? [.literal] : [.literal, .caseInsensitive]
        for (index, line) in lines(file.text).enumerated() {
            try Task.checkCancellation()
            let text = line as NSString
            var offset = 0
            while offset < text.length {
                try Task.checkCancellation()
                let range = text.range(of: query.text, options: comparison,
                                       range: NSRange(location: offset, length: text.length - offset))
                guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= text.length else { break }
                offset = NSMaxRange(range)
                // Avoid presenting an invalid highlight through a combining
                // character boundary. The literal match must be representable
                // in exactly the same Swift text the viewer displays.
                guard let converted = Range(range, in: line) else { continue }
                if matches.count == maximumMatches {
                    return Results(version: version, query: query, matches: matches, partial: true)
                }
                let column = line.distance(from: line.startIndex, to: converted.lowerBound) + 1
                matches.append(Match(line: index + 1, range: range, column: column))
            }
        }
        return Results(version: version, query: query, matches: matches, partial: false)
    }

    static func lineNumber(_ raw: String, lineCount: Int) throws -> Int {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(value), number > 0, number <= max(1, lineCount) else {
            throw ProjectProblem("Enter a line number from 1 to \(max(1, lineCount)).")
        }
        return number
    }

    struct Selection: Equatable {
        private(set) var results: Results?
        private(set) var position = 0
        private(set) var revision = 0
        var selected: Match? {
            guard let results, results.matches.indices.contains(position) else { return nil }
            return results.matches[position]
        }
        mutating func replace(_ next: Results?, near line: Int?, preserve: Bool = false) {
            let previous = preserve ? selected?.id : nil
            results = next
            position = 0
            if let next {
                if let previous, let same = next.matches.firstIndex(where: { $0.id == previous }) { position = same }
                else if let line, let following = next.matches.firstIndex(where: { $0.line >= line }) { position = following }
            }
            revision &+= 1
        }
        mutating func move(forward: Bool) {
            guard let results, !results.matches.isEmpty else { return }
            position = (position + (forward ? 1 : results.matches.count - 1)) % results.matches.count
            revision &+= 1
        }
    }
}

/// A distinct focused scene value allows the Mac menu to target the currently
/// visible file rather than the underlying (mounted but hidden) conversation.
struct CodingSourceFindCommands {
    let find: () -> Void
    let next: () -> Void
    let previous: () -> Void
    let goToLine: () -> Void
    let canFind: Bool
    let canNavigate: Bool
}

private struct CodingSourceFindCommandsKey: FocusedValueKey { typealias Value = CodingSourceFindCommands }
extension FocusedValues {
    var codingSourceFind: CodingSourceFindCommands? {
        get { self[CodingSourceFindCommandsKey.self] }
        set { self[CodingSourceFindCommandsKey.self] = newValue }
    }
}

struct CodingGoToLineRequest: Identifiable, Equatable {
    let id = UUID()
    let snapshot: UUID
    let version: CodingSourceVersion
    let path: String
    let lineCount: Int
    let initialLine: Int?
}

struct CodingGoToLineSheet: View {
    let request: CodingGoToLineRequest
    let available: () -> Bool
    let apply: (Int) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var raw: String
    @State private var issue: String?
    @State private var opening = false
    @State private var openingTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    init(request: CodingGoToLineRequest, available: @escaping () -> Bool, apply: @escaping (Int) async throws -> Void) {
        self.request = request; self.available = available; self.apply = apply
        _raw = State(initialValue: request.initialLine.map(String.init) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "number", title: "Go to line", detail: request.path)
            Text("The loaded file has \(request.lineCount) \(request.lineCount == 1 ? "line" : "lines").")
                .font(.callout).foregroundStyle(Color.readableSecondary)
            TextField("Line number", text: $raw).workspaceField().focused($focused)
                .accessibilityIdentifier("coding-go-to-line-input").onSubmit { go() }.disabled(opening)
            if !available() {
                Text("The file or project changed. Close and reopen Go to Line.").foregroundStyle(.orange)
            }
            if let issue { Text(verbatim: issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { openingTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                if opening {
                    ProgressView().controlSize(.small)
                    Text("Checking source…").font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Button("Go to line", action: go).keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(opening || !available() || (try? CodingSourceSearch.lineNumber(raw, lineCount: request.lineCount)) == nil)
            }
        }.padding(22).frame(width: 430).onAppear { focused = true }
            .onChange(of: raw) { _ in issue = nil }
            .onDisappear { openingTask?.cancel() }
    }

    private func go() {
        guard available(), !opening else { return }
        do {
            let number = try CodingSourceSearch.lineNumber(raw, lineCount: request.lineCount)
            opening = true; issue = nil
            openingTask = Task { @MainActor in
                defer { opening = false; openingTask = nil }
                do {
                    try await apply(number)
                    try Task.checkCancellation()
                    dismiss()
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription; focused = true }
                }
            }
        } catch { issue = error.localizedDescription }
    }
}

/// Read-only file preview with locally scoped navigation tools. A selected
/// source is still edited only through Chipmunk's existing reviewed actions.
struct CodingSourceReader: View {
    @ObservedObject var work: CodingWorkspace
    let file: ProjectFile
    let snapshot: UUID
    let allowRead: () -> Bool
    let jump: (CodingGoToLineRequest, Int) async throws -> Void
    let initialFind: String
    let requestedAction: CodingPaletteRequest?
    let validateAction: (CodingPaletteRequest) throws -> Void
    let claimAction: (UUID) -> Bool
    let reportIssue: (String) -> Void
    let reportSurfaceBusy: (Bool) -> Void
    @State private var showingFind = false
    @AppStorage(CodingSyntaxColor.storageKey) private var showSyntaxColors = true
    @State private var query = ""
    @State private var matchCase = false
    @State private var finding = false
    @State private var selection = CodingSourceSearch.Selection()
    @State private var issue: String?
    @State private var copyStatus: String?
    @State private var goToLine: CodingGoToLineRequest?
    @FocusState private var findFocused: Bool

    private struct Input: Equatable, Sendable {
        let version: CodingSourceVersion
        let text: String
        let matchCase: Bool
    }
    private let version: CodingSourceVersion
    private let lines: [String]

    init(work: CodingWorkspace, file: ProjectFile, snapshot: UUID, allowRead: @escaping () -> Bool = { true },
         initialFind: String = "", requestedAction: CodingPaletteRequest? = nil,
         validateAction: @escaping (CodingPaletteRequest) throws -> Void = { _ in },
         claimAction: @escaping (UUID) -> Bool = { _ in false },
         reportIssue: @escaping (String) -> Void = { _ in },
         reportSurfaceBusy: @escaping (Bool) -> Void = { _ in },
         jump: @escaping (CodingGoToLineRequest, Int) async throws -> Void) {
        self.work = work; self.file = file; self.snapshot = snapshot; self.allowRead = allowRead; self.jump = jump
        self.initialFind = initialFind; self.requestedAction = requestedAction; self.claimAction = claimAction
        self.validateAction = validateAction
        self.reportIssue = reportIssue; self.reportSurfaceBusy = reportSurfaceBusy
        version = CodingSourceVersion(file)
        lines = CodingSourceSearch.lines(file.text)
    }

    private var current: Bool {
        work.index?.snapshot == snapshot && work.file?.sameVersion(as: file) == true && !work.showDiff
    }
    private var canFind: Bool { current && !work.reading && allowRead() && goToLine == nil }
    private var input: Input? {
        showingFind && current ? Input(version: version, text: query, matchCase: matchCase) : nil
    }
    private var currentResults: CodingSourceSearch.Results? {
        guard let input, let results = selection.results, results.version == input.version,
              results.query.text == input.text, results.query.matchCase == input.matchCase else { return nil }
        return results
    }
    private var selected: CodingSourceSearch.Match? { currentResults != nil ? selection.selected : nil }
    private var canNavigate: Bool { canFind && !finding && selected != nil }
    private var locationLine: Int? { selected?.line ?? work.line }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: beginFind) { Label("Find", systemImage: "magnifyingglass") }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).accessibilityLabel("Find in source")
                    .help("Find literal text in this loaded file (⌘F)").disabled(!canFind)
                Button(action: beginGoToLine) { Label("Go to line", systemImage: "number") }
                    .buttonStyle(ActionStyle(.quiet, compact: true)).help("Jump to a line number (⌘L)")
                    .disabled(!canFind)
                Menu {
                    Button("Copy relative path") { copy(file.id) }
                    if let line = locationLine, (1...lines.count).contains(line) {
                        Button("Copy relative location") { copy("\(file.id):\(line)") }
                    }
                } label: { Image(systemName: "doc.on.doc") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Copy source location")
                .help("Copy the relative path or line location, not the absolute folder path")
                .disabled(!current)
                if CodingSyntaxColor.Language(path: file.id) != .plain {
                    Button { showSyntaxColors.toggle() } label: {
                        Image(systemName: showSyntaxColors ? "paintpalette.fill" : "paintpalette").frame(width: 24, height: 26)
                            .foregroundStyle(showSyntaxColors ? Color.warmAccent : Color.readableSecondary)
                    }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Show syntax colors")
                        .accessibilityValue(showSyntaxColors ? "On" : "Off")
                        .accessibilityAddTraits(showSyntaxColors ? .isSelected : [])
                        .help(showSyntaxColors ? "Hide local lexical syntax colors" : "Show local lexical syntax colors")
                }
                Spacer(minLength: 1)
                if let copyStatus { Text(copyStatus).font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(1) }
                Text("\(lines.count.formatted()) \(lines.count == 1 ? "line" : "lines")")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary).lineLimit(1)
            }.padding(.horizontal, 9).frame(height: 34)
            Divider()
            if showingFind { findBar }
            CodingSourceLinesView(lines: lines, requestedLine: work.line, matches: currentResults?.matches ?? [],
                                  selected: selected, revision: selection.revision,
                                  sourcePath: file.id, sourceVersion: version, syntaxEnabled: showSyntaxColors)
        }
        .focusedSceneValue(\.codingSourceFind, CodingSourceFindCommands(
            find: beginFind, next: { step(forward: true) }, previous: { step(forward: false) },
            goToLine: beginGoToLine, canFind: canFind, canNavigate: canNavigate))
        .sheet(item: $goToLine) { request in
            CodingGoToLineSheet(request: request, available: {
                current && !work.reading && allowRead() && request.snapshot == snapshot && request.version == version
            }, apply: { number in try await jump(request, number) })
        }
        .task(id: input) { await search(input) }
        .task(id: requestedAction?.id) {
            guard let request = requestedAction, claimAction(request.id) else { return }
            guard request.action.readerAction, canFind, request.stamp.indexID == snapshot,
                  request.stamp.version == version, request.stamp.entryIdentity == CodingExactPath.key(file.id),
                  request.stamp.root == work.root else {
                reportIssue("The source reader changed. Open Search Commands again."); return
            }
            do { try validateAction(request) } catch { reportIssue(error.localizedDescription); return }
            if request.action == .sourceFind { beginFind() } else { beginGoToLine() }
        }
        .onChange(of: goToLine != nil) { reportSurfaceBusy($0) }
        .onDisappear { reportSurfaceBusy(false) }
        .onAppear { if !initialFind.isEmpty { query = initialFind; showingFind = true; findFocused = true } }
        .onChange(of: current) { if !$0 { closeFind(); goToLine = nil } }
    }

    private var findBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                TextField("Find in loaded file", text: $query).textFieldStyle(.plain).focused($findFocused)
                    .accessibilityIdentifier("coding-source-find-query")
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                    .onSubmit { step(forward: true) }
                Button { matchCase.toggle() } label: {
                    Text("Aa").font(.callout.monospaced().weight(.medium)).frame(width: 27, height: 27)
                        .background(Color.warmAccent.opacity(matchCase ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).accessibilityLabel("Match case")
                    .accessibilityValue(matchCase ? "On" : "Off").accessibilityAddTraits(matchCase ? .isSelected : [])
                    .help("Match case")
                if finding { ProgressView().controlSize(.small) }
                else if let currentResults, !currentResults.matches.isEmpty {
                    Text("\(selection.position + 1) of \(currentResults.matches.count)" + (currentResults.partial ? "+" : ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary).lineLimit(1)
                } else if !query.isEmpty && issue == nil {
                    Text("No matches").font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                }
                Button { step(forward: false) } label: { Image(systemName: "chevron.up").frame(width: 27, height: 27) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Previous source match").help("Previous match (⇧⌘G)")
                    .disabled(!canNavigate)
                Button { step(forward: true) } label: { Image(systemName: "chevron.down").frame(width: 27, height: 27) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Next source match").help("Next match (⌘G)")
                    .disabled(!canNavigate)
                Button(action: closeFind) { Image(systemName: "xmark").frame(width: 27, height: 27) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Close source find").help("Close find")
            }
            if let issue {
                Text(verbatim: issue).font(.caption).foregroundStyle(.orange)
            } else if let selected {
                Text("Line \(selected.line) · column \(selected.column)" + (currentResults?.partial == true ? " · first \(CodingSourceSearch.maximumMatches) matches" : ""))
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
            } else if query.isEmpty {
                Text("Literal text only in the loaded source. Refresh files for external edits.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
        }.padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.primary.opacity(0.025)).overlay(alignment: .bottom) { Divider() }
            .onExitCommand(perform: closeFind)
    }

    private func beginFind() {
        guard canFind else { return }
        showingFind = true; findFocused = true
        copyStatus = nil
    }

    private func closeFind() {
        showingFind = false; finding = false; selection.replace(nil, near: nil); issue = nil
        findFocused = false
    }

    private func beginGoToLine() {
        guard canFind else { return }
        goToLine = CodingGoToLineRequest(snapshot: snapshot, version: version, path: file.id,
                                         lineCount: lines.count, initialLine: locationLine)
    }

    private func step(forward: Bool) {
        guard canNavigate else { return }
        selection.move(forward: forward)
    }

    private func copy(_ location: String) {
        guard current else { return }
        copyStatus = MessageClipboard.copy(location) ? "Copied" : "Copy failed"
    }

    private func search(_ request: Input?) async {
        guard let request else { return }
        guard !Task.isCancelled, input == request else { return }
        issue = nil
        let checked: CodingSourceSearch.Query
        do { checked = try CodingSourceSearch.Query(text: request.text, matchCase: request.matchCase) }
        catch { selection.replace(nil, near: nil); finding = false; issue = error.localizedDescription; return }
        let source = file
        let nearby = work.line
        finding = true
        let worker = Task.detached(priority: .userInitiated) { try CodingSourceSearch.search(checked, in: source) }
        do {
            let found = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, input == request, found.version == version else { return }
            let same = selection.results?.query == found.query && selection.results?.version == found.version
            selection.replace(found, near: nearby, preserve: same)
            finding = false
        } catch {
            guard !Task.isCancelled, input == request else { return }
            finding = false; selection.replace(nil, near: nil); issue = error.localizedDescription
        }
    }
}

/// Exact source lines with match-specific styling. Search always uses the
/// immutable displayed bytes; highlights are rebuilt from validated NSRanges.
struct CodingSourceLinesView: View {
    let lines: [String]
    let requestedLine: Int?
    var matches: [CodingSourceSearch.Match] = []
    var selected: CodingSourceSearch.Match? = nil
    var revision = 0
    var sourcePath: String? = nil
    var sourceVersion: CodingSourceVersion? = nil
    var syntaxEnabled = false
    var onSyntaxPresented: ((Bool) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @AppStorage(CodingEditorPreferences.fontSizeKey) private var rawFontSize = CodingEditorPreferences.defaultSize
    @AppStorage(CodingEditorPreferences.lineNumbersKey) private var lineNumbers = true
    @State private var syntaxDocument = CodingSyntaxColor.Document.empty
    @State private var appliedSyntax: SyntaxInput?

    private struct SyntaxInput: Equatable {
        let path: String
        let version: CodingSourceVersion
        static func == (lhs: Self, rhs: Self) -> Bool {
            CodingExactPath.same(lhs.path, rhs.path) && lhs.version == rhs.version
        }
    }
    private var syntaxInput: SyntaxInput? {
        guard syntaxEnabled, let path = sourcePath, let version = sourceVersion, CodingExactPath.same(version.path, path),
              CodingSyntaxColor.Language(path: path) != .plain else { return nil }
        return SyntaxInput(path: path, version: version)
    }
    private var currentSyntax: CodingSyntaxColor.Document {
        guard let syntaxInput, appliedSyntax == syntaxInput else { return .empty }
        return syntaxDocument
    }

    private struct ScrollTarget: Equatable {
        let line: Int?
        let revision: Int
    }
    private var target: ScrollTarget { ScrollTarget(line: selected?.line ?? requestedLine, revision: revision) }

    var body: some View {
        let byLine = Dictionary(grouping: matches, by: \.line)
        let syntax = currentSyntax
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                if syntax.partial {
                    Text("Syntax coloring reached its local token limit; remaining source stays visible as plain text.")
                        .font(.caption2).foregroundStyle(Color.readableSecondary).padding(.horizontal, 8).padding(.vertical, 3)
                }
                if let line = target.line, !(1...max(1, lines.count)).contains(line) {
                    Text("Requested line \(line) is outside the current file. Refresh the diagnostic or search result.")
                        .font(.caption).foregroundStyle(.orange).padding(8)
                }
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { index in
                            let line = index + 1
                            let hits = byLine[line] ?? []
                            HStack(alignment: .top, spacing: 12) {
                                if lineNumbers {
                                    Text("\(line)").monospacedDigit().foregroundStyle(.secondary)
                                        .frame(width: CodingEditorPreferences.numberWidth(rawFontSize), alignment: .trailing)
                                }
                                Text(CodingSyntaxColor.attributed(lines[index], tokens: syntax.lines[line] ?? [],
                                                                    dark: scheme == .dark, find: hits, selected: selected))
                                    .textSelection(.enabled).fixedSize()
                            }.font(.system(size: CodingEditorPreferences.fontSize(rawFontSize), design: .monospaced)).padding(.trailing, 18).padding(.vertical, 2)
                                .background(target.line == line ? Color.warmAccent.opacity(0.12) : .clear).id(line)
                        }
                    }.padding(.vertical, 12)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .onAppear { scroll(target, using: proxy) }
                    .onChange(of: target) { scroll($0, using: proxy) }
            }
        }
        .task(id: syntaxInput) { await tokenize(syntaxInput) }
    }

    private func scroll(_ target: ScrollTarget, using proxy: ScrollViewProxy) {
        if let line = target.line, line > 0, line <= lines.count { proxy.scrollTo(line, anchor: .center) }
    }

    private func tokenize(_ input: SyntaxInput?) async {
        guard !Task.isCancelled, input == syntaxInput else { return }
        syntaxDocument = .empty; appliedSyntax = nil
        guard let input else { onSyntaxPresented?(false); return }
        let captured = lines
        let worker = Task.detached(priority: .utility) { try CodingSyntaxColor.tokenize(lines: captured, path: input.path) }
        do {
            let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, syntaxInput == input else { return }
            syntaxDocument = result; appliedSyntax = input
            onSyntaxPresented?(true)
        } catch {
            // A preview never hides source if lexical coloring is unavailable.
            guard !Task.isCancelled, syntaxInput == input else { return }
            syntaxDocument = .empty; appliedSyntax = nil
        }
    }
}
