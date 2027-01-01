import Foundation

/// Only explicit display fields and typed operations cross the link. Never
/// encode a Session, a preferences database or a full workspace backup here.
enum SyncArea: String, Codable, CaseIterable, Sendable, Identifiable {
    case chats, projects, artifacts, code, reviews, chip, miniChips, schedules, inbox, plugins, scratchpad, settings
    var id: String { rawValue }
}

struct SyncRef: Codable, Hashable, Sendable, Identifiable {
    let area: SyncArea
    let id: String
    var key: String { area.rawValue + ":" + id }

    /// Coding grants and individual activity identities are live-only;
    /// don't serialize them with offline display metadata.
    var isLiveCodingDetail: Bool {
        area == .code && ["offer:", "activity:", "report:", "diagnostics:", "guided:", "source:", "git:"].contains(where: { id.hasPrefix($0) })
    }

    /// Host-side allowlist for immutable read-only coding monitor access.
    /// Never include the active review area or a remotely offered edit.
    var isReadOnlyCodingShare: Bool {
        area == .code && ["report:", "diagnostics:", "guided:", "source:", "git:"].contains(where: { id.hasPrefix($0) })
    }
    /// Local text drafts are only for existing message composers and
    /// complete editable documents. Live coding grants can never be drafts.
    var acceptsLocalDraft: Bool {
        [.chats, .miniChips, .chip, .artifacts, .scratchpad].contains(area)
    }

    var isCodingMonitorAllowed: Bool {
        area == .code && (id == "main" || ["activity:", "report:", "diagnostics:", "guided:", "source:", "git:"].contains(where: { id.hasPrefix($0) }))
    }

    init(area: SyncArea, id: String) {
        self.area = area
        self.id = id
    }

    /// The first colon separates the known area from an opaque target ID.
    /// Do not rewrite IDs containing punctuation or guessing an area.
    init?(draftKey: String) {
        guard let separator = draftKey.firstIndex(of: ":"),
              let area = SyncArea(rawValue: String(draftKey[..<separator])) else { return nil }
        let id = String(draftKey[draftKey.index(after: separator)...])
        guard !id.isEmpty else { return nil }
        self.init(area: area, id: id)
    }
}

enum SyncFlag: String, Codable, Hashable, Sendable {
    case active, pinned, archived, unread, running, waiting, paused, failed, connected, locked, localOnly, partial
}

enum SyncAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case newChat, newProject, newArtifact, newSchedule
    case send, stop, retry, rename, pin, unpin, archive, unarchive, move, selectModel
    case edit, restoreVersion, approve, decline, review, saveNote
    case pause, resume, runNow, markRead, handoff, selectMode
    case disable, enable, openOnMac
    var id: String { rawValue }
    var creates: Bool { [.newChat, .newProject, .newArtifact, .newSchedule].contains(self) }
    var textByteLimit: Int { [.edit, .newArtifact].contains(self) ? 256 * 1024 : 96 * 1024 }
}

struct SyncOption: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String = ""
}

struct SyncEntry: Codable, Sendable, Identifiable, Equatable {
    let ref: SyncRef
    var title: String
    var subtitle: String = ""
    var projectID: String?
    var flags: [SyncFlag] = []
    var date: Date?
    var id: String { ref.key }
}

struct SyncCatalog: Codable, Sendable, Equatable {
    var entries: [SyncEntry] = []
    var models: [SyncOption] = []
    var selectedModel: String = ""
    var status: String = ""
    var actions: [SyncAction] = []
    // Additive authenticated marker for upgraded phones that remembered
    // a monitor through an older client which ignored the offer scope.
    var peerScope: DeviceLinkPeerScope?
    var revision: String = ""
    func entries(in area: SyncArea) -> [SyncEntry] { entries.filter { $0.ref.area == area } }
}

struct SyncBlock: Codable, Sendable, Identifiable, Equatable {
    enum Kind: String, Codable, Sendable {
        case user, assistant, text, body, version, source, note, status, event, output, diff, approval, link
    }
    let id: String
    let kind: Kind
    var title: String = ""
    var text: String = ""
    var detail: String = ""
    var date: Date?
    var link: SyncRef?
    var flags: [SyncFlag] = []
}

/// Typed, redacted evidence for one *observed* local process. Do not
/// include an executable, command line, filter, path, stdout or stderr.
/// A zero exit from a test command is not necessarily proof of tests.
struct SyncCodingCheckEvidence: Codable, Sendable, Equatable {
    enum Observation: String, Codable, Sendable, Equatable {
        case testsObserved, noTests, unconfirmed, buildOnly, qualityOnly
    }
    enum Runner: String, Codable, Sendable, Equatable {
        case swift = "Swift", node = "Node", nodeTest = "Node (native tests)", python = "Python", rust = "Rust", go = "Go"
        case gradle = "Gradle", maven = "Maven", pytest = "pytest"
        case dotnet = ".NET (VSTest)", dotnetBuild = ".NET Build", swiftBuild = "Swift Build"
        case rustCheck = "Rust Check", rustClippy = "Rust Clippy", goVet = "Go Vet", other = "Local check"
    }
    let runner: Runner
    let actualExit: Int32
    let observation: Observation
    let observedCount: Int?
    /// Optional exact named-test source integrity failure. No source bytes cross the link.
    var reviewedSourceChanged: Bool? = nil

