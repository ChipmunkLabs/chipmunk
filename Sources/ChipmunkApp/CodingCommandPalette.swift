import Foundation
import CryptoKit
import SwiftUI

enum CodingPaletteAction: String, CaseIterable, Hashable {
    case quickOpen, workingSet, projectSearch, outline, sourceFind, goToLine, guided, plan, investigate
    case gitHistory, newFile, chooseChecks, namedCheck, discoverTests, runnerReadiness, problems, codingActivity
    case askFiles, subagents, batchEdit, mission, taskBoard, refresh, back, forward
    case previousTab, nextTab, closeTab, toggleTabPin, reopenTab
    var info: (title: String, detail: String, icon: String, keywords: String, shortcut: String?) {
        switch self {
        case .quickOpen: ("Quick Open", "Jump to a file or file:line from the current index", "doc.text.magnifyingglass", "file path fuzzy goto open", "⌘P")
        case .workingSet: ("Working set", "Prepare selected paths for the next reviewed source task", "tray.2", "choose context files selection", nil)
        case .projectSearch: ("Search project", "Search local source text or symbols", "magnifyingglass", "grep ripgrep code find symbols", "⇧⌘F")
        case .outline: ("File outline", "Browse declarations in the selected source", "list.bullet.indent", "symbol function class method jump", nil)
        case .sourceFind: ("Find in file", "Find literal text in the current source", "magnifyingglass", "search line matches source", "⌘F")
        case .goToLine: ("Go to line", "Jump to a numeric line in the current source", "number", "goto location jump source", "⌘L")
        case .guided: ("Guided coding task", "Open setup for a reviewed implementation and verification", "checklist", "agent implement fix test task", nil)
        case .plan: ("Plan project changes", "Open planning setup with prepared candidate paths", "list.clipboard", "design architecture review source", nil)
        case .investigate: ("Investigate an issue", "Review bounded source excerpts and search for evidence before planning an implementation", "magnifyingglass.circle", "investigation diagnose understand evidence focused source analysis debugging", nil)
        case .gitHistory: ("Git history", "Inspect commits and working changes", "clock.arrow.circlepath", "git diff log branch changes review", nil)
        case .newFile: ("New project file", "Review a filename and contents before creating it", "doc.badge.plus", "create file local write", nil)
        case .chooseChecks: ("Run checks", "Choose a local preset and review its command", "play.circle", "terminal command build lint test verify", nil)
        case .namedCheck: ("Choose test by name", "Review a filtered test command", "testtube.2", "test filter suite runner verification", nil)
        case .runnerReadiness: ("Local check readiness", "Inspect local fixed runner paths and recognized project manifests without running commands", "wrench.and.screwdriver", "installed tools toolchain dependencies python swift rust readiness check environment", nil)
        case .discoverTests: ("Discover tests", "Browse locally discovered test candidates", "list.bullet.rectangle", "test navigator suite discover inspect", nil)
        case .problems: ("Problems", "Inspect diagnostics from the last approved check", "exclamationmark.triangle", "error warning diagnostics output", "⇧⌘P")
        case .codingActivity: ("Coding activity", "Inspect current and recent local coding actions", "clock.arrow.circlepath", "terminal logs results receipts history", nil)
        case .askFiles: ("Ask about files", "Open question setup with prepared paths", "text.bubble", "question explain source context", nil)
        case .subagents: ("Code Subagents", "Review setup for independent specialist contributors", "person.3", "agents team parallel review", nil)
        case .batchEdit: ("Edit multiple files", "Open setup for a reviewed multi-file change", "square.on.square", "batch edit patch implementation", nil)
        case .mission: ("Coding mission", "Organize an owner-authored sequence of reviewed coding tasks", "flag.checkered", "mission checklist multi step goal checkpoints project plan", nil)
        case .taskBoard: ("Project task board", "Browse saved Guided, Subagent and recovery records in this project", "rectangle.grid.1x2", "jobs sessions history resume inspect tasks workflow progress", "⌥⌘T")
        case .refresh: ("Refresh project files", "Reload the current project index locally", "arrow.clockwise", "rescan reload tree filesystem", nil)
        case .previousTab: ("Previous file tab", "Switch to the previous available open file", "chevron.left", "switch tab files keyboard editor", "⌥⌘[")
        case .nextTab: ("Next file tab", "Switch to the next available open file", "chevron.right", "switch tab files keyboard editor", "⌥⌘]")
        case .closeTab: ("Close current file tab", "Close the reader tab without changing the file", "xmark", "close tab editor", nil)
        case .toggleTabPin: ("Toggle current tab pin", "Pin or unpin the selected reader tab", "pin", "pin keep tab", nil)
        case .reopenTab: ("Reopen last closed file", "Open the last available closed or replaced tab with fresh source", "arrow.uturn.backward", "reopen restore tab editor", nil)
        case .back: ("Previous file location", "Go back in the local reader history", "chevron.left", "back navigate history", "⌘[")
        case .forward: ("Next file location", "Go forward in the local reader history", "chevron.right", "forward navigate history", "⌘]")
        }
    }
    var usesSources: Bool { [.guided, .plan, .investigate, .askFiles, .subagents, .batchEdit].contains(self) }
    var requiresIdleModel: Bool { usesSources || [.newFile, .gitHistory].contains(self) }
    var readerAction: Bool { self == .goToLine || self == .sourceFind }
    var fileTabAction: Bool { [.previousTab, .nextTab, .closeTab, .toggleTabPin, .reopenTab].contains(self) }
    var actionBarAction: Bool { [.chooseChecks, .namedCheck, .discoverTests, .runnerReadiness, .problems, .codingActivity, .askFiles, .subagents, .batchEdit].contains(self) }
}

