import Combine
import Foundation
import ChipmunkCore

/// Display labels only; no provider account IDs, prompts, credentials,
/// network endpoints, or subscription claims enter the local ledger.
enum UsageRoute: String, CaseIterable, Codable, Identifiable, Sendable {
    case apple = "Apple on-device"
    case local = "Local model endpoint"
    case openAI = "OpenAI API"
    case anthropic = "Anthropic API"
    case gemini = "Gemini API"
    case grok = "Grok API"
    case chatGPTPlan = "ChatGPT plan"
    var id: Self { self }
    var isAPI: Bool { self == .openAI || self == .anthropic || self == .gemini || self == .grok }
    var isLocal: Bool { self == .apple || self == .local }
}

enum UsageOutcome: String, Codable, Sendable {
    case inFlight, completed, failed, cancelled, interrupted
}

struct UsageRecord: Codable, Identifiable, Sendable {
    let id: UUID
    let route: UsageRoute
    let started: Date
    var outcome: UsageOutcome
    var inputTokens: Int?
    var outputTokens: Int?
    var elapsed: TimeInterval?
    /// Time to first non-whitespace visible delta received, measured locally.
    var firstVisibleElapsed: TimeInterval?

    /// Deliberately store route only. Arbitrary user-defined model names and
    /// endpoint labels can contain sensitive text; they are not required for
    /// counting real inference requests.
    init(route: UsageRoute, started: Date) {
        id = UUID()
        self.route = route
        self.started = started
        outcome = .inFlight
    }

    static let maxTokenCount = 1_000_000_000_000
    static func token(_ value: Int?) -> Int? {
        guard let value, (0...maxTokenCount).contains(value) else { return nil }
        return value
    }

    var valid: Bool {
        started.timeIntervalSinceReferenceDate.isFinite
            && (inputTokens == nil || Self.token(inputTokens) != nil)
            && (outputTokens == nil || Self.token(outputTokens) != nil)
            && (elapsed.map { $0.isFinite && $0 >= 0 } ?? true)
            && (firstVisibleElapsed.map { first in first.isFinite && first >= 0 && elapsed.map { first <= $0 } == true } ?? true)
            && (outcome != .inFlight || (inputTokens == nil && outputTokens == nil && elapsed == nil && firstVisibleElapsed == nil))
    }
}

struct UsageTotals: Equatable {
    let requests: Int
    let completed: Int
    let failed: Int
    let cancelled: Int
    let interrupted: Int
    let inFlight: Int
    /// Sums of *reported* values only. Nil means none were reported; zero
    /// is allowed only when at least one provider explicitly reported zero.
    let knownInputTokens: Int?
    let knownOutputTokens: Int?
    let unknownInputRequests: Int
    let unknownOutputRequests: Int
    let elapsed: TimeInterval?
    let unknownElapsedRequests: Int
    let performance: UsagePerformance

    init(_ records: [UsageRecord]) {
        requests = records.count
        completed = records.filter { $0.outcome == .completed }.count
        failed = records.filter { $0.outcome == .failed }.count
        cancelled = records.filter { $0.outcome == .cancelled }.count
        interrupted = records.filter { $0.outcome == .interrupted }.count
        inFlight = records.filter { $0.outcome == .inFlight }.count
        let inputs = records.compactMap(\.inputTokens)
        let outputs = records.compactMap(\.outputTokens)
        let durations = records.compactMap(\.elapsed)
        knownInputTokens = inputs.isEmpty ? nil : inputs.reduce(0, +)
        knownOutputTokens = outputs.isEmpty ? nil : outputs.reduce(0, +)
        unknownInputRequests = requests - inputs.count
        unknownOutputRequests = requests - outputs.count
        elapsed = durations.isEmpty ? nil : durations.reduce(0, +)
        unknownElapsedRequests = requests - durations.count
        performance = UsagePerformance(records)
    }
}

struct UsageRouteSummary: Identifiable, Equatable {
    let route: UsageRoute
    let day: UsageTotals
    let week: UsageTotals
    var id: UsageRoute { route }
    var providerLimit: Int? { nil }
    var providerReset: Date? { nil }
}