    var valid: Bool {
        if reviewedSourceChanged == true && observation != .unconfirmed { return false }
        switch runner {
        case .dotnetBuild, .swiftBuild: guard observation == .buildOnly else { return false }
        case .rustCheck, .rustClippy, .goVet: guard observation == .qualityOnly else { return false }
        default: guard observation != .buildOnly && observation != .qualityOnly else { return false }
        }
        if observation == .testsObserved {
            guard let observedCount, (1...1_000_000).contains(observedCount) else { return false }
            return true
        }
        return observedCount == nil
    }

    /// Older report-aware clients may not decode new enum raw values.
    /// This capability is independent of document/share visibility.
    func supported(evidenceV2: Bool) -> Bool {
        if evidenceV2 { return true }
        switch runner {
        case .nodeTest, .swiftBuild, .rustCheck, .goVet, .rustClippy: return false
        default: return observation != .qualityOnly
        }
    }

    var explanation: String {
        guard valid else { return "Test evidence is unknown." }
        if reviewedSourceChanged == true { return "Reviewed test source changed during the check; execution evidence is unconfirmed." }
        switch observation {
        case .testsObserved: return "Runner output reported at least \(observedCount ?? 0) executed test(s)."
        case .noTests: return "Runner reported no matching executed tests."
        case .unconfirmed: return "Executed test count could not be confirmed from runner output."
        case .buildOnly: return "Build-only process; no unit-test execution is claimed."
        case .qualityOnly: return "Compiler/static quality check; no unit-test execution is claimed."
        }
    }
}

/// Each activity entry refers to one opaque, historical request ID. A
/// review request does not grant anything to the phone (offers are separate).
struct SyncCodingReceipt: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable, Equatable {
        case running, awaitingMacReview, applied, sourceRead, declined, expired, interrupted, stopped
        case failed, needsInspection, observedTestsPassed, noTests, completedBuild, completedQualityCheck, checkUnconfirmed, finishedUnknown
        case recoveryReviewed, unknown

        var title: String {
            switch self {
            case .running: return "Check running on Mac"
            case .awaitingMacReview: return "Review on Mac"
            case .applied: return "Change applied"
            case .sourceRead: return "Approved source read"
            case .declined: return "Declined"
            case .expired: return "Expired"
            case .interrupted: return "Interrupted"
            case .stopped: return "Stopped"
            case .failed: return "Check failed"
            case .needsInspection: return "Needs inspection on Mac"
            case .observedTestsPassed: return "Check exited 0 · tests observed"
            case .noTests: return "Exit 0 · no matching tests"
            case .completedBuild: return "Build exited 0 · tests not run"
            case .completedQualityCheck: return "Quality check exited 0 · tests not run"
            case .checkUnconfirmed: return "Exit 0 · test count unconfirmed"
            case .finishedUnknown: return "Finished · evidence unavailable"
            case .recoveryReviewed: return "Recovery reviewed"
            case .unknown: return "Final outcome unknown"
            }
        }

        var flags: [SyncFlag] {
            switch self {
            case .running: return [.running]
            case .awaitingMacReview: return [.locked]
            case .failed, .needsInspection, .interrupted: return [.failed]
            case .finishedUnknown, .unknown: return [.partial]
            default: return []
            }
        }