/// Availability is shown before selection; unavailable rows explain how to
/// proceed. This value is metadata only and reads no project source or logs.
struct CodingPaletteContext: Equatable {
    var hasIndex = false, reading = false, routingBlocked = false, busy = false, waiting = false
    var sourceScopeBlocked = false
    var generating = false, surfaceBusy = false, hasSource = false, outlineAvailable = false
    var hasGit = false, sourcePreparationOK = false, hasProblems = false, canBack = false, canForward = false
    var hasTab = false, canPinTab = false, canPreviousTab = false, canNextTab = false, canReopenTab = false

    func reason(for action: CodingPaletteAction) -> String? {
        if routingBlocked { return "Finish the current workspace transition first." }
        if !hasIndex { return "Open a project folder in Code first." }
        if sourceScopeBlocked && ![CodingPaletteAction.refresh, .codingActivity, .taskBoard].contains(action) {
            return "Project indexing is paused. Choose the supported repository root or refresh before source work."
        }
        if surfaceBusy { return "Close the current coding setup or review first." }
        if action == .codingActivity && !waiting { return nil }
        if action == .taskBoard && !waiting && !reading { return nil }
        if waiting { return "Review or discard the pending coding action first." }
        if busy || reading { return "Wait for the current project operation to finish." }
        if action.requiresIdleModel && generating { return "Wait for the current model request to finish." }
        if action.usesSources && !sourcePreparationOK { return "Review the working set before starting a source task." }
        switch action {
        case .sourceFind, .goToLine: return hasSource ? nil : "Open a source file instead of its diff first."
        case .outline: return outlineAvailable ? nil : "Open a supported source file first."
        case .gitHistory: return hasGit ? nil : "This project has no indexed Git branch."
        case .problems: return hasProblems ? nil : "No approved check output for this project and chat."
        case .back: return canBack ? nil : "No previous file location."
        case .forward: return canForward ? nil : "No next file location."
        case .previousTab: return canPreviousTab ? nil : "No other available file tab."
        case .nextTab: return canNextTab ? nil : "No other available file tab."
        case .closeTab: return hasTab ? nil : "Choose an open file tab first."
        case .toggleTabPin: return canPinTab ? nil : "Choose a file tab or unpin another one."
        case .reopenTab: return canReopenTab ? nil : "No recently closed file in this index." 
        default: return nil
        }
    }