/// Rolling aggregate buckets contain only counts, never individual request
/// IDs, model labels or timestamps. Future-dated records remain counted in
/// the local cap after a wall-clock rollback, but are not assigned a false hour.
struct UsageActivity: Equatable {
    struct Bucket: Equatable, Identifiable {
        let id: Int
        var requests = 0
        var completed = 0
    }
    let buckets: [Bucket]
    let futureRequests: Int
    let futureCompleted: Int

    init(_ records: [UsageRecord], now: Date, step: TimeInterval, count: Int) {
        precondition(step > 0 && (1...24).contains(count))
        var result=(0..<count).map{Bucket(id:$0)}
        var future=0, futureDone=0
        for item in records {
            let age=now.timeIntervalSince(item.started)
            if age<0 {
                future+=1
                if item.outcome == .completed {futureDone+=1}
            } else if age < step * Double(count) {
                let index=count-1-Int(age/step)
                result[index].requests+=1
                if item.outcome == .completed {result[index].completed+=1}
            }
        }
        buckets=result;futureRequests=future;futureCompleted=futureDone
    }
    var counted: Int { buckets.reduce(futureRequests){$0+$1.requests} }
    var completed: Int { buckets.reduce(futureCompleted){$0+$1.completed} }
}

struct UsageSnapshot {
    let day: UsageTotals
    let week: UsageTotals
    let routes: [UsageRouteSummary]
    let dayActivity: UsageActivity
    let weekActivity: UsageActivity
    let dailyRequestCap: Int?
    let localCapRemaining: Int?
    /// Next locally permitted request if no other attempts are admitted.
    /// This is derived only from Chipmunk's rolling 24-hour history.
    let nextLocalSlotAt: Date?
    // No provider usage/plan endpoint was queried. A configured Chipmunk
    // cap is never mislabeled as a ChatGPT, Claude or Apple allowance.
    var providerLimit: Int? { nil }
    var providerReset: Date? { nil }
}

enum UsageLedgerIssue: LocalizedError, Equatable {
    case storage, capReached, invalidCap, historyFull, activeRequests, repairNotNeeded, busyElsewhere, staleSettings

    var errorDescription: String? {
        switch self {
        case .storage: return "Local usage history is unavailable. Inference is paused to avoid bypassing the saved cap."
        case .capReached: return "Chipmunk’s local rolling 24-hour request cap has been reached. Wait for earlier requests to leave the window or change your own cap in Stats."
        case .invalidCap: return "Enter a daily request cap from 1 to 100,000, or disable the local cap."
        case .historyFull: return "The local usage history is at capacity. Wait for old requests to leave the rolling week."
        case .activeRequests: return "Finish or cancel active inference requests before resetting local usage."
        case .repairNotNeeded: return "Usage history is healthy. Reset is available only after a storage failure."
        case .busyElsewhere: return "Another window or process is recording inference for this library. Refresh usage after it finishes; no new request was sent."
        case .staleSettings: return "Usage settings changed in another window. Review the current setting before changing it."
        }
    }
}

@MainActor
final class UsageLedger: ObservableObject {
    private struct Store: Codable {
        var version = 1
        var records: [UsageRecord] = []
        var dailyRequestCap: Int?
        var localBudget: LocalInferenceBudget?
    }

    static let daySeconds: TimeInterval = 86_400
    static let weekSeconds: TimeInterval = 7 * daySeconds
    static let maxRequests = 100_000
    private let archive: WorkspaceArchive
    private var records: [UsageRecord] = []
    private var archiveStamp: WorkspaceArchiveStamp?
    /// One lease spans all real in-flight requests owned by this instance.
    /// No competing instance may recover or reset a live reservation.
    private var writer: FileHandle?
    private var ownedRequests = Set<UUID>()
    @Published private(set) var waitingForOtherWriter = false
    var canRepairStorage: Bool { issue != nil && !waitingForOtherWriter && ownedRequests.isEmpty && archiveStamp != nil }
    // Monotonic clocks are process-local and never persisted. Crash recovery
    // truthfully retains only completed durable timings.
    private var activeClocks: [UUID: ContinuousClock.Instant] = [:]
    private var firstVisible: [UUID: TimeInterval] = [:]
    @Published private(set) var dailyRequestCap: Int?
    @Published private(set) var localBudget = LocalInferenceBudget.unrestricted
    @Published private(set) var issue: String?
    @Published private(set) var generation = 0