        /// This is intentionally a limited assertion, not a general pass
        /// grade for a coding task or source snapshot.
        var supportsTestPass: Bool { self == .observedTestsPassed }
    }

    struct Event: Codable, Sendable, Equatable, Identifiable {
        enum Kind: String, Codable, Sendable, Equatable {
            case reviewRequested, sharedForReview, started, applied, sourceRead, declined, expired
            case interrupted, stopped, failed, needsInspection, finished, recoveryReviewed, other

            var title: String {
                switch self {
                case .reviewRequested: return "Review requested"
                case .sharedForReview: return "Edit shared for review"
                case .started: return "Approved action started"
                case .applied: return "Change applied"
                case .sourceRead: return "Approved source read"
                case .declined: return "Declined"
                case .expired: return "Review expired"
                case .interrupted: return "Interrupted"
                case .stopped: return "Stopped"
                case .failed: return "Check failed"
                case .needsInspection: return "Needs inspection"
                case .finished: return "Process finished"
                case .recoveryReviewed: return "Recovery reviewed"
                case .other: return "Other recorded activity"
                }
            }
        }
        let id: UUID
        let date: Date
        let kind: Kind
    }

    let requestID: UUID
    let state: State
    let latest: Date
    let check: SyncCodingCheckEvidence?
    /// Old activity can be pruned; these are the retained events only.
    let events: [Event]

    var ref: SyncRef { SyncRef(area: .code, id: "activity:" + requestID.uuidString) }

    static func checkState(_ evidence: SyncCodingCheckEvidence) -> State {
        guard evidence.valid else { return .finishedUnknown }
        guard evidence.actualExit == 0 else { return .failed }
        switch evidence.observation {
        case .testsObserved: return .observedTestsPassed
        case .noTests: return .noTests
        case .unconfirmed: return .checkUnconfirmed
        case .buildOnly: return .completedBuild
        case .qualityOnly: return .completedQualityCheck
        }
    }

    /// Fail closed if a decoded receipt claims more than its typed evidence.
    /// A failure without a process exit is still a recorded failure.
    var displayState: State {
        if let check { return Self.checkState(check) == state ? state : .finishedUnknown }
        switch state {
        case .observedTestsPassed, .noTests, .completedBuild, .completedQualityCheck, .checkUnconfirmed: return .finishedUnknown
        default: return state
        }
    }

    /// Preserve the exact request and retained static events, not any
    /// unsupported evidence enum or derived success. The real recorded
    /// failure can still be shown without exposing an unrecognized runner.
    func forPeer(evidenceV2: Bool) -> SyncCodingReceipt {
        guard let check, !check.supported(evidenceV2: evidenceV2) else { return self }
        let safe: State = displayState == .failed ? .failed : .finishedUnknown
        return .init(requestID: requestID, state: safe, latest: latest, check: nil, events: events)
    }

    var supportsTestPass: Bool { displayState.supportsTestPass }
    var entry: SyncEntry {
        SyncEntry(ref: ref, title: displayState.title,
                  subtitle: check?.valid == true ? (check?.runner.rawValue ?? "Local check") + " · read only" : "Local coding activity · read only",
                  flags: displayState.flags, date: latest)
    }

    /// Also provide conventional display blocks for older compatible clients.
    var blocks: [SyncBlock] {
        var result = [SyncBlock(id: "status", kind: .status, title: displayState.title,
                               text: "Recorded local activity only. No files, command line or test output are shared; no remote action is authorized.")]
        if let check, check.valid {
            result.append(SyncBlock(id: "evidence", kind: .status,
                                    title: "\(check.runner.rawValue) · Actual process exit \(check.actualExit)", text: check.explanation))
        }
        result += events.map { SyncBlock(id: $0.id.uuidString, kind: .event, title: $0.kind.title, date: $0.date) }
        return result
    }
}

/// One explicit, expiring share from the owner of the Mac. Progress only
/// transports standardized role states; an exact report additionally contains
/// the text the owner explicitly reviewed. No tool or approval is carried.
struct SyncCodingReport: Codable, Sendable, Equatable {
    static let maximumSnapshotBytes = 256 * 1024
    enum Mode: String, Codable, Sendable, Equatable {
        case progressOnly, exactSnapshot
        var title: String { self == .progressOnly ? "Live progress only" : "Exact report snapshot" }
    }
    enum Phase: String, Codable, Sendable, Equatable {
        case working, complete, partial, interrupted
        var title: String {
            switch self {
            case .working: return "Review in progress"
            case .complete: return "Review completed"
            case .partial: return "Partial review"
            case .interrupted: return "Interrupted review"
            }
        }
    }
    struct Worker: Codable, Sendable, Equatable, Identifiable {
        enum Role: String, Codable, Sendable, Equatable, Hashable {
            case investigator = "Investigator", reviewer = "Code reviewer", tester = "Test strategist"
            case security = "Security reviewer", performance = "Performance reviewer", maintainer = "Maintainer"
            case synthesis = "Synthesis"
        }
        enum State: String, Codable, Sendable, Equatable {
            case queued = "Queued", running = "Working", complete = "Complete", failed = "Failed"
            case stopped = "Stopped", skipped = "Skipped", interrupted = "Interrupted"
        }
        let role: Role
        let state: State
        var id: String { role.rawValue }
    }

    let grantID: UUID
    let mode: Mode
    let phase: Phase
    let updated: Date
    let expires: Date
    let workers: [Worker]
    let snapshotTitle: String?
    let snapshot: String?

    var completedCount: Int { workers.filter { $0.state == .complete }.count }
    var valid: Bool {
        let dates = Date.distantPast...Date.distantFuture
        let roles = workers.map(\.role)
        let contributors = roles.filter { $0 != .synthesis }
        guard dates.contains(updated), dates.contains(expires), (2...6).contains(contributors.count),
              Set(roles).count == roles.count,
              workers.count == contributors.count || workers.last?.role == .synthesis else { return false }
        if phase != .working && workers.contains(where: { $0.state == .queued || $0.state == .running }) { return false }
        if phase == .complete && completedCount != workers.count { return false }
        if phase == .partial && completedCount == workers.count { return false }
        switch mode {
        case .progressOnly: return snapshotTitle == nil && snapshot == nil
        case .exactSnapshot:
            guard phase != .working, let title = snapshotTitle, let body = snapshot,
                  (1...160).contains(title.count), title.utf8.count <= 1024,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  (1...Self.maximumSnapshotBytes).contains(body.utf8.count), !body.utf8.contains(0) else { return false }
            return true
        }
    }

