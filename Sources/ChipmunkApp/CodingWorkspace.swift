import ChipmunkCore
import Darwin
import SwiftUI

@MainActor
final class CodingWorkspace: ObservableObject {
    @Published private(set) var index: ProjectIndex?
    @Published private(set) var entry: ProjectEntry?
    @Published private(set) var file: ProjectFile?
    @Published private(set) var diff: ReviewPatch?
    @Published private(set) var reading = false
    @Published private(set) var issue: String?
    @Published var line: Int?
    @Published var showDiff = false
    @Published private(set) var navigation = CodingNavigationTrail()
    @Published private(set) var workingSet = CodingWorkingSet()
    @Published private(set) var tabs = CodingFileTabs()
    @Published private(set) var tabIssue: String?
    @Published private(set) var workingSetIssue: String?
    @Published private(set) var workingSetChecking = false
    private var workingSetClaim: UUID?
    private var operation: Task<Void, Never>?
    private var epoch = 0
    var root: ProjectFolderScope? { index?.root }

    func close() {
        invalidateWorkingSetClaim()
        operation?.cancel()
        operation = nil
        epoch += 1
        index = nil
        navigation = CodingNavigationTrail()
        workingSet = CodingWorkingSet(); workingSetIssue = nil
        tabs = CodingFileTabs(); tabIssue = nil
        clearSelection()
        reading = false
        issue = nil
    }

    private func clearSelection() {
        entry = nil
        file = nil
        diff = nil
        line = nil
        showDiff = false
    }

    func open(_ url: URL) {
        close()
        do { refresh(try ProjectFolderScope(url)) }
        catch { issue = error.localizedDescription }
    }

    /// Receipt-backed local starter creation returned an exact root scope.
    /// Never reopen its URL into a potentially replaced folder identity.
    func openStarterProject(_ scope: ProjectFolderScope, repair: StarterRepair = .bounds) throws {
        guard index == nil, !reading else { throw ProjectProblem("Close the current project before opening the practice folder.") }
        Darwin.close(try scope.openRoot())
        close()
        refresh(scope, selecting: repair.source)
    }

    func open(_ source: ProjectWatch, projects: ChatProjects) throws {
        guard let path = source.projectPath(in: projects) else { throw ProjectProblem("Link this project again.") }
        let scope = try source.openRoot(path)
        _ = try source.read(from: scope)
        close()
        refresh(scope, selecting: source.relative)
    }

    func refresh(_ supplied: ProjectFolderScope? = nil, selecting: String? = nil) {
        guard let scope = supplied ?? root else { return }
        invalidateWorkingSetClaim()
        operation?.cancel()
        epoch += 1
        let ticket = epoch, prior = selecting ?? entry?.id
        let priorLine = selecting == nil ? line : nil
        let priorChanges = selecting == nil && showDiff
        rememberCurrentTab()
        if let root, root != scope {
            navigation = CodingNavigationTrail(); workingSet = CodingWorkingSet(); workingSetIssue = nil
            tabs = CodingFileTabs(); tabIssue = nil
        }
        // Refreshing the same displayed path updates its bytes without
        // branching or discarding the reader's forward navigation history.
        let preserving: NavigationMove? = {
            guard selecting == nil, let position = navigation.position,
                  let location = navigation.current, CodingExactPath.same(location.path, prior) else { return nil }
            return NavigationMove(position: position, location: location)
        }()
        reading = true
        issue = nil
        clearSelection()
        operation = Task {
            do {
                let next = try await ProjectIndex.load(scope)
                guard !Task.isCancelled, epoch == ticket else { return }
                workingSet.reconcile(in: next); workingSetIssue = nil
                tabs.reconcile(in: next); tabIssue = nil
                index = next
                reading = false
                if let prior, let entry = next.entries.first(where: { CodingExactPath.same($0.id, prior) }) {
                    performSelection(entry, line: priorLine, changes: priorChanges, expectedVersion: nil, moving: preserving)
                } else if selecting != nil { issue = "The watched file is missing from the current index." }
            } catch {
                guard epoch == ticket else { return }
                reading = false
                issue = error.localizedDescription
            }
        }
    }

    func select(_ selected: ProjectEntry, line number: Int? = nil, changes: Bool = false,
                expectedVersion: CodingSourceVersion? = nil) {
        performSelection(selected, line: number, changes: changes, expectedVersion: expectedVersion, moving: nil)
    }

    private struct NavigationMove {
        let position: Int
        let location: CodingNavigationTrail.Location
    }

    private func performSelection(_ selected: ProjectEntry, line number: Int?, changes: Bool,
                                  expectedVersion: CodingSourceVersion?, moving: NavigationMove?,
                                  clampRestoredLine: Bool = false) {
        guard let index, index.entries.contains(where: { CodingExactPath.same($0.id, selected.id) && $0 == selected }) else { return }
        operation?.cancel()
        epoch += 1
        let ticket = epoch
        rememberCurrentTab()
        clearSelection()
        entry = selected
        reading = true
        issue = nil
        operation = Task {
            defer { if ticket == epoch { reading = false } }
            do {
                try await index.validateCurrentEligibility([selected])
                guard ticket == epoch, !Task.isCancelled else { return }
                if selected.missing, !index.root.missing(selected.id) {
                    throw ProjectProblem("This deleted entry changed. Refresh the project before opening its diff.")
                }
                let current = try selected.missing ? nil : index.root.read(selected.id)
                if let expectedVersion {
                    guard let current, CodingSourceVersion(current) == expectedVersion else {
                        throw ProjectProblem("This search location refers to an older file version. Refresh and search again.")
                    }
                }
                guard ticket == epoch, !Task.isCancelled else { return }
                let displayedLine: Int?
                if clampRestoredLine, let current, let number {
                    displayedLine = (1...max(1, CodingSourceSearch.lines(current.text).count)).contains(number) ? number : nil
                } else { displayedLine = number }
                var patch: ReviewPatch?
                var differenceIssue: String?
                if selected.change != nil {
                    do {
                        // The exact Git diff helper itself performs pre/post
                        // eligibility, metadata and working-byte checks.
                        patch = try await index.difference(for: selected, current: current)
                    } catch {
                        try Task.checkCancellation()
                        // A missing or stale Git baseline may prevent a
                        // diff without revoking permission to inspect the
                        // freshly revalidated working source. Never show a
                        // partial/wrong diff; surface the exact error.
                        guard let current else { throw error }
                        try await index.validateCurrentEligibility([selected])
                        guard try index.root.read(selected.id).sameVersion(as: current) else { throw error }
                        differenceIssue = "Git diff unavailable: " + error.localizedDescription
                    }
                } else {
                    try await index.validateCurrentEligibility([selected])
                    if let current, try !index.root.read(selected.id).sameVersion(as: current) {
                        throw ProjectProblem("The selected source changed while opening. Refresh and try again.")
                    }
                }
                guard ticket == epoch, !Task.isCancelled else { return }
                file = current
                line = displayedLine
                diff = patch
                issue = differenceIssue
                showDiff = patch != nil && (selected.missing || changes)
                if let moving { navigation.commit(moving.position, expected: moving.location) }
                else { navigation.record(.init(path: selected.id, line: displayedLine, changes: showDiff)) }
                do {
                    try tabs.visit(selected, location: .init(path: selected.id, line: displayedLine, changes: showDiff), in: index)
                    tabIssue = nil
                } catch { tabIssue = error.localizedDescription }
            } catch {
                guard ticket == epoch, !Task.isCancelled else { return }
                issue = error.localizedDescription
            }
        }
    }

    private func historyDestination(in index: ProjectIndex, forward: Bool) -> Int? {
        let available = Set(index.entries.map { CodingExactPath.key($0.id) })
        // A failed read of a new path never records that path. Back first
        // returns to the last successful display instead of skipping it.
        if !forward, let position = navigation.position, let current = navigation.current,
           !CodingExactPath.same(current.path, entry?.id), available.contains(CodingExactPath.key(current.path)) { return position }
        return navigation.destination(forward: forward, availableExact: available)
    }

    func canNavigateHistory(forward: Bool) -> Bool {
        guard let index, !reading else { return false }
        return historyDestination(in: index, forward: forward) != nil
    }

    func navigateHistory(forward: Bool) {
        guard let index, !reading, let position = historyDestination(in: index, forward: forward) else { return }
        let location = navigation.locations[position]
        guard let entry = index.entries.first(where: { CodingExactPath.same($0.id, location.path) }) else { return }
        performSelection(entry, line: entry.missing ? nil : location.line, changes: location.changes,
                         expectedVersion: nil, moving: NavigationMove(position: position, location: location))
    }