    init(directory: URL? = nil) {
        archive = WorkspaceArchive(directory: directory, filename: "usage.json", limit: 64 * 1024 * 1024)
        if directory == nil { archiveStamp = .memory; return }
        do {
            let lease = try takeWriter()
            defer { WorkspaceArchiveStamp.releaseWriter(lease) }
            try reloadUnderWriter(recover: true)
        } catch {
            if waitingForOtherWriter {
                // Inspection may read a stable snapshot while another window
                // owns it, but never overwrite/recover a live reservation.
                try? readOnlySnapshot()
            } else { markStorageFailure() }
        }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

    private static func validCap(_ cap: Int?) -> Bool {
        cap.map { (1...maxRequests).contains($0) } ?? true
    }

    private func currentStamp() throws -> WorkspaceArchiveStamp {
        try WorkspaceArchiveStamp.read(directory: archive.directory, filename: archive.filename, limit: archive.limit)
    }

    private func takeWriter() throws -> FileHandle? {
        do { return try archive.acquireWriter() }
        catch {
            if (error as? CocoaError)?.code == .fileLocking {
                waitingForOtherWriter = true; issue = UsageLedgerIssue.busyElsewhere.localizedDescription
                throw UsageLedgerIssue.busyElsewhere
            }
            markStorageFailure(); throw UsageLedgerIssue.storage
        }
    }

    private func markStorageFailure() {
        waitingForOtherWriter = false
        issue = UsageLedgerIssue.storage.localizedDescription
    }

    private func readOnlySnapshot() throws {
        guard archive.directory != nil else { return }
        let before = try currentStamp()
        archiveStamp = before
        let value = try archive.load(Store.self)
        guard try currentStamp() == before else { throw UsageLedgerIssue.storage }
        if let value {
            guard value.version == 1, value.records.count <= Self.maxRequests,
                  value.records.allSatisfy({ $0.valid }), Set(value.records.map(\.id)).count == value.records.count,
                  Self.validCap(value.dailyRequestCap) else { throw UsageLedgerIssue.storage }
            records=value.records;dailyRequestCap=value.dailyRequestCap;localBudget=value.localBudget ?? .unrestricted
        } else {
            guard before == .missing else { throw UsageLedgerIssue.storage }
            records=[];dailyRequestCap=nil;localBudget = .unrestricted
        }
        generation &+= 1
    }

    private func reloadUnderWriter(recover: Bool) throws {
        guard archive.directory != nil else { return }
        try readOnlySnapshot()
        waitingForOtherWriter=false;issue=nil
        if recover && records.contains(where: { $0.outcome == .inFlight }) {
            var next=records
            for index in next.indices where next[index].outcome == .inFlight {
                next[index].outcome = .interrupted;next[index].elapsed=nil;next[index].firstVisibleElapsed=nil
            }
            try persist(next, cap: dailyRequestCap)
        }
    }

    /// Explicit non-destructive refresh, after another owner releases a lease.
    func refreshFromDisk() throws {
        guard ownedRequests.isEmpty, archive.directory != nil else { return }
        do {
            let lease=try takeWriter();defer{WorkspaceArchiveStamp.releaseWriter(lease)}
            try reloadUnderWriter(recover:true)
        } catch {
            if waitingForOtherWriter { try? readOnlySnapshot() }
            else { markStorageFailure() }
            throw error
        }
    }

    private func withSettingsWriter<T>(_ body: () throws -> T) throws -> T {
        guard issue == nil || waitingForOtherWriter else {throw UsageLedgerIssue.storage}
        if archive.directory == nil || writer != nil {return try body()}
        let lease=try takeWriter();defer{WorkspaceArchiveStamp.releaseWriter(lease)}
        do {try reloadUnderWriter(recover:true)} catch {markStorageFailure();throw UsageLedgerIssue.storage}
        return try body()
    }

    private func persist(_ next: [UsageRecord], cap: Int?, budget: LocalInferenceBudget? = nil) throws {
        guard issue == nil else { throw UsageLedgerIssue.storage }
        let selected = budget ?? localBudget
        do {
            guard let stamp=archiveStamp,try currentStamp()==stamp else{throw UsageLedgerIssue.storage}
            let committed=try archive.saveStamped(Store(records: next, dailyRequestCap: cap,
                localBudget: selected.enabled ? selected : nil),expected:stamp)
            guard try currentStamp()==committed else{throw UsageLedgerIssue.storage}
            archiveStamp=committed
        } catch {
            markStorageFailure()
            throw UsageLedgerIssue.storage
        }
        records = next
        dailyRequestCap = cap
        localBudget = selected
        generation &+= 1
    }

    private func releaseIfIdle() {
        if ownedRequests.isEmpty {
            WorkspaceArchiveStamp.releaseWriter(writer);writer=nil
        }
    }

    /// Future timestamps remain in scope if the clock is moved backwards;
    /// doing so cannot silently clear an already counted local cap entry.
    private func within(_ seconds: TimeInterval, now: Date) -> [UsageRecord] {
        let threshold = now.addingTimeInterval(-seconds)
        return records.filter { $0.started > threshold }
    }

    func snapshot(now: Date = Date()) -> UsageSnapshot {
        let day = within(Self.daySeconds, now: now)
        let week = within(Self.weekSeconds, now: now)
        let routes = UsageRoute.allCases.map { route in
            UsageRouteSummary(route: route, day: UsageTotals(day.filter { $0.route == route }),
                              week: UsageTotals(week.filter { $0.route == route }))
        }
        let nextSlot: Date?
        if let cap = dailyRequestCap, day.count >= cap {
            // Need count - cap + 1 expirations, so select that Nth oldest
            // timestamp (zero-based count - cap). A lowered cap may require
            // waiting for several requests, not just the earliest expiry.
            let starts = day.map(\.started).sorted()
            nextSlot = starts[day.count - cap].addingTimeInterval(Self.daySeconds)
        } else { nextSlot = nil }
        return UsageSnapshot(day: UsageTotals(day), week: UsageTotals(week), routes: routes,
                             dayActivity: UsageActivity(day,now:now,step:4*3600,count:6),
                             weekActivity: UsageActivity(week,now:now,step:Self.daySeconds,count:7),
                             dailyRequestCap: dailyRequestCap,
                             localCapRemaining: dailyRequestCap.map { max(0, $0 - day.count) },
                             nextLocalSlotAt: nextSlot)
    }

    /// Changing the cap is an explicit local setting. It never changes or
    /// describes an external subscription, account, rate limit or billing policy.
    func setDailyRequestCap(_ value: Int?) throws {
        guard Self.validCap(value) else { throw UsageLedgerIssue.invalidCap }
        let previous=dailyRequestCap
        try withSettingsWriter {
            guard dailyRequestCap==previous else{throw UsageLedgerIssue.staleSettings}
            try persist(records,cap:value)
        }
    }

    /// Optional local client limits apply only to new local inference attempts.
    /// The ledger transaction preserves existing counters and the daily cap.
    func setLocalBudget(_ budget: LocalInferenceBudget) throws {
        let previous=localBudget
        try withSettingsWriter {
            guard localBudget==previous else{throw UsageLedgerIssue.staleSettings}
            try persist(records,cap:dailyRequestCap,budget:budget)
        }
    }

    /// Call immediately before an actual inference dispatch, after all user
    /// previews/consents/validation. Never call for a draft or preflight.
    /// The attempt is persisted before dispatch, including future failures.
    @discardableResult
    func begin(route: UsageRoute, model: String? = nil, now: Date? = nil) throws -> UUID {
        let timestamp = now ?? Date()
        let clock = now == nil ? ContinuousClock.now : nil
        guard (issue==nil || waitingForOtherWriter),timestamp.timeIntervalSinceReferenceDate.isFinite else{throw UsageLedgerIssue.storage}
        if archive.directory != nil && writer == nil {
            writer=try takeWriter()
            do{try reloadUnderWriter(recover:true)}catch{markStorageFailure();releaseIfIdle();throw UsageLedgerIssue.storage}
        }
        do {
            let dayCount=within(Self.daySeconds,now:timestamp).count
            if let cap=dailyRequestCap,dayCount>=cap{throw UsageLedgerIssue.capReached}
            let cutoff=timestamp.addingTimeInterval(-8*Self.daySeconds)
            var next=records.filter{$0.started>cutoff || $0.outcome == .inFlight}
            guard next.count<Self.maxRequests else{throw UsageLedgerIssue.historyFull}
            let record=UsageRecord(route:route,started:timestamp);next.append(record)
            try persist(next,cap:dailyRequestCap)
            ownedRequests.insert(record.id)
            if let clock{activeClocks[record.id]=clock}
            return record.id
        } catch {releaseIfIdle();throw error}
    }

    private func measuredElapsed(_ record: UsageRecord, now: Date?) -> TimeInterval? {
        let value: Double
        if now == nil, let start = activeClocks[record.id] {
            let parts = start.duration(to: .now).components
            value = Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
        } else {
            value = (now ?? Date()).timeIntervalSince(record.started)
        }
        return value.isFinite && value >= 0 ? value : nil
    }

    /// This is receipt of the first visible text, not screen rendering time.
    /// Capture once, in process memory; persist only with the final outcome.
    func noteFirstVisibleDelta(_ id: UUID, now: Date? = nil) {
        guard ownedRequests.contains(id),firstVisible[id] == nil,
              let record = records.first(where: { $0.id == id && $0.outcome == .inFlight }),
              let elapsed = measuredElapsed(record, now: now) else { return }
        firstVisible[id] = elapsed
    }

    /// A second finish of the same ID is ignored. Unknown token counts are
    /// never approximated from text, character count, context or max tokens.
    func finish(_ id: UUID, outcome: UsageOutcome, inputTokens: Int? = nil,
                outputTokens: Int? = nil, now: Date? = nil) {
        guard ownedRequests.contains(id),outcome != .inFlight, let index = records.firstIndex(where: { $0.id == id && $0.outcome == .inFlight }) else { return }
        var next = records
        next[index].outcome = outcome
        next[index].inputTokens = UsageRecord.token(inputTokens)
        next[index].outputTokens = UsageRecord.token(outputTokens)
        let elapsed = measuredElapsed(next[index], now: now)
        next[index].elapsed = elapsed
        if let first = firstVisible.removeValue(forKey: id), let elapsed, first <= elapsed {
            next[index].firstVisibleElapsed = first
        }
        activeClocks[id] = nil
        defer {ownedRequests.remove(id);releaseIfIdle()}
        do { try persist(next, cap: dailyRequestCap) }
        catch {
            // Keep the observed result for this running process, but block
            // new inference until storage is repaired/reset. Reopening may
            // truthfully recover the last durable attempt as interrupted.
            records = next
            generation &+= 1
        }
    }

    /// Only a confirmed Stats recovery action may call this. It clears
    /// the inaccessible local usage history and local cap, not the chat
    /// library, credentials, account usage or external provider limits.
    /// Healthy usage history cannot be cleared through Stats.
    func resetAfterStorageFailure() throws {
        guard canRepairStorage else {
            if waitingForOtherWriter {throw UsageLedgerIssue.busyElsewhere}
            if !ownedRequests.isEmpty {throw UsageLedgerIssue.activeRequests}
            if issue != nil {throw UsageLedgerIssue.storage}
            throw UsageLedgerIssue.repairNotNeeded
        }
        try reset()
    }

    /// Only the explicit owner-directed app data reset should call this.
    /// Stats cannot silently erase existing requests to bypass the cap.
    func reset() throws {
        guard ownedRequests.isEmpty,writer==nil else {throw UsageLedgerIssue.activeRequests}
        let lease=try takeWriter();defer{WorkspaceArchiveStamp.releaseWriter(lease)}
        do {
            // Explicit recovery may remove corrupt bytes, but must not
            // silently erase another process's newer valid archive.
            guard let stamp=archiveStamp else { throw UsageLedgerIssue.storage }
            guard try currentStamp()==stamp else { throw UsageLedgerIssue.staleSettings }
            try archive.remove(expected:stamp)
            archiveStamp=try currentStamp()
        } catch {
            markStorageFailure()
            throw (error as? UsageLedgerIssue) ?? UsageLedgerIssue.storage
        }
        records = []
        activeClocks.removeAll()
        firstVisible.removeAll()
        dailyRequestCap = nil
        localBudget = .unrestricted
        waitingForOtherWriter=false
        issue = nil
        generation &+= 1
    }
}