    func available(at now: Date) -> Bool { valid && now < expires }
    var ref: SyncRef { SyncRef(area: .code, id: "report:" + grantID.uuidString) }
    var entry: SyncEntry {
        let flags: [SyncFlag] = phase == .working ? [.running] :
            (phase == .partial || phase == .interrupted ? [.partial] : [])
        return SyncEntry(ref: ref, title: mode == .progressOnly ? "Code Subagents progress" : "Shared code review",
                         subtitle: mode.title + " · live only", flags: flags, date: updated)
    }
    var blocks: [SyncBlock] {
        guard valid else { return [] }
        var result: [SyncBlock] = [SyncBlock(id: "report-status", kind: .status, title: phase.title,
                        text: "\(completedCount) of \(workers.count) model calls completed. Generated review reports are not executed tests or verified edits.",
                        detail: mode.title + " · live-only share", date: updated)]
        result += workers.map { SyncBlock(id: "worker:" + $0.id, kind: .event, title: $0.role.rawValue, detail: $0.state.rawValue) }
        if mode == .exactSnapshot, let snapshot {
            let flags: [SyncFlag] = phase == .complete ? [] : [.partial]
            result.append(SyncBlock(id: "report-snapshot", kind: .text,
                                    title: snapshotTitle ?? "Exact report snapshot", text: snapshot, flags: flags))
        }
        return result
    }
}

/// Owner-selected immutable diagnostics from one completed local check.
/// Neither the original command nor raw output is supported on this wire.
/// Tool text remains historical and untrusted (never a link or capability).
struct SyncCodingDiagnostics: Codable, Sendable, Equatable {
    struct Row: Codable, Sendable, Equatable, Identifiable {
        enum Severity: String, Codable, CaseIterable, Sendable {
            case error = "Error", warning = "Warning", note = "Note"
        }
        enum Format: String, Codable, Sendable {
            case compiler = "Compiler location", typescript = "TypeScript", python = "Python", maven = "Maven",
                 rust = "Rust", go = "Go", eslint = "ESLint"
        }
        let id: Int
        let source: String? // exact previously indexed relative path, never an unresolved path
        let line: Int
        let column: Int?
        let severity: Severity
        let format: Format
        let message: String
        let context: [String]
        let occurrences: Int
        var valid: Bool {
            (0...1_000_000).contains(id) && (1...1_000_000_000).contains(line) &&
            (column.map { (1...1_000_000_000).contains($0) } ?? true) &&
            (source.map { Self.safeRelative($0) } ?? true) &&
            !message.isEmpty && Self.visibleText(message) &&
            context.count <= 8 && context.allSatisfy(Self.visibleText) &&
            (1...1000).contains(occurrences)
        }
        private static func visibleText(_ text: String) -> Bool {
            text.utf8.count <= 8192 && !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) && $0 != "\t"
            }
        }
        private static func safeRelative(_ path: String) -> Bool {
            WorkspaceRawPath.safeVisibleRelative(path)
        }
        var location: String {
            (source ?? "Unmapped path withheld") + ":\(line)" + (column.map { ":\($0)" } ?? "")
        }
        var exactText: String {
            ([severity.rawValue + " · " + format.rawValue, location, message] +
             context + ["Occurrences: \(occurrences)"]).joined(separator: "\n")
        }
    }
    static let maximumBytes = 96 * 1024
    let grantID: UUID
    let requestID: UUID
    let evidence: SyncCodingCheckEvidence
    let observedAt: Date
    let expires: Date
    let parserLimited: Bool
    let rows: [Row]
    var valid: Bool {
        evidence.valid && !rows.isEmpty && rows.count <= 100 &&
        rows.allSatisfy(\.valid) && Set(rows.map(\.id)).count == rows.count &&
        rows.reduce(0) { $0 + $1.exactText.utf8.count } <= Self.maximumBytes &&
        observedAt.timeIntervalSinceReferenceDate.isFinite &&
        expires.timeIntervalSinceReferenceDate.isFinite && expires > observedAt
    }
    func available(at now: Date) -> Bool { valid && now < expires }
    var ref: SyncRef { .init(area: .code, id: "diagnostics:" + grantID.uuidString) }
    var entry: SyncEntry {
        .init(ref: ref, title: "Shared check diagnostics", subtitle: "Selected historical problems", date: observedAt)
    }
    var blocks: [SyncBlock] {
        [.init(id: "diagnostics-info", kind: .status, title: "Owner-reviewed historical diagnostics",
               text: "Selected problem rows only. No command, raw output, or file permissions.")]
    }
}