    /// Opening is an explicit local read of a current, indexed relative path.
    /// The typed term never becomes a filesystem path or process argument.
    /// Pin the selected read version before the asynchronous view update.
    func openQuickFile(_ hit: CodingQuickOpen.Hit, results: CodingQuickOpen.Results,
                       stillAllowed: () -> Bool = { true }) async throws {
        guard let index, !reading, stillAllowed(),
              CodingQuickOpen.permitted(hit, in: results, current: index, currentPath: entry?.id) else {
            throw ProjectProblem("The project index or current file changed. Open Quick Open again.")
        }
        try await index.validateCurrentEligibility([hit.entry])
        try Task.checkCancellation()
        guard self.index?.snapshot == index.snapshot, !reading, stillAllowed(),
              CodingQuickOpen.permitted(hit, in: results, current: index, currentPath: entry?.id) else {
            throw ProjectProblem("The project index or current file changed. Open Quick Open again.")
        }
        if hit.entry.missing {
            guard hit.line == nil, index.root.missing(hit.id) else {
                throw ProjectProblem("The deleted file changed. Refresh files before opening it.")
            }
            select(hit.entry, changes: true)
        } else {
            let reviewed = try index.root.read(hit.id)
            if let line = hit.line {
                let count = reviewed.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
                guard (1...max(1, count)).contains(line) else {
                    throw ProjectProblem("Line \(line) is outside this file's current \(max(1, count)) lines.")
                }
            }
            select(hit.entry, line: hit.line, expectedVersion: CodingSourceVersion(reviewed))
        }
    }
    /// Go to a numeric line in the exact loaded and still-current source;
    /// no model invocation or edit. A file changed outside Chipmunk must be
    /// refreshed rather than jumping to an obsolete displayed position.
    func jumpToLine(_ request: CodingGoToLineRequest, line number: Int,
                    stillAllowed: () -> Bool = { true }) async throws {
        guard let index, index.snapshot == request.snapshot, !reading, !showDiff, stillAllowed(),
              let entry, let file, CodingExactPath.same(entry.id, request.path), CodingExactPath.same(file.id, request.path),
              CodingSourceVersion(file) == request.version else {
            throw ProjectProblem("The selected file or project changed. Open Go to Line again.")
        }
        func current() -> Bool {
            self.index?.snapshot == index.snapshot && self.root == index.root &&
                CodingExactPath.same(self.entry?.id, entry.id) && self.entry == entry && self.file?.sameVersion(as: file) == true &&
                !reading && !showDiff && stillAllowed()
        }
        try await index.validateCurrentEligibility([entry])
        try Task.checkCancellation()
        guard current() else { throw ProjectProblem("The selected source changed. Open Go to Line again.") }
        let live = try index.root.read(request.path)
        try await index.validateCurrentEligibility([entry])
        try Task.checkCancellation()
        guard current(), try index.root.read(request.path).sameVersion(as: live) else { throw ProjectProblem("The selected source changed. Open Go to Line again.") }
        guard file.sameVersion(as: live) else {
            throw ProjectProblem("The file changed on disk. Refresh before jumping to a line.")
        }
        let lineCount = CodingSourceSearch.lines(live.text).count
        guard lineCount == request.lineCount, (1...lineCount).contains(number) else {
            throw ProjectProblem("Line \(number) is outside the current file's \(lineCount) lines.")
        }
        line = number
        let location = CodingNavigationTrail.Location(path: file.id, line: number, changes: false)
        navigation.record(location)
        tabs.remember(location)
    }
    private func rememberCurrentTab() {
        guard let entry, tabs.item(entry.id) != nil, CodingExactPath.same(file?.id, entry.id) || (entry.missing && diff != nil) else { return }
        tabs.remember(.init(path: entry.id, line: line, changes: showDiff))
    }

    private func tabIndex(_ snapshot: UUID) throws -> ProjectIndex {
        guard let index, index.snapshot == snapshot, tabs.isCurrent(index), !reading else {
            throw ProjectProblem("The project index changed. Refresh before opening a file tab.")
        }
        return index
    }

    /// A tab is only a path and last reader location, never old source.
    /// Re-read through the current index and pin that fresh version before
    /// committing the asynchronous reader selection.
    private func openTabLocation(_ location: CodingNavigationTrail.Location, index: ProjectIndex) throws {
        guard let entry = index.entries.first(where: { CodingExactPath.same($0.id, location.path) }), ProjectFolderScope.permitted(entry.id) else {
            throw ProjectProblem("This tab is no longer indexed. Refresh or close it.")
        }
        if entry.missing {
            guard index.root.missing(entry.id) else { throw ProjectProblem("The deleted file changed. Refresh the project.") }
            select(entry, changes: true)
        } else {
            // Do not pre-read on the calling MainActor. The central async
            // source selection checks current eligibility before the first
            // fresh read, then clamps a stale saved line on that exact text.
            performSelection(entry, line: location.line, changes: location.changes,
                             expectedVersion: nil, moving: nil, clampRestoredLine: true)
        }
    }

    func openFileTab(_ path: String, snapshot: UUID) throws {
        do {
            let index = try tabIndex(snapshot)
            guard let item = tabs.item(path), item.available else { throw ProjectProblem("This file tab is no longer available.") }
            rememberCurrentTab()
            // The active tab location may have changed since item lookup.
            try openTabLocation(tabs.item(path)?.location ?? item.location, index: index)
            tabIssue = nil
        } catch { tabIssue = error.localizedDescription; throw error }
    }

    func canSwitchFileTab(forward: Bool) -> Bool {
        !reading && index.map(tabs.isCurrent) == true && tabs.destination(from: entry?.id, forward: forward) != nil
    }

    func switchFileTab(forward: Bool, snapshot: UUID) throws {
        do {
            _ = try tabIndex(snapshot)
            guard let destination = tabs.destination(from: entry?.id, forward: forward) else {
                throw ProjectProblem("No other available file tab.")
            }
            try openFileTab(destination, snapshot: snapshot)
        } catch { tabIssue = error.localizedDescription; throw error }
    }

    func toggleFileTabPin(_ path: String, snapshot: UUID) throws {
        do { let index = try tabIndex(snapshot); try tabs.togglePin(path, in: index); tabIssue = nil }
        catch { tabIssue = error.localizedDescription; throw error }
    }

    func closeFileTab(_ path: String, snapshot: UUID) throws {
        do {
            let index = try tabIndex(snapshot)
            let active = CodingExactPath.same(entry?.id, path)
            rememberCurrentTab()
            let next = try tabs.close(path, active: entry?.id, in: index)
            tabIssue = nil
            if active {
                operation?.cancel(); operation = nil; epoch += 1
                clearSelection(); reading = false; issue = nil
                if let next { try openFileTab(next, snapshot: snapshot) }
            }
        } catch { tabIssue = error.localizedDescription; throw error }
    }

    func closeOtherUnpinnedTabs(snapshot: UUID) throws {
        do {
            let index = try tabIndex(snapshot)
            guard let current = entry?.id else { throw ProjectProblem("Choose a file tab first.") }
            try tabs.closeOtherUnpinned(keeping: current, in: index)
            tabIssue = nil
        } catch { tabIssue = error.localizedDescription; throw error }
    }

    var canReopenFileTab: Bool {
        guard let index, !reading else { return false }
        return tabs.reopenCandidate(in: index) != nil
    }

    func reopenLastFileTab(snapshot: UUID) throws {
        do {
            let index = try tabIndex(snapshot)
            guard let location = tabs.reopenCandidate(in: index) else { throw ProjectProblem("No recently closed file is in the current project index.") }
            rememberCurrentTab()
            try openTabLocation(location, index: index)
            tabIssue = nil
        } catch { tabIssue = error.localizedDescription; throw error }
    }

    /// Explicit Edit/Quote/feedback preparation checks that the already
    /// displayed snapshot is still in the exact current eligible index.
    /// No model call, write, or quote insertion is authorized here.
    func reviewDisplayedFile(_ supplied: ProjectFile, snapshot: UUID,
                             stillAllowed: () -> Bool = { true }) async throws -> ProjectFile {
        guard let index, index.snapshot == snapshot, !index.sourceScopeBlocked,
              let entry, CodingExactPath.same(entry.id, supplied.id), !entry.missing, !reading,
              file?.sameVersion(as: supplied) == true, stillAllowed() else {
            throw ProjectProblem("Open a current eligible source file first.")
        }
        let changes = showDiff
        func current() -> Bool {
            self.index?.snapshot == index.snapshot && root == index.root && CodingExactPath.same(self.entry?.id, entry.id) && self.entry == entry &&
                file?.sameVersion(as: supplied) == true && !reading && showDiff == changes && stillAllowed()
        }
        try await index.validateCurrentEligibility([entry])
        try Task.checkCancellation()
        guard current() else { throw ProjectProblem("The displayed source or project changed.") }
        let fresh = try index.root.read(entry.id, byteLimit: max(1, supplied.byteCount))
        guard fresh.sameVersion(as: supplied) else { throw ProjectProblem("Source changed. Refresh before editing or quoting.") }
        try await index.validateCurrentEligibility([entry])
        try Task.checkCancellation()
        guard current(), try index.root.read(entry.id, byteLimit: max(1, supplied.byteCount)).sameVersion(as: fresh) else {
            throw ProjectProblem("Source changed. Refresh before editing or quoting.")
        }
        return fresh
    }