    @MainActor init(model: ChatViewModel, surfaceBusy: Bool = false) {
        let work = model.coding, actions = model.projectActions
        self.init(hasIndex: work.index != nil, reading: work.reading,
                  routingBlocked: model.resetting || model.changingProvider || model.branchingChat,
                  busy: actions.busy || work.workingSetChecking, waiting: actions.waiting, generating: model.isGenerating,
                  surfaceBusy: surfaceBusy, hasSource: work.file != nil && !work.showDiff,
                  outlineAvailable: work.file.map { CodingSymbols.supports($0.id) } == true && !work.showDiff,
                  hasGit: work.index?.branch != nil, sourcePreparationOK: work.canPrepareSources,
                  hasProblems: actions.outputRoot == work.root && actions.outputSession == model.current?.id && !actions.output.isEmpty,
                  canBack: work.canNavigateHistory(forward: false), canForward: work.canNavigateHistory(forward: true),
                  hasTab: work.entry.flatMap { work.tabs.item($0.id) } != nil,
                  canPinTab: work.entry.flatMap { work.tabs.item($0.id) }.map { $0.pinned || work.tabs.pinnedCount < CodingFileTabs.maxPinned } == true,
                  canPreviousTab: work.canSwitchFileTab(forward: false), canNextTab: work.canSwitchFileTab(forward: true),
                  canReopenTab: work.canReopenFileTab, sourceScopeBlocked: work.index?.sourceScopeBlocked == true)
    }
    init(hasIndex: Bool = false, reading: Bool = false, routingBlocked: Bool = false, busy: Bool = false,
         waiting: Bool = false, generating: Bool = false, surfaceBusy: Bool = false, hasSource: Bool = false,
         outlineAvailable: Bool = false, hasGit: Bool = false, sourcePreparationOK: Bool = false,
         hasProblems: Bool = false, canBack: Bool = false, canForward: Bool = false,
         hasTab: Bool = false, canPinTab: Bool = false, canPreviousTab: Bool = false,
         canNextTab: Bool = false, canReopenTab: Bool = false, sourceScopeBlocked: Bool = false) {
        self.hasIndex = hasIndex; self.reading = reading; self.routingBlocked = routingBlocked
        self.sourceScopeBlocked = sourceScopeBlocked
        self.busy = busy; self.waiting = waiting; self.generating = generating; self.surfaceBusy = surfaceBusy
        self.hasSource = hasSource; self.outlineAvailable = outlineAvailable; self.hasGit = hasGit
        self.sourcePreparationOK = sourcePreparationOK; self.hasProblems = hasProblems
        self.canBack = canBack; self.canForward = canForward
        self.hasTab = hasTab; self.canPinTab = canPinTab; self.canPreviousTab = canPreviousTab
        self.canNextTab = canNextTab; self.canReopenTab = canReopenTab
    }
}

/// One-shot window handoff between the palette sheet and the requested setup.
/// No source bytes or process commands are retained here.
struct CodingPaletteRequest: Identifiable, Equatable {
    let id: UUID
    let action: CodingPaletteAction
    let stamp: Stamp

    struct Stamp: Equatable {
        let root: ProjectFolderScope
        let indexID: UUID
        let session: String?
        let entry: String?
        let entryIdentity: Data?
        let version: CodingSourceVersion?
        let showDiff: Bool
        let workingSet: CodingWorkingSet
        let navigation: CodingNavigationTrail
        let tabs: CodingFileTabs?
        let outputDigest: Data?
        let outputRequestID: UUID?
        let routeDigest: Data?
    }

    @MainActor static func capture(_ action: CodingPaletteAction, model: ChatViewModel, surfaceBusy: Bool = false) throws -> Self {
        if let reason = CodingPaletteContext(model: model, surfaceBusy: surfaceBusy).reason(for: action) { throw ProjectProblem(reason) }
        return Self(id: UUID(), action: action, stamp: try currentStamp(action, model: model))
    }

    @MainActor func validate(model: ChatViewModel, surfaceBusy: Bool = false) throws {
        if let reason = CodingPaletteContext(model: model, surfaceBusy: surfaceBusy).reason(for: action) { throw ProjectProblem(reason) }
        guard try Self.currentStamp(action, model: model) == stamp else {
            throw ProjectProblem("The project, chat, file or prepared selection changed. Open Search Commands again.")
        }
    }

    @MainActor private static func currentStamp(_ action: CodingPaletteAction, model: ChatViewModel) throws -> Stamp {
        let work = model.coding
        guard let index = work.index else { throw ProjectProblem("Open a project folder in Code first.") }
        return Stamp(root: index.root, indexID: index.snapshot, session: model.current?.id,
                     entry: work.entry?.id, entryIdentity: CodingExactPath.optionalKey(work.entry?.id), version: work.file.map(CodingSourceVersion.init),
                     showDiff: work.showDiff, workingSet: work.workingSet, navigation: work.navigation,
                     tabs: action.fileTabAction ? work.tabs : nil,
                     outputDigest: action == .problems ? Data(SHA256.hash(data: Data(model.projectActions.output.utf8))) : nil,
                     outputRequestID: action == .problems ? model.projectActions.lastTestObservation?.requestID : nil,
                     routeDigest: action.usesSources ? Data(SHA256.hash(data: Data([model.endpoint?.url.absoluteString ?? "", model.selectedModel, model.selectedEffort ?? "", model.reviewedLocalClientID?.uuidString ?? ""].joined(separator: "\u{0}").utf8))) : nil)
    }
}