/// Standardized checkpoint status only. No workflow setup, selected names,
/// source digests, model prompts, request IDs, output or restoration capability.
struct SyncGuidedProgress: Codable, Sendable, Equatable {
    enum Phase: String, Codable, Sendable {
        case active, paused, interrupted, completed
        var title: String {
            switch self {
            case .active: return "Active checkpoint"
            case .paused: return "Checkpoint paused"
            case .interrupted: return "Checkpoint interrupted"
            case .completed: return "Checkpoint closed"
            }
        }
    }
    enum Step: String, Codable, Sendable {
        case prepared, baselineStarted, baselineObserved, baselineUnconfirmed,
             suggestionStarted, suggestionReturned, suggestionUnconfirmed,
             editStarted, editObserved, editUnconfirmed, verificationStarted,
             verificationObserved, verificationUnconfirmed, additionalStarted,
             additionalObserved, additionalUnconfirmed, repairPrepared
        var title: String {
            switch self {
            case .prepared: return "Setup recorded; no action approved"
            case .baselineStarted: return "Baseline dispatch attempted"
            case .baselineObserved: return "Baseline receipt recorded"
            case .baselineUnconfirmed: return "Baseline unavailable or unconfirmed"
            case .suggestionStarted: return "Model request dispatch attempted"
            case .suggestionReturned: return "Proposed replacements returned; not applied"
            case .suggestionUnconfirmed: return "Proposed replacement unavailable"
            case .editStarted: return "Edit approval consumed; write attempted"
            case .editObserved: return "Applied replacement contents observed"
            case .editUnconfirmed: return "Write outcome unconfirmed"
            case .verificationStarted: return "Verification dispatch attempted"
            case .verificationObserved: return "Verification receipt recorded"
            case .verificationUnconfirmed: return "Verification unavailable or unconfirmed"
            case .additionalStarted: return "Additional check dispatch attempted"
            case .additionalObserved: return "Additional check receipt recorded"
            case .additionalUnconfirmed: return "Additional check unavailable or unconfirmed"
            case .repairPrepared: return "Repair round prepared; no approval reused"
            }
        }
        var additional: Bool { [.additionalStarted, .additionalObserved, .additionalUnconfirmed].contains(self) }
        var observed: Bool { [.baselineObserved, .verificationObserved, .additionalObserved].contains(self) }
    }
    enum Execution: String, Codable, Sendable {
        case testsObserved, noTests, unconfirmed, buildOnly, qualityOnly, reviewedSourceChanged
        var title: String {
            switch self {
            case .testsObserved: return "Runner reported executed tests"
            case .noTests: return "Runner reported no matching tests"
            case .unconfirmed: return "Execution evidence unconfirmed"
            case .buildOnly: return "Build-only process; no tests claimed"
            case .qualityOnly: return "Static quality check; no tests claimed"
            case .reviewedSourceChanged: return "Reviewed test source changed; evidence unconfirmed"
            }
        }
    }
    struct Event: Codable, Sendable, Equatable, Identifiable {
        let id: Int // sequence number, never the local action or checkpoint UUID
        let step: Step
        let date: Date
        let actualExit: Int32?
        let execution: Execution?
        let observedCount: Int?
        let additionalSlot: Int? // zero-based index, not runner or filter
        var confirmedTest: Bool { actualExit == 0 && execution == .testsObserved && (observedCount ?? 0) > 0 }
        var confirmedCheck: Bool { confirmedTest || (actualExit == 0 && (execution == .buildOnly || execution == .qualityOnly)) }
        var failed: Bool { actualExit.map { $0 != 0 } == true && execution != .noTests && execution != .reviewedSourceChanged }
        var valid: Bool {
            (0..<64).contains(id) && date.timeIntervalSinceReferenceDate.isFinite &&
            step.observed == (actualExit != nil) &&
            (execution != nil) == (actualExit != nil) &&
            step.additional == (additionalSlot != nil) &&
            (additionalSlot.map { (0..<3).contains($0) } ?? true) &&
            (execution == .testsObserved ? observedCount.map { (1...1_000_000).contains($0) } == true : observedCount == nil)
        }
    }
    let grantID: UUID
    let phase: Phase
    let created: Date
    let updated: Date
    let expires: Date
    let additionalCount: Int
    let terminalKnown: Bool
    let events: [Event]
    var valid: Bool {
        created.timeIntervalSinceReferenceDate.isFinite && updated.timeIntervalSinceReferenceDate.isFinite &&
        expires.timeIntervalSinceReferenceDate.isFinite && updated >= created && expires > created &&
        (0...3).contains(additionalCount) && (1...64).contains(events.count) &&
        events.first?.step == .prepared && events.enumerated().allSatisfy { index, event in
            event.id == index && event.valid && event.date >= created && event.date <= updated &&
            (event.additionalSlot.map { $0 < additionalCount } ?? true)
        } && zip(events, events.dropFirst()).allSatisfy { $0.1.date >= $0.0.date && Self.permits($0.1, after: $0.0) }
        && terminalKnown == derivedTerminalKnown
    }
    private var derivedTerminalKnown: Bool {
        guard let last = events.last else { return false }
        if last.step == .verificationObserved { return last.failed || (last.confirmedTest && additionalCount == 0) }
        if last.step == .additionalObserved { return last.failed || (last.additionalSlot == additionalCount - 1 && last.confirmedCheck) }
        return false
    }
    private static func permits(_ next: Event, after prior: Event) -> Bool {
        switch next.step {
        case .prepared: return false
        case .baselineStarted: return [.prepared, .baselineUnconfirmed].contains(prior.step)
        case .baselineObserved, .baselineUnconfirmed: return prior.step == .baselineStarted
        case .suggestionStarted: return [.baselineObserved, .suggestionReturned, .suggestionUnconfirmed, .repairPrepared].contains(prior.step)
        case .suggestionReturned, .suggestionUnconfirmed: return prior.step == .suggestionStarted
        case .editStarted: return [.baselineObserved, .suggestionReturned, .suggestionUnconfirmed, .repairPrepared, .editUnconfirmed].contains(prior.step)
        case .editObserved, .editUnconfirmed: return prior.step == .editStarted
        case .verificationStarted: return [.editObserved, .verificationUnconfirmed].contains(prior.step)
        case .verificationObserved, .verificationUnconfirmed: return prior.step == .verificationStarted
        case .additionalStarted:
            if prior.step == .verificationObserved { return prior.confirmedTest && next.additionalSlot == 0 }
            return prior.step == .additionalObserved && prior.confirmedCheck && prior.additionalSlot.map { $0 + 1 == next.additionalSlot } == true
        case .additionalObserved, .additionalUnconfirmed:
            return prior.step == .additionalStarted && prior.additionalSlot == next.additionalSlot
        case .repairPrepared: return [.verificationObserved, .additionalObserved].contains(prior.step) && prior.failed
        }
    }
    func available(at now: Date) -> Bool { valid && now < expires }
    var ref: SyncRef { .init(area: .code, id: "guided:" + grantID.uuidString) }
    var entry: SyncEntry {
        .init(ref: ref, title: "Shared guided coding progress", subtitle: phase.title, date: updated)
    }
    var blocks: [SyncBlock] {
        [.init(id: "guided-progress-info", kind: .status, title: phase.title,
               text: "Recorded checkpoint status only. No workflow setup or remote approval is shared.")]
    }
}