    func dismissTabIssue() { tabIssue = nil }

    /// Candidate rows are a local, explicit selection. Editing the set uses
    /// an exact current index; invoking a task only prefills candidate names.
    private func workingIndex(_ snapshot: UUID) throws -> ProjectIndex {
        guard let index, !index.sourceScopeBlocked, index.snapshot == snapshot, !reading, workingSet.isCurrent(index) else {
            throw ProjectProblem("The project index changed. Reopen the working set.")
        }
        return index
    }

    private func invalidateWorkingSetClaim() {
        workingSetClaim = nil; workingSetChecking = false
    }

    func addWorkingPath(_ entry: ProjectEntry, snapshot: UUID) async throws {
        guard !workingSetChecking else { throw ProjectProblem("Wait for the current working-set selection.") }
        let token = UUID(), original = workingSet
        workingSetClaim = token; workingSetChecking = true
        defer { if workingSetClaim == token { invalidateWorkingSetClaim() } }
        do {
            let index = try workingIndex(snapshot)
            try await index.validateCurrentEligibility([entry])
            try Task.checkCancellation()
            guard workingSetClaim == token, try workingIndex(snapshot).root == index.root, workingSet == original else {
                throw ProjectProblem("The project or prepared paths changed. Choose again.")
            }
            var candidate = original
            try candidate.add(entry, in: index)
            try await index.validateCurrentEligibility([entry])
            try Task.checkCancellation()
            guard workingSetClaim == token, try workingIndex(snapshot).root == index.root, workingSet == original else {
                throw ProjectProblem("The project or prepared paths changed. Choose again.")
            }
            workingSet = candidate; workingSetIssue = nil
        } catch {
            if workingSetClaim == token && !Task.isCancelled { workingSetIssue = error.localizedDescription }
            throw error
        }
    }

    func recheckWorkingSetSizes(snapshot: UUID) async throws {
        guard !workingSetChecking else { throw ProjectProblem("Wait for the current working-set selection.") }
        let token = UUID(), original = workingSet
        workingSetClaim = token; workingSetChecking = true
        defer { if workingSetClaim == token { invalidateWorkingSetClaim() } }
        do {
            let index = try workingIndex(snapshot)
            let wanted = Set(original.paths.map(CodingExactPath.key))
            let entries = index.entries.filter { !$0.missing && wanted.contains(CodingExactPath.key($0.id)) }
            try await index.validateCurrentEligibility(entries)
            try Task.checkCancellation()
            guard workingSetClaim == token, try workingIndex(snapshot).root == index.root, workingSet == original else {
                throw ProjectProblem("The project or prepared paths changed. Choose again.")
            }
            let candidate = try original.remeasured(in: index)
            try await index.validateCurrentEligibility(entries)
            try Task.checkCancellation()
            guard workingSetClaim == token, try workingIndex(snapshot).root == index.root, workingSet == original else {
                throw ProjectProblem("The project or prepared paths changed. Choose again.")
            }
            workingSet = candidate; workingSetIssue = nil
        } catch {
            if workingSetClaim == token && !Task.isCancelled { workingSet.invalidateEstimates(); workingSetIssue = error.localizedDescription }
            throw error
        }
    }

    func removeWorkingPath(_ path: String, snapshot: UUID) throws {
        guard !workingSetChecking else { throw ProjectProblem("Wait for the current working-set selection.") }
        do {
            let index = try workingIndex(snapshot)
            try workingSet.remove(path, in: index)
            workingSetIssue = nil
        } catch { workingSetIssue = error.localizedDescription; throw error }
    }

    func clearWorkingSet(snapshot: UUID) throws {
        guard !workingSetChecking else { throw ProjectProblem("Wait for the current working-set selection.") }
        do {
            let index = try workingIndex(snapshot)
            try workingSet.clear(in: index)
            workingSetIssue = nil
        } catch { workingSetIssue = error.localizedDescription; throw error }
    }

    func toggleWorkingPath(_ entry: ProjectEntry, snapshot: UUID) async {
        do {
            if workingSet.contains(entry.id) { try removeWorkingPath(entry.id, snapshot: snapshot) }
            else { try await addWorkingPath(entry, snapshot: snapshot) }
        } catch {} // The visible workingSetIssue contains the exact reason.
    }

    func actionSourceNames(in index: ProjectIndex) throws -> Set<String> {
        guard !workingSetChecking else { throw ProjectProblem("Wait for the current working-set selection.") }
        let current = try workingIndex(index.snapshot)
        guard current.root == index.root else { throw ProjectProblem("The opened project changed. Choose sources again.") }
        return try workingSet.sourceNames(in: current, current: entry)
    }

    var canPrepareSources: Bool {
        guard let index, !index.sourceScopeBlocked else { return false }
        return (try? actionSourceNames(in: index)) != nil
    }

    func dismissWorkingSetIssue() { workingSetIssue = nil }

    func openNavigationResult(_ hit: ProjectNavigationSearch.Hit, results: ProjectNavigationSearch.Results) throws {
        guard let index, ProjectNavigationSearch.permitted(hit, in: results, current: index), !reading else {
            throw ProjectProblem("The project index changed. Refresh and search again.")
        }
        select(hit.entry, line: hit.line, expectedVersion: hit.version)
    }

    func openOutlineLocation(_ symbol: CodingSymbol, file supplied: ProjectFile, indexID: UUID) throws {
        guard let index, index.snapshot == indexID, let entry, CodingExactPath.same(entry.id, supplied.id),
              file?.sameVersion(as: supplied) == true, !reading, symbol.line > 0,
              CodingSymbols.matching(supplied, query: symbol.name, afterLine: symbol.line - 1, limit: 1).symbols.first == symbol else {
            throw ProjectProblem("The selected source changed. Refresh its outline.")
        }
        select(entry, line: symbol.line, expectedVersion: CodingSourceVersion(supplied))
    }
}