enum PaletteCategory: String, CaseIterable {
    case all = "All", workspace = "Workspace", code = "Coding", templates = "Drafts"
}
enum PaletteAction: Hashable { case workspace(WorkspaceCommand), code(CodingPaletteAction) }
struct PaletteRow: Identifiable, Equatable {
    let id: PaletteAction
    let title: String, detail: String, icon: String, keywords: String
    let category: PaletteCategory
    let shortcut: String?
    let disabledReason: String?
}

enum PaletteCatalog {
    static func rows(context: CodingPaletteContext, workspaceBlocked: Bool, streaming: Bool, codeFirst: Bool) -> [PaletteRow] {
        let workspace = WorkspaceCommand.allCases.map { action in
            let info = action.info
            return PaletteRow(id: .workspace(action), title: info.title, detail: info.detail, icon: info.icon,
                              keywords: action.rawValue, category: action.template == nil ? .workspace : .templates,
                              shortcut: workspaceShortcut(action),
                              disabledReason: workspaceBlocked ? "Finish the current workspace transition first." :
                                streaming && (action == .new || action.template != nil) ? "Wait for this reply to finish." : nil)
        }
        let coding = CodingPaletteAction.allCases.map { action in
            let info = action.info
            return PaletteRow(id: .code(action), title: info.title, detail: info.detail, icon: info.icon,
                              keywords: info.keywords, category: .code, shortcut: info.shortcut, disabledReason: context.reason(for: action))
        }
        let pages = workspace.filter { $0.category == .workspace }
        let drafts = workspace.filter { $0.category == .templates }
        return (codeFirst ? coding + pages : pages + coding) + drafts
    }
    private static func workspaceShortcut(_ action: WorkspaceCommand) -> String? {
        switch action {
        case .chat: "⌘1"
        case .chip: "⌘2"
        case .team: "⌘3"
        case .artifact: "⌘4"
        case .plugins: "⌘5"
        case .code: "⌘6"
        case .review: "⌘7"
        case .schedule: "⌘8"
        case .mac: "⌘9"
        case .new: "⌘N"
        case .settings: "⌘,"
        case .find: "⌥⌘F"
        case .scratch: "⌥⌘V"
        case .stats: "⌥⌘U"
        default: nil
        }
    }
    static func search(_ rows: [PaletteRow], query: String, category: PaletteCategory) -> [PaletteRow] {
        let scoped = rows.filter { category == .all || $0.category == category }
        let term = normalize(String(query.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "/" }))
        guard !term.isEmpty else { return scoped }
        return scoped.enumerated().compactMap { offset, row -> (PaletteRow, Int, Int)? in
            guard let rank = rank(row, term: term) else { return nil }
            return (row, rank, offset)
        }.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if (a.0.disabledReason == nil) != (b.0.disabledReason == nil) { return a.0.disabledReason == nil }
            return a.2 < b.2
        }.map(\.0)
    }
    private static func normalize<S: StringProtocol>(_ text: S) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func rank(_ row: PaletteRow, term: String) -> Int? {
        let title = normalize(row.title), keys = normalize(row.keywords), body = normalize(row.detail)
        if title == term || keys == term { return 0 }
        if title.hasPrefix(term) { return 1 }
        if title.contains(term) { return 2 }
        if keys.split(separator: " ").contains(where: { $0 == term }) { return 3 }
        let terms = term.split(whereSeparator: \.isWhitespace)
        if terms.allSatisfy({ title.contains($0) || keys.contains($0) }) { return 4 }
        if terms.allSatisfy({ title.contains($0) || keys.contains($0) || body.contains($0) }) { return 5 }
        guard terms.count == 1, term.count >= 2 else { return nil }
        var remainder = title.filter { !$0.isWhitespace }[...]
        for char in term {
            guard let index = remainder.firstIndex(of: char) else { return nil }
            remainder = remainder[remainder.index(after: index)...]
        }
        return 6
    }
}