/// Owner-reviewed exact physical source lines from one previously indexed
/// relative file. No root, file handle, source hash, write or read capability.
struct SyncCodingSourceExcerpt: Codable, Sendable, Equatable {
    struct Line: Codable, Sendable, Equatable, Identifiable {
        enum Ending: String, Codable, Sendable {
            case lf = "\n", crlf = "\r\n", cr = "\r", none = ""
            var title: String {
                switch self {
                case .lf: return "LF"
                case .crlf: return "CRLF"
                case .cr: return "CR"
                case .none: return "No terminator"
                }
            }
        }
        let number: Int
        let text: String
        let ending: Ending
        var id: Int { number }
        var exact: String { text + ending.rawValue }
        var valid: Bool {
            (1...1_000_000).contains(number) && !(text.isEmpty && ending == .none) &&
            text.utf8.count <= SyncCodingSourceExcerpt.maximumBytes &&
            !text.contains(where: \.isNewline) &&
            !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\t" })
        }
        init(number: Int, text: String, ending: Ending) {
            self.number = number; self.text = text; self.ending = ending
        }
        /// Complete bytes of one physical LF / CRLF / CR / final line.
        /// Never decode an incomplete UTF-8 sequence or normalize its text.
        init?(number: Int, bytes: Data) {
            let ending: Ending
            if bytes.suffix(2) == Data([13, 10]) { ending = .crlf }
            else if bytes.last == 10 { ending = .lf }
            else if bytes.last == 13 { ending = .cr }
            else { ending = .none }
            guard let text = String(data: bytes.dropLast(ending.rawValue.utf8.count), encoding: .utf8) else { return nil }
            self.init(number: number, text: text, ending: ending)
            guard valid, exact.utf8.elementsEqual(bytes) else { return nil }
        }
    }
    static let maximumLines = 200
    static let maximumBytes = 64 * 1024
    let grantID: UUID
    let path: String
    let reviewedAt: Date
    let expires: Date
    let lines: [Line]
    var exactText: String { lines.map(\.exact).joined() }
    var firstLine: Int? { lines.first?.number }
    var lastLine: Int? { lines.last?.number }
    var valid: Bool {
        Self.safeRelative(path) && (1...Self.maximumLines).contains(lines.count) &&
        lines.allSatisfy(\.valid) &&
        zip(lines, lines.dropFirst()).allSatisfy {
            $0.0.number + 1 == $0.1.number && $0.0.ending != .none &&
            !($0.0.ending == .cr && $0.1.text.isEmpty && $0.1.ending == .lf)
        } &&
        lines.reduce(0) { $0 + $1.text.utf8.count + $1.ending.rawValue.utf8.count } <= Self.maximumBytes &&
        !exactText.isEmpty && reviewedAt.timeIntervalSinceReferenceDate.isFinite &&
        expires.timeIntervalSinceReferenceDate.isFinite && expires > reviewedAt
    }
    static func safeRelative(_ path: String) -> Bool {
        WorkspaceRawPath.safeVisibleRelative(path)
    }
    func available(at now: Date) -> Bool { valid && now < expires }
    var ref: SyncRef { .init(area: .code, id: "source:" + grantID.uuidString) }
    var entry: SyncEntry {
        .init(ref: ref, title: "Shared source excerpt", subtitle: "Selected physical lines · live only", date: reviewedAt)
    }
    var blocks: [SyncBlock] {
        [.init(id: "source-excerpt-info", kind: .status, title: "Owner-reviewed source excerpt",
               text: "Selected historical source lines only. No arbitrary file access or editing permission.")]
    }
}