struct CodeWorkspaceView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let back: () -> Void
    var requestedAction: CodingPaletteRequest? = nil
    var claimAction: (UUID) -> Bool = { _ in false }
    var reportActionIssue: (String) -> Void = { _ in }
    var reportSurfaceBusy: (Bool) -> Void = { _ in }
    @State private var actionBarRequest: CodingPaletteRequest?
    @State private var readerRequest: CodingPaletteRequest?
    @State private var actionBarBusy = false
    @State private var readerBusy = false
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var query = ""
    @State private var changesOnly = false
    @State private var matches: [ProjectIndex.Match] = []
    @State private var incomplete = false
    @State private var finding = false
    @State private var showingFiles = true
    @State private var replacingReview = false
    @State private var showingExecutionSafety = false
    @State private var landingDiscovery: ModelDiscoveryStamp?
    @State private var landingDiscoveryChoice: (stamp: ModelDiscoveryStamp, selection: ModelDiscoveryStamp.Selection)?
    @State private var guiding = false
    @State private var guidingSession: String?
    @State private var guidingRecoveryID: UUID?
    @State private var showingStarter = false
    @State private var starterSession: String?
    @State private var starterScope: ProjectFolderScope?
    @State private var starterRepair = StarterRepair.bounds
    @State private var guidingPractice: StarterRepair?
    @State private var guidingMode = CodingWorkflowMode.repair
    @State private var taskBoardPresentation: ProjectTaskBoardPresentation?
    @State private var missionPresentation: CodingMissionPresentation?
    @State private var stagedMissionAction: CodingMissionNavigationRequest?
    @State private var actionBarMissionAction: CodingMissionNavigationRequest?
    @State private var stagedTaskBoardAction: ProjectTaskBoardRequest?
    @State private var actionBarTaskBoardAction: ProjectTaskBoardRequest?
    @State private var guidingGoal = ""
    @State private var guidingNames: Set<String> = []
    @State private var creatingFile = false
    @State private var showingGitHistory = false
    @State private var projectNavigation: ProjectSearchPresentation?
    @State private var outlinePresentation: OutlinePresentation?
    @State private var quickOpen: CodingQuickOpenPresentation?
    @State private var showingPlanner = false
    @State private var investigationPresentation: InvestigationPresentation?
    @State private var stagedInvestigation: InvestigationHandoff?
    @State private var plannerIndex: ProjectIndex?
    @State private var plannerCandidates: Set<String> = []
    @State private var plannerInitial: Set<String> = []
    @State private var workingSetPresentation: CodingWorkingSetPresentation?
    @State private var sourcePreparationIssue: String?
    @State private var preparingSourceAction = false
    @State private var sourceActionTask: Task<Void, Never>?
    @State private var newFileSession: String?

    private var projectURL: URL? {
        guard case .local(let path) = model.projects.folder(for: model.current?.id) else { return nil }
        return URL(fileURLWithPath: path)
    }
    private var canNavigateProject: Bool {
        !work.reading && !work.workingSetChecking && !preparingSourceAction && !actions.busy && !actions.waiting && !model.resetting && !model.changingProvider
    }
    private var canStartCodingAction: Bool { canNavigateProject && !model.isGenerating }
    private var canUseIndexedScope: Bool { work.index?.sourceScopeBlocked == false }
    private var canStartIndexedAction: Bool { canStartCodingAction && canUseIndexedScope }
    private var canStartSourceAction: Bool { canStartIndexedAction && work.canPrepareSources }
    private var paletteSurfaceBusy: Bool {
        guiding || creatingFile || showingGitHistory || projectNavigation != nil || outlinePresentation != nil || showingPlanner || investigationPresentation != nil ||
        quickOpen != nil || workingSetPresentation != nil || taskBoardPresentation != nil || missionPresentation != nil || showingStarter || replacingReview || showingExecutionSafety || landingDiscovery != nil || actionBarBusy || readerBusy || preparingSourceAction || work.workingSetChecking
    }

    private struct InvestigationPresentation: Identifiable {
        let id = UUID()
        let index: ProjectIndex
        let session: String?
        let endpoint: LocalAPIEndpoint?
        let modelID: String
        let effort: String?
        let clientID: UUID?
        let names: Set<String>
    }
    private struct InvestigationHandoff {
        let presentation: InvestigationPresentation
        let handoff: ProjectCodePlanHandoff
    }

    private struct Search: Equatable {
        let query: String
        let changes: Bool
    }
    private struct OutlinePresentation: Identifiable {
        let id = UUID()
        let file: ProjectFile
        let snapshot: UUID
        let session: String?
    }
    private struct ProjectSearchPresentation: Identifiable {
        let id = UUID()
        let index: ProjectIndex
        let session: String?
        let mode: ProjectNavigationSearch.Mode
        let query: String
        let changesOnly: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !guiding {
                CodingWorkspaceStatusBar(model: model, canChangeModel: canNavigateProject && !model.branchingChat,
                                         showModelSettings: { navigate(.models) },
                                         showSafety: { showingExecutionSafety = true })
            }
            if let brief = actions.brief {
                HStack(spacing: 9) {
                    Image(systemName: "quote.bubble").foregroundStyle(Color.warmAccent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Feedback from \(brief.author)").font(.callout.weight(.semibold))
                        Text(verbatim: brief.body).font(.callout).lineLimit(2).foregroundStyle(Color.readableSecondary)
                    }
                    Spacer(minLength: 0)
                    if let file = work.file {
                        Button("Use for edit…") { prepareDisplayedSource(file, action: .brief) }
                            .buttonStyle(ActionStyle(.primary, compact: true))
                            .disabled(!canNavigateProject)
                            .help(file.id)
                    } else { Text("Choose a file").font(.caption) }
                    Button { actions.clearBrief() } label: { Image(systemName: "xmark").frame(width: 26, height: 26) }
                        .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Clear feedback")
                }.padding(.horizontal, 16).padding(.vertical, 9)
                Divider()
            }
            if let index = work.index {
                if guiding {
                    CodingWorkflowView(model: model, work: work, actions: actions, root: index.root,
                                       session: guidingSession, back: { guidingPractice = nil; guiding = false }, initialGoal: guidingGoal,
                                       names: guidingNames, initialRecoveryID: guidingRecoveryID, initialMode: guidingMode,
                                       initialPractice: guidingPractice)
                } else {
                codingToolbar(index)
                if starterScope == index.root {
                    StarterCodingWalkthrough(repair: starterRepair, available: canNavigateProject, canGuide: canStartSourceAction,
                                              guide: { startPractice(index) }, openReadme: { openStarterReadme(index) },
                                              discoverTests: openStarterTests, dismiss: { starterScope = nil })
                }
                if let issue = work.workingSet.issue ?? sourcePreparationIssue ?? work.workingSetIssue {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(verbatim: issue).font(.caption).lineLimit(2).help(issue)
                        Spacer(minLength: 2)
                        Button("Working set…") { openWorkingSet(index) }
                            .buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!canNavigateProject)
                        if work.workingSet.issue == nil {
                            Button { sourcePreparationIssue = nil; work.dismissWorkingSetIssue() } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).accessibilityLabel("Dismiss working-set notice")
                        }
                    }.foregroundStyle(.orange).padding(.horizontal, 16).padding(.vertical, 3)
                }
                CodeActionBar(model: model, actions: actions, work: work, root: index.root, openGuided: openReviewedGuided,
                              requestedAction: actionBarRequest, claimAction: { id in
                                  guard actionBarRequest?.id == id else { return false }
                                  actionBarRequest = nil; return true
                              }, requestedTaskBoardAction: actionBarTaskBoardAction, claimTaskBoardAction: { id in
                                  guard actionBarTaskBoardAction?.id == id else { return false }
                                  actionBarTaskBoardAction = nil; return true
                              }, requestedMissionAction: actionBarMissionAction, claimMissionAction: { id in
                                  guard actionBarMissionAction?.id == id else { return false }
                                  actionBarMissionAction = nil; return true
                              }, reportIssue: reportActionIssue, revealReader: { showingFiles = false }, reportSurfaceBusy: { actionBarBusy = $0 })
                if !work.tabs.items.isEmpty || work.canReopenFileTab { fileTabs(index) }
                if let issue = work.tabIssue {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(verbatim: issue).font(.caption).lineLimit(2).help(issue)
                        Spacer(minLength: 0)
                        Button { work.dismissTabIssue() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss tab notice")
                    }.foregroundStyle(.orange).padding(.horizontal, 16).padding(.vertical, 4)
                }
                if index.sourceScopeBlocked {
                    CodingBlockedProjectView(issue: index.issue, available: canNavigateProject,
                                             chooseFolder: choose, refresh: { work.refresh() })
                } else {
                GeometryReader { bounds in
                    let narrow = bounds.size.width < 720
                    HStack(spacing: 0) {
                        if showingFiles || work.entry == nil {
                            browser(index, narrow: narrow)
                                .frame(width: narrow ? bounds.size.width : 250)
                            Divider()
                        }
                        if !narrow || (!showingFiles && work.entry != nil) {
                            editor
                        }
                    }
                }
                }
                }
            } else {
                landing
            }
        }
        .onChange(of: work.index?.root) { nextRoot in
            if starterScope != nextRoot { starterScope = nil }
            guidingPractice = nil
            sourceActionTask?.cancel()
            showingStarter = false; landingDiscoveryChoice = nil; landingDiscovery = nil
            guiding = false; creatingFile = false; showingGitHistory = false; projectNavigation = nil; outlinePresentation = nil; showingPlanner = false; quickOpen = nil
            plannerIndex = nil; plannerCandidates = []; plannerInitial = []; investigationPresentation = nil; stagedInvestigation = nil; workingSetPresentation = nil; sourcePreparationIssue = nil
            query = ""; changesOnly = false; showingFiles = true
            actionBarRequest = nil; readerRequest = nil; actionBarBusy = false; readerBusy = false
            guidingRecoveryID = nil; guidingMode = .repair; taskBoardPresentation = nil; stagedTaskBoardAction = nil; actionBarTaskBoardAction = nil
            missionPresentation = nil; stagedMissionAction = nil; actionBarMissionAction = nil
            actions.invalidate()
        }
        .onChange(of: CodingExactPath.optionalKey(work.entry?.id)) { selection in if selection != nil { showingFiles = false } }
        .onAppear {
            if work.entry != nil { showingFiles = false }
            reportSurfaceBusy(paletteSurfaceBusy)
        }
        .onDisappear { sourceActionTask?.cancel(); reportSurfaceBusy(false) }
        .onChange(of: paletteSurfaceBusy) { reportSurfaceBusy($0) }
        .task(id: requestedAction?.id) {
            guard let requestedAction, claimAction(requestedAction.id) else { return }
            do { try openPaletteAction(requestedAction) }
            catch { reportActionIssue(error.localizedDescription) }
        }
        .sheet(isPresented: $showingPlanner) {
            if let index = plannerIndex {
                ProjectCodePlanView(model: model, work: work, actions: actions, index: index, openGuided: openReviewedGuided,
                                    selectedPaths: plannerCandidates, initialPaths: plannerInitial)
            }
        }
        .sheet(item: $investigationPresentation, onDismiss: finishInvestigation) { presentation in
            CodingInvestigationView(model: model, work: work, actions: actions, index: presentation.index,
                                    sessionID: presentation.session, selectedPaths: presentation.names, openGuided: { handoff in
                guard investigationPresentation?.id == presentation.id, stagedInvestigation == nil,
                      investigationCurrent(presentation) else { throw ProjectProblem("The original investigation or model route changed.") }
                try handoff.validate(in: presentation.index)
                stagedInvestigation = .init(presentation: presentation, handoff: handoff)
            })
        }
        .sheet(item: $missionPresentation, onDismiss: finishMissionHandoff) { presentation in
            CodingMissionView(model: model, work: work, store: model.codingMissions, history: model.workflowRecovery,
                              subagents: model.subagentHistory, index: presentation.index,
                              openGuided: { handoff in
                                  try stageMission(try .init(presentation: presentation, destination: .guided(handoff), model: model))
                              }, openCandidate: { handoff in
                                  try stageMission(try .init(presentation: presentation, destination: .candidate(handoff), model: model))
                              }, openRecovery: { id in
                                  try stageMission(try .recovery(id, presentation: presentation, model: model))
                              }, openCandidateHistory: { reportID, resultID in
                                  try stageMission(try .candidateHistory(reportID, resultID: resultID, presentation: presentation, model: model))
                              })
        }
        .sheet(isPresented: $showingStarter) {
            StarterCodingProjectView(model: model) { scope, repair in
                guard model.current?.id == starterSession, work.index == nil, !work.reading,
                      !actions.busy, !actions.waiting, !model.isGenerating, !model.resetting,
                      !model.changingProvider, !model.branchingChat else {
                    throw ProjectProblem("Return to the original empty Code workspace before opening this folder.")
                }
                try work.openStarterProject(scope, repair: repair)
                starterRepair = repair; starterScope = scope
            }
        }
        .sheet(item: $taskBoardPresentation, onDismiss: finishTaskBoardHandoff) { presentation in
            ProjectTaskBoardView(model: model, presentation: presentation) { request in
                try request.validate(model: model)
                guard stagedTaskBoardAction == nil else { throw ProjectProblem("A saved task is already being opened.") }
                stagedTaskBoardAction = request
            }
        }
        .sheet(item: $workingSetPresentation) { presentation in
            CodingWorkingSetView(work: work, presentation: presentation, allowModify: { canNavigateProject })
        }
        .sheet(item: $quickOpen) { presentation in
            CodingQuickOpenView(work: work, presentation: presentation, allowOpen: { canNavigateProject })
        }
        .sheet(isPresented: $showingExecutionSafety) { CodingExecutionSafetyView() }
        .sheet(item: $landingDiscovery, onDismiss: finishLandingDiscovery) { presentation in
            LocalServerDiscoveryView(selectionLabel: presentation.label, select: { row in
                guard landingDiscoveryCurrent(presentation), landingDiscoveryChoice == nil,
                      let selection = presentation.selection(row) else {
                    reportActionIssue("The Code workspace or model route changed while discovery was open. Find servers again.")
                    return
                }
                landingDiscoveryChoice = (presentation, selection)
            })
        }
        .sheet(item: $projectNavigation) { presentation in
            ProjectNavigationView(work: work, index: presentation.index, allowOpen: {
                canNavigateProject && model.current?.id == presentation.session &&
                work.index?.snapshot == presentation.index.snapshot
            }, initialQuery: presentation.query, initialMode: presentation.mode,
               initialChangedOnly: presentation.changesOnly)
        }
        .sheet(item: $outlinePresentation) { presentation in
            CodingSourceOutlineView(work: work, file: presentation.file, snapshot: presentation.snapshot, allowOpen: {
                canNavigateProject && model.current?.id == presentation.session
            })
        }
        .sheet(isPresented: $showingGitHistory) {
            if let root = work.root {
                ProjectGitHistoryView(model: model, work: work, root: root)
            }
        }
        .sheet(isPresented: $creatingFile) {
            if let root = work.root {
                ProjectNewFileView(model: model, work: work, actions: actions, root: root, session: newFileSession, openGuided: openReviewedGuided)
            }
        }
        .confirmationDialog("Open this file in Code Review?", isPresented: $replacingReview, titleVisibility: .visible) {
            Button("Replace current review", role: .destructive) { openReview() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The current patch, results and local notes will be cleared.") }
    }

    private func openPaletteAction(_ request: CodingPaletteRequest) throws {
        try request.validate(model: model, surfaceBusy: paletteSurfaceBusy)
        guard let index = work.index else { throw ProjectProblem("Open a project folder first.") }
        switch request.action {
        case .quickOpen: openQuickOpen(index)
        case .workingSet: openWorkingSet(index)
        case .projectSearch: openProjectSearch(index, mode: .symbols)
        case .outline: try openOutline()
        case .guided: startGuided(index)
        case .plan: preparePlan(index)
        case .investigate: startInvestigation(index)
        case .gitHistory: showingGitHistory = true
        case .newFile: newFileSession = model.current?.id; creatingFile = true
        case .mission: openMission()
        case .taskBoard: openTaskBoard()
        case .previousTab: try work.switchFileTab(forward: false, snapshot: index.snapshot); showingFiles = false
        case .nextTab: try work.switchFileTab(forward: true, snapshot: index.snapshot); showingFiles = false
        case .closeTab:
            guard let path = work.entry?.id else { throw ProjectProblem("Choose a file tab first.") }
            try work.closeFileTab(path, snapshot: index.snapshot)
        case .toggleTabPin:
            guard let path = work.entry?.id else { throw ProjectProblem("Choose a file tab first.") }
            try work.toggleFileTabPin(path, snapshot: index.snapshot)
        case .reopenTab: try work.reopenLastFileTab(snapshot: index.snapshot); showingFiles = false
        case .refresh: work.refresh()
        case .back: work.navigateHistory(forward: false)
        case .forward: work.navigateHistory(forward: true)
        case .sourceFind, .goToLine:
            showingFiles = false
            readerRequest = request
        case .chooseChecks, .namedCheck, .discoverTests, .runnerReadiness, .problems, .codingActivity, .askFiles, .subagents, .batchEdit:
            actionBarRequest = request
        }
    }

    private func openMission() {
        guard canNavigateProject, canUseIndexedScope, !model.branchingChat else { return }
        missionPresentation = CodingMissionPresentation(model: model)
    }

    private func stageMission(_ request: CodingMissionNavigationRequest) throws {
        guard missionPresentation?.id == request.presentation.id, stagedMissionAction == nil else {
            throw ProjectProblem("The Mission presentation changed or a task is already being opened.")
        }
        try request.validate(model: model)
        stagedMissionAction = request
    }

    private func finishMissionHandoff() {
        guard let request = stagedMissionAction else { return }
        stagedMissionAction = nil
        do {
            try request.validate(model: model)
            guard !paletteSurfaceBusy else { throw ProjectProblem("Close current coding tools before opening a Mission task.") }
            switch request.destination {
            case .guided(let handoff): try openReviewedGuided(handoff)
            case .recovery(let saved):
                guidingSession = model.current?.id; guidingGoal = ""; guidingNames = []
                guidingRecoveryID = saved.entry.id.record; guidingMode = .repair; guiding = true
            case .candidate, .candidateHistory:
                actionBarMissionAction = request
            }
        } catch { reportActionIssue(error.localizedDescription) }
    }

    private func openTaskBoard() {
        guard !work.reading, !actions.waiting, !model.resetting, !model.changingProvider, !model.branchingChat else { return }
        taskBoardPresentation = ProjectTaskBoardPresentation(model: model)
    }

    /// A second sheet opens only after the dashboard has dismissed. Inspect
    /// the existing exact record; never resume, run or restore from this tap.
    private func finishTaskBoardHandoff() {
        guard let request = stagedTaskBoardAction else { return }
        stagedTaskBoardAction = nil
        do {
            try request.validate(model: model)
            guard !paletteSurfaceBusy else { throw ProjectProblem("Close current coding tools before inspecting a saved task.") }
            switch request.entry.id.kind {
            case .guided:
                guidingSession = model.current?.id
                guidingGoal = ""; guidingNames = []
                guidingRecoveryID = request.entry.id.record; guidingMode = .repair
                guiding = true
            case .subagents, .batch, .creation:
                actionBarTaskBoardAction = request
            }
        } catch { reportActionIssue(error.localizedDescription) }
    }

    /// Keep the primary task and keyboard access available at narrower Mac
    /// window widths. Less-used commands move to a native overflow menu.
    private func codingToolbar(_ index: ProjectIndex) -> some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 850
            let compact = bounds.size.width < 480
            HStack(spacing: 7) {
                Button { startGuided(index) } label: {
                    if compact { Image(systemName: "checklist") }
                    else { Label("Guided coding task", systemImage: "checklist") }
                }.buttonStyle(ActionStyle(.primary, compact: true))
                    .accessibilityLabel("Guided coding task").help("Start a reviewed coding task")
                    .disabled(!canStartSourceAction)
                Button { openQuickOpen(index) } label: {
                    if compact { Image(systemName: "doc.text.magnifyingglass") }
                    else { Label("Quick Open", systemImage: "doc.text.magnifyingglass") }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .keyboardShortcut("p", modifiers: .command)
                    .accessibilityLabel("Quick Open").help("Jump to an indexed file (⌘P)")
                    .disabled(!canNavigateProject || !canUseIndexedScope)
                Button { openProjectSearch(index, mode: .symbols) } label: {
                    if wide { Label("Search project…", systemImage: "magnifyingglass") }
                    else { Image(systemName: "magnifyingglass") }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .accessibilityLabel("Search project").help("Find source text or symbols (⇧⌘F)")
                    .disabled(!canNavigateProject || !canUseIndexedScope)
                if wide {
                    Button { newFileSession = model.current?.id; creatingFile = true } label: {
                        Label("New file…", systemImage: "doc.badge.plus")
                    }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!canStartIndexedAction)
                    Menu {
                        Button("Plan project changes") { preparePlan(index) }
                        Button("Investigate an issue") { startInvestigation(index) }
                    } label: { Label("Plan & investigate", systemImage: "list.clipboard") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Plan and investigate")
                        .disabled(!canStartSourceAction)
                    if index.branch != nil {
                        Button { showingGitHistory = true } label: {
                            Label("Git history", systemImage: "clock.arrow.circlepath")
                        }.buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!canStartCodingAction)
                    }
                } else {
                    Menu {
                        Button("New file…") { newFileSession = model.current?.id; creatingFile = true }
                            .disabled(!canStartIndexedAction)
                        Button("Plan project changes") { preparePlan(index) }.disabled(!canStartSourceAction)
                        Button("Investigate an issue") { startInvestigation(index) }.disabled(!canStartSourceAction)
                        if index.branch != nil {
                            Button("Git history") { showingGitHistory = true }.disabled(!canStartCodingAction)
                        }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More coding actions")
                        .disabled(!canNavigateProject)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }.frame(height: 38)
    }

    private func openProjectSearch(_ index: ProjectIndex, mode: ProjectNavigationSearch.Mode,
                                   query: String = "", changesOnly: Bool = false) {
        guard canNavigateProject, !index.sourceScopeBlocked, work.index?.snapshot == index.snapshot else { return }
        projectNavigation = .init(index: index, session: model.current?.id, mode: mode,
                                  query: query, changesOnly: changesOnly)
    }

    private func openOutline() throws {
        guard canNavigateProject, let file = work.file, !work.showDiff, CodingSymbols.supports(file.id),
              let snapshot = work.index?.snapshot else {
            throw ProjectProblem("Open a current supported source file before using Outline.")
        }
        outlinePresentation = .init(file: file, snapshot: snapshot, session: model.current?.id)
    }

    private func startPractice(_ index: ProjectIndex) {
        guard canStartSourceAction, starterScope == index.root, work.index?.snapshot == index.snapshot else { return }
        guidingNames = [starterRepair.source]
        guidingSession = model.current?.id; guidingGoal = starterRepair.goal
        guidingRecoveryID = nil; guidingMode = .repair; guidingPractice = starterRepair
        sourcePreparationIssue = nil; guiding = true
    }

    private func startGuided(_ index: ProjectIndex) {
        guard canStartSourceAction else { return }
        do {
            guidingNames = try work.actionSourceNames(in: index)
            guidingSession = model.current?.id; guidingGoal = ""; guidingRecoveryID = nil; guidingMode = .repair
            sourcePreparationIssue = nil; guiding = true
        } catch { sourcePreparationIssue = error.localizedDescription }
    }

    private func preparePlan(_ index: ProjectIndex) {
        guard canStartSourceAction else { return }
        do {
            plannerCandidates = try work.actionSourceNames(in: index)
            // Candidate names are prefilled, never silently submitted. When
            // more paths than the initial disclosure cap were selected, let
            // the owner explicitly choose the initial subset in Plan.
            plannerInitial = plannerCandidates.count <= ProjectCodePlanRequest.maxInitial ? plannerCandidates : []
            plannerIndex = index; sourcePreparationIssue = nil; showingPlanner = true
        } catch { sourcePreparationIssue = error.localizedDescription }
    }

    private func startInvestigation(_ index: ProjectIndex) {
        guard canStartSourceAction, investigationPresentation == nil, stagedInvestigation == nil else { return }
        do {
            let paths = try work.actionSourceNames(in: index)
            sourcePreparationIssue = nil
            investigationPresentation = .init(index: index, session: model.current?.id, endpoint: model.endpoint,
                modelID: model.selectedModel, effort: model.selectedEffort, clientID: model.reviewedLocalClientID, names: paths)
        } catch { sourcePreparationIssue = error.localizedDescription }
    }

    private func investigationCurrent(_ presentation: InvestigationPresentation) -> Bool {
        work.root == presentation.index.root && work.index?.snapshot == presentation.index.snapshot &&
            work.index?.sourceScopeBlocked == false && !work.reading && !actions.busy && !actions.waiting &&
            !model.isGenerating && !model.resetting && !model.changingProvider && !model.branchingChat &&
            model.current?.id == presentation.session && model.endpoint == presentation.endpoint &&
            model.selectedModel.utf8.elementsEqual(presentation.modelID.utf8) && model.selectedEffort == presentation.effort &&
            model.reviewedLocalClientID == presentation.clientID
    }

    private func finishInvestigation() {
        guard let staged = stagedInvestigation else { return }
        stagedInvestigation = nil
        do {
            guard investigationCurrent(staged.presentation) else { throw ProjectProblem("The investigation scope or model route changed before opening Guided setup.") }
            try openReviewedGuided(staged.handoff)
        } catch { sourcePreparationIssue = error.localizedDescription }
    }

    private func openWorkingSet(_ index: ProjectIndex) {
        guard canNavigateProject, !index.sourceScopeBlocked, work.index?.snapshot == index.snapshot else { return }
        sourcePreparationIssue = nil
        workingSetPresentation = CodingWorkingSetPresentation(index: index)
    }

    private func openReviewedGuided(_ handoff: ProjectCodePlanHandoff) throws {
        guard let current = work.index, !current.sourceScopeBlocked, !work.reading, !actions.busy, !actions.waiting,
              !model.isGenerating, !model.resetting, !model.changingProvider else {
            throw ProjectProblem("Finish current work before starting a new Guided task.")
        }
        try handoff.validate(in: current)
        guidingGoal = handoff.goal; guidingNames = handoff.names; guidingRecoveryID = nil
        guidingMode = handoff.verificationOnly ? .verifyOnly : .repair
        guidingSession = model.current?.id
        showingPlanner = false; guiding = true
    }

    private func openQuickOpen(_ index: ProjectIndex) {
        guard canNavigateProject, !index.sourceScopeBlocked, work.index?.snapshot == index.snapshot else { return }
        quickOpen = CodingQuickOpenPresentation(index: index, recentPaths: work.navigation.recentPaths, currentPath: work.entry?.id)
    }

    private var header: some View {
        HStack(spacing: 10) {
            BackToChat(action: back)
            if work.index != nil && !guiding {
                HStack(spacing: 2) {
                    Button { work.navigateHistory(forward: false) } label: {
                        Image(systemName: "chevron.left").frame(width: 22, height: 28)
                    }.buttonStyle(WorkspaceButtonStyle()).keyboardShortcut("[", modifiers: .command)
                        .accessibilityLabel("Previous file location").help("Previous file location (⌘[)")
                        .disabled(!canNavigateProject || !work.canNavigateHistory(forward: false))
                    Button { work.navigateHistory(forward: true) } label: {
                        Image(systemName: "chevron.right").frame(width: 22, height: 28)
                    }.buttonStyle(WorkspaceButtonStyle()).keyboardShortcut("]", modifiers: .command)
                        .accessibilityLabel("Next file location").help("Next file location (⌘])")
                        .disabled(!canNavigateProject || !work.canNavigateHistory(forward: true))
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 2) {
                Text(work.root?.url.lastPathComponent ?? "Code").font(.headline).lineLimit(1).truncationMode(.middle)
                if let branch = work.index?.branch {
                    Label(branch, systemImage: "arrow.triangle.branch").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.help(work.root?.url.path ?? "Code workspace")
            Spacer(minLength: 0)
            if work.reading { ProgressView().controlSize(.small) }
            if let index = work.index, !guiding {
                Button(action: openMission) {
                    Image(systemName: "flag.checkered").frame(width: 26, height: 28)
                }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Coding mission")
                    .help("Organize a sequence of reviewed coding tasks").disabled(!canNavigateProject || !canUseIndexedScope || model.branchingChat)
                Button(action: openTaskBoard) {
                    Image(systemName: "rectangle.grid.1x2").frame(width: 27, height: 28)
                }.buttonStyle(WorkspaceButtonStyle()).keyboardShortcut("t", modifiers: [.command, .option])
                    .accessibilityLabel("Project task board")
                    .help("Inspect saved coding tasks, reports and recovery (⌥⌘T)")
                    .disabled(work.reading || actions.waiting || model.resetting || model.changingProvider || model.branchingChat)
                Button { openWorkingSet(index) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: work.workingSet.issue != nil ? "exclamationmark.triangle" : work.workingSet.staleEstimates ? "clock.arrow.circlepath" : "tray.2")
                        Text("\(work.workingSet.items.count)").font(.caption.monospacedDigit())
                    }.frame(height: 28).padding(.horizontal, 3)
                        .foregroundStyle(work.workingSet.issue != nil ? Color.orange : work.workingSet.items.isEmpty ? Color.readableSecondary : Color.warmAccent)
                }.buttonStyle(WorkspaceButtonStyle())
                    .accessibilityLabel("Working set").accessibilityValue("\(work.workingSet.items.count) of \(CodingWorkingSet.maxFiles) paths" + (work.workingSet.issue != nil ? ", review required" : work.workingSet.staleEstimates ? ", old size estimates" : ""))
                    .help("Prepared source paths · \(work.workingSet.items.count) of \(CodingWorkingSet.maxFiles). Review before sending." )
                    .disabled(!canNavigateProject || !canUseIndexedScope)
                Button { work.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                }.buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Refresh files").disabled(!canNavigateProject)
                Menu {
                    Button("Choose another folder…", action: choose)
                    if let url = projectURL { Button("Open linked chat folder") { work.open(url) } }
                    Button("Close folder") { work.close() }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 28, height: 28)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle()).fixedSize()
                    .accessibilityLabel("Project options").disabled(!canStartCodingAction)
            } else { Color.clear.frame(width: 100) }
        }.padding(.horizontal, 16).frame(height: 56)
    }

    private var landing: some View {
        CodingLandingView(projectURL: projectURL, available: canStartCodingAction && !model.branchingChat,
                          reading: work.reading, issue: work.issue, openLinked: { work.open($0) },
                          chooseFolder: choose, createPractice: {
                              guard canStartCodingAction, !model.branchingChat, work.index == nil else { return }
                              starterSession = model.current?.id; showingStarter = true
                          }, openSafety: { showingExecutionSafety = true },
                          modelGuide: startModelGuide, modelActionsEnabled: canStartCodingAction && model.canChooseProviderModel,
                          performModelAction: performStartModelAction, findModels: showLandingDiscovery,
                          bundledPythonIncluded: model.isolatedPython.included)
    }

    private var startModelGuide: CodingStartModelGuide? {
        .init(endpoint: model.endpoint, connected: model.connection.isConnected,
              selected: model.selectedModelInfo != nil, checking: model.discoveringModels || model.changingProvider,
              credentialIssue: model.credentialIssue != nil, availability: .current)
    }

    private func performStartModelAction(_ action: CodingStartModelGuide.Action) {
        guard work.index == nil, canStartCodingAction, model.canChooseProviderModel,
              startModelGuide?.primary == action else { return }
        let stamp = ModelDiscoveryStamp(model: model)
        switch action {
        case .apple:
            Task { @MainActor in
                guard landingDiscoveryCurrent(stamp) else { return }
                await model.chooseAppleModel(forChip: false)
            }
        case .retry:
            Task { @MainActor in
                guard landingDiscoveryCurrent(stamp) else { return }
                await model.refreshConnection()
            }
        case .settings: navigate(.models)
        }
    }

    private func showLandingDiscovery() {
        guard work.index == nil, canStartCodingAction, model.canChooseProviderModel,
              startModelGuide?.canDiscover == true, landingDiscovery == nil else { return }
        landingDiscoveryChoice = nil
        landingDiscovery = ModelDiscoveryStamp(model: model)
    }
    private func landingDiscoveryCurrent(_ presentation: ModelDiscoveryStamp) -> Bool {
        work.index == nil && canStartCodingAction && presentation.current(model: model)
    }
    private func finishLandingDiscovery() {
        guard let choice = landingDiscoveryChoice else { return }
        landingDiscoveryChoice = nil
        guard landingDiscoveryCurrent(choice.stamp) else {
            reportActionIssue("The Code workspace or model route changed. Find servers again.")
            return
        }
        switch choice.selection {
        case .connect(let endpoint):
            Task { @MainActor in
                guard landingDiscoveryCurrent(choice.stamp), model.endpoint == nil, model.savedLocalEndpoint == nil else { return }
                await model.applyEndpoint(endpoint)
            }
        case .settings(let address):
            _ = MessageClipboard.copy(address); navigate(.models)
        }
    }

    private func openStarterReadme(_ index: ProjectIndex) {
        guard canNavigateProject, starterScope == index.root, work.index?.snapshot == index.snapshot,
              let entry = index.entries.first(where: { $0.id == "README.md" && !$0.missing }) else { return }
        work.select(entry)
        showingFiles = false
    }

    private func openStarterTests() {
        guard canNavigateProject, starterScope == work.root else { return }
        do {
            let request = try CodingPaletteRequest.capture(.discoverTests, model: model, surfaceBusy: paletteSurfaceBusy)
            try openPaletteAction(request)
        } catch { reportActionIssue(error.localizedDescription) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open project"
        panel.message = "Inspect scoped source and read-only Git metadata. No source is sent to a model until a reviewed action." 
        if panel.runModal() == .OK, let url = panel.url { work.open(url) }
    }

    private func browser(_ index: ProjectIndex, narrow: Bool) -> some View {
        VStack(spacing: 10) {
            if index.branch != nil {
                WorkspaceTabs(options: [false, true], selection: $changesOnly,
                              title: { $0 ? "Changes · \(index.changes.count)" : "Files" })
            }
            HStack(spacing: 6) {
                TextField("Filter indexed filenames", text: $query).textFieldStyle(.plain)
                    .accessibilityLabel("Filter indexed filenames without reading content")
                if finding { ProgressView().controlSize(.mini) }
                Button { openProjectSearch(index, mode: .text, query: query, changesOnly: changesOnly) } label: {
                    Image(systemName: "text.magnifyingglass").foregroundStyle(Color.readableSecondary)
                }.buttonStyle(.plain).help("Search source text in bounded pages")
                    .accessibilityLabel("Open project text search").disabled(!canNavigateProject)
            }.padding(.horizontal, 10).frame(height: 34).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            ScrollView {
                LazyVStack(spacing: 3) {
                    if matches.isEmpty && !finding { Text("No matching files").font(.callout).foregroundStyle(.secondary).padding() }
                    ForEach(matches, id: \.codingPathKey) { match in
                        HStack(spacing: 2) {
                            Button {
                                guard canNavigateProject else { return }
                                work.select(match.entry, line: match.line, changes: changesOnly)
                                if narrow { showingFiles = false }
                            } label: {
                                ProjectFileLabel(match: match, selected: CodingExactPath.same(work.entry?.id, match.id))
                            }.buttonStyle(WorkspaceButtonStyle()).help(match.id).disabled(!canNavigateProject)
                            if !match.entry.missing {
                                workingSetToggle(match.entry, snapshot: index.snapshot)
                            }
                        }
                    }
                }
            }
            if let note = index.issue ?? work.issue {
                Text(note).font(.caption).foregroundStyle(.orange)
            }
            Text((incomplete || index.partial ? "Partial list · " : "") + "\(matches.count) files · up to 256 KB each")
                .font(.caption).foregroundStyle(Color.readableSecondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.primary.opacity(0.015))
        .task(id: Search(query: query, changes: changesOnly)) {
            finding = true
            do {
                if !query.isEmpty { try await Task.sleep(nanoseconds: 180_000_000) }
                let found = try await index.search(query, inside: false, changedOnly: changesOnly)
                try Task.checkCancellation()
                matches = found.0
                incomplete = found.1
                finding = false
            } catch {}
        }
        .id(index.snapshot)
    }

    private func workingSetToggle(_ entry: ProjectEntry, snapshot: UUID) -> some View {
        let selected = work.workingSet.contains(entry.id)
        return Button {
            guard canNavigateProject else { return }
            Task { await work.toggleWorkingPath(entry, snapshot: snapshot) }
        } label: {
            Image(systemName: selected ? "checkmark.square.fill" : "plus.square")
                .font(.system(size: 13, weight: .medium)).frame(width: 24, height: 26)
                .foregroundStyle(selected ? Color.warmAccent : Color.readableSecondary)
        }.buttonStyle(WorkspaceButtonStyle())
            .accessibilityLabel((selected ? "Remove from working set: " : "Add to working set: ") + entry.id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(selected ? "Remove from prepared paths" : work.workingSet.staleEstimates ? "Recheck sizes in Working set before adding" : "Add to prepared paths (up to five / 48 KB)")
            .disabled(!canNavigateProject || (!selected && (work.workingSet.staleEstimates || work.workingSet.items.count >= CodingWorkingSet.maxFiles)))
    }

    private func fileTabs(_ index: ProjectIndex) -> some View {
        CodingFileTabsBar(tabs: work.tabs, currentPath: work.entry?.id, allowNavigate: canNavigateProject,
                          open: { path in
                              guard canNavigateProject else { return }
                              do { try work.openFileTab(path, snapshot: index.snapshot); showingFiles = false } catch { }
                          }, close: { path in
                              guard canNavigateProject else { return }
                              try? work.closeFileTab(path, snapshot: index.snapshot)
                          }, togglePin: { path in
                              guard canNavigateProject else { return }
                              try? work.toggleFileTabPin(path, snapshot: index.snapshot)
                          }, closeOthers: {
                              guard canNavigateProject else { return }
                              try? work.closeOtherUnpinnedTabs(snapshot: index.snapshot)
                          }, reopen: {
                              guard canNavigateProject else { return }
                              do { try work.reopenLastFileTab(snapshot: index.snapshot); showingFiles = false } catch { }
                          }, previous: {
                              guard canNavigateProject else { return }
                              do { try work.switchFileTab(forward: false, snapshot: index.snapshot); showingFiles = false } catch { }
                          }, next: {
                              guard canNavigateProject else { return }
                              do { try work.switchFileTab(forward: true, snapshot: index.snapshot); showingFiles = false } catch { }
                          }, canReopen: work.canReopenFileTab)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if let entry = work.entry {
                HStack(spacing: 6) {
                    Button { showingFiles.toggle() } label: {
                        Image(systemName: "sidebar.left").frame(width: 26, height: 26)
                    }.buttonStyle(WorkspaceButtonStyle()).help("Show or hide files").accessibilityLabel("Toggle files")
                    Text(verbatim: entry.id).lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium)).help(entry.id)
                    Spacer(minLength: 4)
                    if !entry.missing, let snapshot = work.index?.snapshot { workingSetToggle(entry, snapshot: snapshot) }
                    if let file = work.file, CodingSymbols.supports(file.id) {
                        Button {
                            do { try openOutline() } catch { reportActionIssue(error.localizedDescription) }
                        } label: {
                            Label("Outline", systemImage: "list.bullet.indent")
                        }.buttonStyle(ActionStyle(.quiet, compact: true))
                            .disabled(!canNavigateProject || work.showDiff).help("Jump to a source declaration")
                    }
                    if work.diff != nil, work.file != nil {
                        WorkspaceTabs(options: [false, true], selection: $work.showDiff, title: { $0 ? "Diff" : "File" })
                            .frame(width: 114)
                    }
                }.padding(.horizontal, 10).frame(height: 46)
                Divider()
                if let issue = work.issue { Text(issue).font(.callout).foregroundStyle(.orange).padding(8) }
                if work.showDiff, let diff = work.diff {
                    DiffViewer(files: diff.files).id(CodingExactPath.key(entry.id))
                } else if let file = work.file, let snapshot = work.index?.snapshot {
                    CodingSourceReader(work: work, file: file, snapshot: snapshot,
                                       allowRead: { canNavigateProject }, requestedAction: readerRequest,
                                       validateAction: { try $0.validate(model: model) },
                                       claimAction: { id in
                                           guard readerRequest?.id == id else { return false }
                                           readerRequest = nil; return true
                                       }, reportIssue: reportActionIssue, reportSurfaceBusy: { readerBusy = $0 },
                                       jump: { request, number in
                        guard canNavigateProject else { throw ProjectProblem("Finish current work before jumping to a source location.") }
                        try await work.jumpToLine(request, line: number, stillAllowed: { canNavigateProject })
                    }).id(CodingExactPath.key(entry.id))
                } else { Spacer() }
                Divider()
                fileActions
            } else {
                Image(systemName: "doc.text.magnifyingglass").font(.largeTitle).foregroundStyle(Color.readableSecondary)
                Text("Choose a file to preview").font(.headline).padding(.top, 10)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum DisplayedSourceAction: Equatable { case edit, quote, brief }
    private func prepareDisplayedSource(_ file: ProjectFile, action: DisplayedSourceAction) {
        guard canNavigateProject, let index = work.index, !index.sourceScopeBlocked, sourceActionTask == nil else { return }
        let session = model.current?.id
        let brief = action == .brief ? actions.brief : nil
        preparingSourceAction = true; sourcePreparationIssue = nil
        func current() -> Bool {
            work.root == index.root && work.index?.snapshot == index.snapshot && model.current?.id == session &&
                !work.reading && !model.resetting && !model.changingProvider && !model.branchingChat &&
                !actions.busy && !actions.waiting && (action != .quote || !model.isStreaming) &&
                (action != .brief || (brief?.author == actions.brief?.author && brief?.body == actions.brief?.body))
        }
        sourceActionTask = Task { @MainActor in
            defer { preparingSourceAction = false; sourceActionTask = nil }
            do {
                let fresh = try await work.reviewDisplayedFile(file, snapshot: index.snapshot, stillAllowed: current)
                try Task.checkCancellation()
                guard current() else { throw ProjectProblem("The project or pending source action changed.") }
                switch action {
                case .edit:
                    guard actions.beginEditing(fresh, root: index.root, session: session) else {
                        throw ProjectProblem(actions.issue ?? "Could not open this exact working copy.")
                    }
                case .brief: actions.prepareBrief(for: fresh, root: index.root, session: session)
                case .quote:
                    guard fresh.byteCount <= 65_536 else { throw ProjectProblem("Quote files up to 64 KB.") }
                    model.appendToChat(ComposerReference.quoted(name: fresh.id, content: fresh.text)); navigate(.chat)
                }
            } catch {
                if !Task.isCancelled { sourcePreparationIssue = error.localizedDescription }
            }
        }
    }

    private var fileActions: some View {
        HStack(spacing: 6) {
            if let file = work.file, work.root != nil {
                Button("Edit…") { prepareDisplayedSource(file, action: .edit) }
                    .buttonStyle(ActionStyle(.primary, compact: true)).disabled(!canNavigateProject)
                Button("Quote in chat") { prepareDisplayedSource(file, action: .quote) }
                    .disabled(!canNavigateProject || model.isStreaming || file.byteCount > 65536)
                    .help(file.byteCount > 65536 ? "Quote files up to 64 KB" : "Insert a copy into your draft")
            }
            Spacer(minLength: 0)
            if preparingSourceAction {
                ProgressView().controlSize(.small)
                Text("Checking source…").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if work.diff != nil {
                Button("Review diff") {
                    if model.codeReview.patch != nil { replacingReview = true } else { openReview() }
                }.disabled(!canNavigateProject || model.codeReview.loading || model.codeReview.reviewing)
            }
        }.buttonStyle(ActionStyle(.secondary, compact: true)).padding(12)
    }

    private func openReview() {
        guard let diff = work.diff, let entry = work.entry else { return }
        model.codeReview.openLocal(diff, name: entry.name)
        navigate(.review)
    }
}

private struct ProjectFileLabel: View {
    let match: ProjectIndex.Match
    let selected: Bool
    var body: some View {
        let file = match.entry
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if let change = file.change {
                    Text(change.rawValue).font(.caption2.weight(.medium))
                        .foregroundStyle(change == .deleted ? Color.red : Color.warmAccent)
                }
            }
            if file.id != file.name {
                Text(verbatim: file.id).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
            }
            if let sample = match.sample {
                Text(verbatim: "\(match.line ?? 1)  \(sample)").font(.system(size: 11, design: .monospaced)).lineLimit(2)
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(selected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