/// A separately reviewed local raw Git status snapshot. Only the selected
/// relative row labels and optional reviewed branch name cross the link;
/// never serialize a ProjectGitChanges.Row/Snapshot (contains object IDs,
/// local file identities and roots), nor commands, source or diff bytes.
struct SyncGitStatus: Codable, Sendable, Equatable {
    struct Row: Codable, Sendable, Equatable, Identifiable {
        enum Layer: String, Codable, CaseIterable, Sendable {
            case staged, unstaged, conflict
            var label: String {
                switch self {
                case .staged: return "Index"
                case .unstaged: return "Working files"
                case .conflict: return "Conflicts"
                }
            }
        }
        enum Kind: String, Codable, Sendable {
            case added, deleted, modified, modeChanged, conflict
            var label: String {
                switch self {
                case .added: return "Added"
                case .deleted: return "Deleted"
                case .modified: return "Modified"
                case .modeChanged: return "Mode changed"
                case .conflict: return "Unmerged"
                }
            }
            var symbol: String {
                switch self {
                case .added: return "plus.circle"
                case .deleted: return "minus.circle"
                case .modified: return "pencil.circle"
                case .modeChanged: return "gearshape"
                case .conflict: return "exclamationmark.triangle"
                }
            }
        }
        let id: Int // selected row order, never an internal repository identifier
        let path: String
        let layer: Layer
        let kind: Kind
        static func == (lhs: Row, rhs: Row) -> Bool {
            lhs.id == rhs.id && lhs.layer == rhs.layer && lhs.kind == rhs.kind && lhs.path.utf8.elementsEqual(rhs.path.utf8)
        }
        var valid: Bool {
            (0..<SyncGitStatus.maximumRows).contains(id) && SyncCodingSourceExcerpt.safeRelative(path) &&
            (layer == .conflict) == (kind == .conflict)
        }
    }
    static let maximumRows = 12
    let grantID: UUID
    let observedAt: Date
    let reviewedAt: Date
    let expires: Date
    let branch: String?
    let partial: Bool
    let rows: [Row]
    var valid: Bool {
        observedAt.timeIntervalSinceReferenceDate.isFinite && reviewedAt.timeIntervalSinceReferenceDate.isFinite &&
        expires.timeIntervalSinceReferenceDate.isFinite && observedAt <= reviewedAt && reviewedAt < expires &&
        expires.timeIntervalSince(reviewedAt) <= 15 * 60 && (1...Self.maximumRows).contains(rows.count) &&
        rows.enumerated().allSatisfy { $0.offset == $0.element.id && $0.element.valid } &&
        Set(rows.map { Data(($0.layer.rawValue + ":" + $0.path).utf8) }).count == rows.count &&
        (branch.map(Self.safeBranch) ?? true)
    }
    static func sameBranch(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (.some(let a), .some(let b)): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.grantID == rhs.grantID && lhs.observedAt == rhs.observedAt && lhs.reviewedAt == rhs.reviewedAt &&
        lhs.expires == rhs.expires && lhs.partial == rhs.partial && lhs.rows == rhs.rows && sameBranch(lhs.branch, rhs.branch)
    }
    static func safeBranch(_ branch: String) -> Bool {
        WorkspaceRawPath.safeBranch(branch)
    }
    func available(at now: Date) -> Bool { valid && now < expires }
    var ref: SyncRef { .init(area: .code, id: "git:" + grantID.uuidString) }
    var entry: SyncEntry {
        .init(ref: ref, title: "Shared Git status snapshot", subtitle: "\(rows.count) selected \(rows.count == 1 ? "row" : "rows") · live-only access", date: observedAt)
    }
    var blocks: [SyncBlock] {
        [.init(id: "git-status-info", kind: .status, title: "Owner-reviewed Git snapshot",
               text: "Selected historical raw HEAD/index/working-file status rows only. No source, object IDs, complete status claim or write authority.")]
    }
}

struct SyncDocument: Codable, Sendable, Equatable {
    var entry: SyncEntry
    var blocks: [SyncBlock] = []
    var actions: [SyncAction] = []
    var modelID: String?
    var modes: [SyncOption] = []
    var modeID: String?
    var revision: String = ""
    var older: String?
    /// Optional addition to protocol v1; older clients use the plain blocks.
    var codingReceipt: SyncCodingReceipt?
    var codingReport: SyncCodingReport?
    var codingDiagnostics: SyncCodingDiagnostics?
    var guidedProgress: SyncGuidedProgress?
    var sourceExcerpt: SyncCodingSourceExcerpt?
    var gitStatus: SyncGitStatus?
    var ref: SyncRef { entry.ref }
}

struct SyncCommand: Codable, Sendable, Equatable, Identifiable {
    var id = UUID()
    var created = Date()
    var action: SyncAction
    var target: SyncRef?
    var revision: String = ""
    var text: String = ""
    var title: String = ""
    var option: String?
    var projectID: String?
    var date: Date?
    var modelID: String?
}

enum SyncProblem: String, Error, Codable, Sendable, LocalizedError {
    case incompatible, denied, missing, stale, busy, invalid, large, offline, unsaved, uncertain, expired, interrupted
    var errorDescription: String? {
        switch self {
        case .incompatible: return "Update Chipmunk on both devices before reconnecting."
        case .denied: return "This device can’t perform that action. Check its access on the Mac."
        case .missing: return "This item is no longer available on the Mac."
        case .stale: return "The Mac has a newer version. Compare your draft with it before trying again."
        case .busy: return "Finish the current task or decision on the Mac, then try again."
        case .invalid: return "Check the action, model and input, then try again."
        case .large: return "This item is too large for the device link. Open it on the Mac."
        case .offline: return "Can’t reach the Mac. Check the private connection and make sure Chipmunk is open."
        case .unsaved: return "The Mac couldn’t save this change. Check the library and available space."
        case .uncertain: return "The Mac hasn’t confirmed this action. Check the latest result before sending again."
        case .expired: return "This request expired. Check the latest version before trying again."
        case .interrupted: return "The Mac stopped during the action. Inspect the result before trying again."
        }
    }
}

/// Requests carry a new transport ID on each call. The mutation ID in
/// SyncCommand remains constant across reconciliation and acknowledgement.
struct SyncRequest: Codable, Sendable {
    static let current = 1
    enum Operation: String, Codable, Sendable { case catalog, document, search, perform, receipt }
    var version = Self.current
    var id = UUID()
    var operation: Operation
    var ref: SyncRef?
    var since: String?
    var cursor: String?
    var query: String?
    var command: SyncCommand?
    var receipt: UUID?
    /// Additive protocol-v1 opt-in from clients that implement live-only
    /// coding identities, expiration UI, and clearing on inactivity/offline.
    /// An older client never receives a coding report or activity ref.
    var liveCodingShares: Bool?
    /// Prior report-capable clients do not know diagnostics expiry semantics.
    var liveCodingDiagnostics: Bool?
    /// Independent opt-in for persisted checkpoint timeline/expiry support.
    var liveGuidedCodingProgress: Bool?
    /// Opt-in for expanded typed runner/quality evidence enums.
    var codingEvidenceV2: Bool?
    /// Independent opt-in for the exact selected-source expiry and privacy contract.
    var liveSourceExcerpts: Bool?
    /// Strict outbox acceptance proof; old hosts fail closed on unmarked errors.
    var outboxProofV2: Bool?
    /// Independent opt-in for selected historical Git status expiry/privacy.
    var liveGitStatus: Bool?
}

struct SyncReceipt: Codable, Equatable, Sendable {
    let id: UUID
    var target: SyncRef?
    var problem: SyncProblem?
}

struct SyncResponse: Codable, Sendable {
    var version = SyncRequest.current
    let id: UUID
    var problem: SyncProblem?
    /// Exact fresh operation ID, only when the host can prove no ledger entry.
    var notDispatched: UUID?
    var catalog: SyncCatalog?
    var document: SyncDocument?
    var matches: [SyncEntry]?
    var receipt: SyncReceipt?
    var next: String?
    var unchanged: Bool = false
}

/// An authenticated, transport-bound proof that the exact fresh command was
/// rejected before its operation ID could enter the host ledger. It is not
/// interchangeable with a generic top-level SyncProblem response.
struct SyncVerifiedNonDispatch: Error, Equatable {
    let commandID: UUID
    let problem: SyncProblem

    static func eligible(_ problem: SyncProblem) -> Bool {
        [.denied, .busy, .expired, .invalid, .stale, .large, .unsaved, .incompatible].contains(problem)
    }
}
