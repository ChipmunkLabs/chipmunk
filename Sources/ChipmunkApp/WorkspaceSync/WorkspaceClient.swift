import Combine
import CryptoKit
import Foundation

/// Connection-only categories: never copy a raw transport error, private
/// endpoint, host identity, invitation or user content into diagnostics.
enum LinkDiagnosticIssue: String, Equatable {
    case unreachable, accessDenied, expired, verificationFailed, inProgress, payloadTooLarge
    case localStorage, hostUnavailable, incompatible, noSavedPairing

    init?(error: Error) {
        if let issue = error as? DeviceLinkError {
            switch issue {
            case .offline: self = .unreachable
            case .denied: self = .accessDenied
            case .expired: self = .expired
            case .invalid: self = .verificationFailed
            case .busy: self = .inProgress
            case .large: self = .payloadTooLarge
            case .storage: self = .localStorage
            case .unavailable: self = .hostUnavailable
            }
        } else if let issue = error as? SyncProblem {
            switch issue {
            case .offline: self = .unreachable
            case .incompatible: self = .incompatible
            // A stale/denied operation or a host save failure is not a
            // connection failure; Recovery reports its own result.
            default: return nil
            }
        } else if error is CancellationError { return nil }
        else { self = .unreachable }
    }

    var title: String {
        switch self {
        case .unreachable: return "Mac not reachable"
        case .accessDenied: return "Pairing not authorized"
        case .expired: return "Pairing expired"
        case .verificationFailed: return "Connection verification failed"
        case .inProgress: return "Connection already in progress"
        case .payloadTooLarge: return "Transfer too large"
        case .localStorage: return "Saved pairing unavailable"
        case .hostUnavailable: return "Mac could not finish request"
        case .incompatible: return "Different link protocol versions"
        case .noSavedPairing: return "No saved pairing"
        }
    }

    var nextStep: String {
        switch self {
        case .unreachable:
            return "Check your private tunnel, the Mac's host switch, and whether the Mac is awake. On iPhone, check Local Network permission if required."
        case .accessDenied, .expired:
            return "Check authorized devices in Mac Link on your Mac. Request a new invitation if access was removed or expired."
        case .verificationFailed:
            return "Confirm the tunnel points to your intended Mac. Check both app versions and compare verification values when pairing. Never approve an unfamiliar fingerprint."
        case .inProgress:
            return "Let the current connection or task finish, then check again."
        case .payloadTooLarge:
            return "Open a smaller item or use the Mac for the full content."
        case .localStorage:
            return "Check the device's available storage and Keychain. Do not delete a saved pairing until any unconfirmed action is checked."
        case .hostUnavailable:
            return "Check the Chipmunk window and Mac Link host page on the Mac."
        case .incompatible:
            return "Update Chipmunk on both devices to compatible versions, then reconnect."
        case .noSavedPairing:
            return "Start hosting on the Mac and request a new invitation, then pair manually."
        }
    }
}

struct SyncReadbackMatch: Equatable {
    let entry: SyncEntry
    let blockID: String
    let revision: String
    let excerpt: String
}

/// Explicitly opened, completed documents only. This cache is never
/// serialized, never contains a review diff or authorization, and has
/// a fixed count and byte ceiling for phone memory.
struct SyncReadbackCache {
    struct Copy {
        let document: SyncDocument
        let viewedAt: Date
        fileprivate var usedAt: Date
        fileprivate let bytes: Int
    }
    static let maximumCount = 4
    static let maximumBytes = 2 * 1024 * 1024
    private(set) var copies: [SyncRef: Copy] = [:]

    mutating func remember(_ doc: SyncDocument, at time: Date) {
        guard [.chats, .chip, .miniChips, .artifacts, .inbox].contains(doc.ref.area),
              doc.gitStatus == nil, doc.sourceExcerpt == nil, doc.guidedProgress == nil,
              doc.codingReport == nil, doc.codingDiagnostics == nil, doc.codingReceipt == nil,
              !doc.revision.isEmpty,
              !doc.entry.flags.contains(.running), !doc.entry.flags.contains(.waiting),
              !doc.entry.flags.contains(.partial),
              !doc.blocks.contains(where: {
                  [.approval, .diff].contains($0.kind) || $0.flags.contains(.running) || $0.flags.contains(.partial)
              }) else { copies[doc.ref] = nil; return }
        if let previous = copies[doc.ref], previous.document.revision == doc.revision {
            copies[doc.ref] = Copy(document: previous.document, viewedAt: time,
                                   usedAt: time, bytes: previous.bytes)
            return
        }
        var safe = doc
        safe.actions = []
        // The cached page has no history cursor or model/mode controls.
        safe.older = nil
        safe.modes = []
        guard let encoded = try? SyncCodec.encode(safe), encoded.count <= Self.maximumBytes else {
            copies[doc.ref] = nil; return
        }
        copies[doc.ref] = Copy(document: safe, viewedAt: time, usedAt: time, bytes: encoded.count)
        while copies.count > Self.maximumCount || copies.values.reduce(0, { $0 + $1.bytes }) > Self.maximumBytes {
            guard let eldest = copies.min(by: {
                if $0.value.usedAt != $1.value.usedAt { return $0.value.usedAt < $1.value.usedAt }
                return $0.key.key < $1.key.key
            })?.key else { return }
            copies[eldest] = nil
        }
    }

    mutating func open(_ ref: SyncRef, at time: Date) -> Copy? {
        guard var copy = copies[ref] else { return nil }
        copy.usedAt = time
        copies[ref] = copy
        return copy
    }

    /// Device-only search: use the exact bodies already opened on this
    /// pairing, not a host query or a persisted search index.
    func search(_ query: String) -> [SyncReadbackMatch] {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.utf8.count <= 256 else { return [] }
        let ordered = copies.values.sorted {
            if $0.viewedAt != $1.viewedAt { return $0.viewedAt > $1.viewedAt }
            return $0.document.ref.key < $1.document.ref.key
        }
        return ordered.compactMap { copy in
            for block in copy.document.blocks {
                guard [.user, .assistant, .body, .text, .source, .note, .output, .version].contains(block.kind),
                      let match = block.text.range(of: question, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                let lower = block.text.index(match.lowerBound, offsetBy: -70, limitedBy: block.text.startIndex) ?? block.text.startIndex
                let upper = block.text.index(match.upperBound, offsetBy: 110, limitedBy: block.text.endIndex) ?? block.text.endIndex
                let excerpt = (lower == block.text.startIndex ? "" : "…") +
                    String(block.text[lower..<upper]) + (upper == block.text.endIndex ? "" : "…")
                return SyncReadbackMatch(entry: copy.document.entry, blockID: block.id,
                                         revision: copy.document.revision, excerpt: excerpt)
            }
            return nil
        }
    }

    mutating func retain(_ refs: Set<SyncRef>) { copies = copies.filter { refs.contains($0.key) } }
    mutating func remove(_ ref: SyncRef) { copies[ref] = nil }
    mutating func clear() { copies = [:] }
}

/// Mac and iPhone run the same client. All writes go through one persisted
/// outbox slot. Reconnecting only checks that operation's receipt.
@MainActor
final class WorkspaceClient: ObservableObject {
    let link: DeviceLinkClient
    @Published private(set) var connected = false
    @Published private(set) var online = false
    @Published private(set) var lastConnectionAttempt: Date?
    @Published private(set) var lastConnectionDiagnostic: LinkDiagnosticIssue?
    /// Time of the last authenticated host response on the current pairing.
    /// Not a claim that every item in the catalog was refreshed.
    @Published private(set) var lastHostResponse: Date?
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    @Published private(set) var catalog = SyncCatalog()
    @Published private(set) var document: SyncDocument?
    @Published private(set) var documentCachedAt: Date?
    @Published private(set) var keepRecentViews = true
    @Published private(set) var matches: [SyncEntry] = []
    @Published private(set) var matchesQuery: String?
    @Published private(set) var issue: String?
    @Published private(set) var pending: SyncCommand?
    @Published private(set) var lastForgetReceipt: WorkspaceForgetReceipt?
    private struct PreviousCacheCleanup {
        let peerID: UUID
        let receipt: WorkspaceForgetReceipt
    }
    private var previousCacheCleanup: PreviousCacheCleanup?
    var canRetryPreviousCacheCleanup: Bool { !connected && !busy && previousCacheCleanup != nil }
    /// Session-only known host/local outcome, independent from successful
    /// durable resolution of the local pending operation.
    @Published private(set) var pendingResolutionNote: String?
    private var knownNonDispatch: SyncVerifiedNonDispatch?
    private var undispatchedStaging: UUID?
    var codingMonitor: Bool { connected && link.peer?.isCodingMonitor == true }
    var control: Bool { connected && !codingMonitor && link.peer?.clientGrantValid == true && link.peer?.access == .control && (link.peer?.expires ?? .distantPast) > now() && localWritesAvailable }
    var unconfirmed: Bool { pending != nil }

    private struct Draft: Codable {
        var text: String
        var revision: String
        // Optional backward-compatible exact original editable Mac body.
        // Older drafts never invent a missing historical base from current text.
        var baseText: String? = nil
    }
    private struct Cache: Codable {
        var version = 1
        var drafts: [String: Draft] = [:]
        var pending: SyncCommand?
        var recent: [SyncEntry] = []
    }
    private let directory: URL?
    private let now: () -> Date
    private var cacheIO: DeviceSealedCache?
    private var cacheStamp: DeviceSealedCache.Stamp?
    private var cachePlaintextDigest: Data?
    var localWritesAvailable: Bool { !link.remembered || (!damagedCache && cacheIO != nil && cacheStamp != nil) }
    private var damagedCache = false
    private var cache = Cache()
    private var readback = SyncReadbackCache()
    private var active = false
    private var poll: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var save: Task<Void, Never>?
    private var generation = 0
    private var navigation = 0
    private var searchEpoch = 0
    private var refreshEpoch = 0
    private var focused: SyncRef?
    private var missingReceipts = 0
    private var waiting = [CheckedContinuation<Void, Never>]()
    private var exchanging = false
    private var lastCatalog = Date.distantPast
    private var cacheWarning: String?
    private var historyPrefix: [SyncBlock] = []
    private var previousCursor: String?

    init(store: DeviceLinkStore = .keychain, directory: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.now = now
        link = DeviceLinkClient(store: store, now: now)
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Chipmunk/DeviceDrafts", isDirectory: true)
    }

    func clearIssue() { issue = nil }

    nonisolated static func validSearch(_ query: String) -> Bool {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !question.isEmpty && question.utf8.count <= 256
    }

    var recentViewCount: Int { readback.copies.count }
    func searchOpenedCopies(_ query: String) -> [SyncReadbackMatch] { codingMonitor ? [] : readback.search(query) }

    func setKeepRecentViews(_ enabled: Bool) {
        keepRecentViews = enabled
        if !enabled {
            readback.clear()
            if documentCachedAt != nil {
                document = nil
                documentCachedAt = nil
                historyPrefix = []; previousCursor = nil
            }
        }
    }

    /// Local text backup never requires the Mac to answer, but the exact
    /// current pairing must still be authorized and not an expired monitor.
    /// A damaged sealed write must not prevent the owner from backing up
    /// private text that remains in this device's current memory.
    private func localRecoveryPeer() -> DeviceLinkPeer? {
        guard connected, !codingMonitor, let peer = link.peer, peer.clientGrantValid,
              peer.access == .control, peer.expires > now() else { return nil }
        return peer
    }

    func captureLocalDraftRecovery(_ ref: SyncRef) -> CompanionLocalRecoverySnapshot? {
        guard let peer = localRecoveryPeer(), ref.acceptsLocalDraft,
              let draft = cache.drafts[ref.key] else { return nil }
        return .init(origin: .draft(ref: ref, baseRevision: draft.revision), peerID: peer.id,
                     clientGeneration: generation, text: draft.text)
    }

    func captureLocalPendingTextRecovery() -> CompanionLocalRecoverySnapshot? {
        guard let peer = localRecoveryPeer(), let command = pending,
              [.send, .edit, .newArtifact, .newSchedule].contains(command.action),
              let fingerprint = try? SyncCodec.fingerprint(command) else { return nil }
        return .init(origin: .pending(id: command.id, fingerprint: fingerprint), peerID: peer.id,
                     clientGeneration: generation, text: command.text)
    }

    func localRecoveryStillCurrent(_ snapshot: CompanionLocalRecoverySnapshot) -> Bool {
        guard let peer = localRecoveryPeer(), peer.id == snapshot.peerID,
              generation == snapshot.clientGeneration else { return false }
        switch snapshot.origin {
        case .draft(let ref, let base):
            guard ref.acceptsLocalDraft, let current = cache.drafts[ref.key],
                  current.revision.utf8.elementsEqual(base.utf8) else { return false }
            return Data(current.text.utf8) == snapshot.bytes
        case .pending(let id, let fingerprint):
            guard let current = pending, current.id == id,
                  [.send, .edit, .newArtifact, .newSchedule].contains(current.action),
                  (try? SyncCodec.fingerprint(current)) == fingerprint else { return false }
            return Data(current.text.utf8) == snapshot.bytes
        }
    }

    func draft(for ref: SyncRef) -> String { ref.acceptsLocalDraft ? cache.drafts[ref.key]?.text ?? "" : "" }
    func hasDraft(for ref: SyncRef) -> Bool { ref.acceptsLocalDraft && cache.drafts[ref.key] != nil }
    var draftReferences: [SyncRef] {
        cache.drafts.keys.compactMap(SyncRef.init(draftKey:)).filter(\.acceptsLocalDraft).sorted { $0.key < $1.key }
    }

    func draftConflict(for ref: SyncRef) -> Bool {
        guard let draft = cache.drafts[ref.key], let document, document.ref == ref,
              [.artifacts, .scratchpad].contains(ref.area) else { return false }
        return draft.revision.isEmpty || draft.revision != document.revision
    }

    func setDraft(_ value: String, for ref: SyncRef) {
        guard connected, control, ref.acceptsLocalDraft else { return }
        guard value.utf8.count <= 2 * 1024 * 1024 else {
            issue = "This local draft is too large. Keep its original elsewhere and paste a smaller section."
            return
        }
        let initial = document?.ref == ref ? document?.revision ?? "" : ""
        let isEdit = ref.area == .artifacts || ref.area == .scratchpad
        if isEdit, cache.drafts[ref.key] == nil, initial.isEmpty {
            issue = "Open an exact Mac document version before starting a new local edit."; return
        }
        if value.isEmpty && !isEdit { discardDraft(for: ref); return }
        guard cache.drafts[ref.key]?.text.utf8.elementsEqual(value.utf8) != true else { return }
        objectWillChange.send()
        if let prior = cache.drafts[ref.key] {
            cache.drafts[ref.key] = Draft(text: value, revision: prior.revision, baseText: prior.baseText)
        } else {
            let base: String?
            if isEdit, !initial.isEmpty, let document, document.ref == ref,
               let body = document.completeEditableBody, body.utf8.count <= 2 * 1024 * 1024 { base = body }
            else { base = nil }
            cache.drafts[ref.key] = Draft(text: value, revision: initial, baseText: base)
        }
        scheduleSave()
    }

    /// The explicit receipt handoff must not merely rely on the composer's
    /// debounce: a remembered pairing confirms local sealed persistence
    /// before claiming success. A failed write restores the exact prior
    /// in-memory draft and attempts the same restoration on disk, never send.
    @discardableResult
    func commitReviewedCodingFollowUp(_ value: String, previous: String, for ref: SyncRef) -> Bool {
        guard connected, canAct, !codingMonitor, ref.area == .chats, pending == nil,
              value.utf8.count <= SyncAction.send.textByteLimit, !value.utf8.contains(0),
              draft(for: ref).utf8.elementsEqual(previous.utf8) else { return false }
        let original = cache.drafts[ref.key]
        setDraft(value, for: ref)
        guard draft(for: ref).utf8.elementsEqual(value.utf8) else { return false }
        let restoredNotice = "The local follow-up could not be saved. The prior draft was restored."
        let uncertainNotice = "The local follow-up could not be confirmed on disk. The prior draft was restored in memory; keep this device open and check storage. No message was sent."
        if link.remembered, !flush() {
            objectWillChange.send()
            cache.drafts[ref.key] = original
            let restored = flush()
            issue = restored ? restoredNotice : uncertainNotice
            return false
        }
        if issue == restoredNotice || issue == uncertainNotice { issue = nil }
        return true
    }

    func discardDraft(for ref: SyncRef) {
        guard pending?.target != ref, cache.drafts[ref.key] != nil else { return }
        objectWillChange.send()
        cache.drafts[ref.key] = nil
        scheduleSave()
    }

    /// Explicit recovery deletion must not discard a draft tied to an
    /// unresolved mutation or claim success when persistence failed.
    func discardRecoveryDraft(for ref: SyncRef) {
        guard connected, !busy, pending?.target != ref,
              let previous = cache.drafts[ref.key] else { return }
        objectWillChange.send()
        cache.drafts[ref.key] = nil
        if !flush() {
            objectWillChange.send()
            cache.drafts[ref.key] = previous
        }
    }

    @discardableResult
    func adoptLatest(for ref: SyncRef, reviewedRevision: String, reviewedCurrent: String, reviewedDraft: String) -> Bool {
        guard let document, document.ref == ref, documentCachedAt == nil, online, control,
              pending == nil, !busy, !loading, [.artifacts, .scratchpad].contains(ref.area),
              document.revision.utf8.elementsEqual(reviewedRevision.utf8),
              let body = document.completeEditableBody, body.utf8.elementsEqual(reviewedCurrent.utf8),
              let prior = cache.drafts[ref.key], prior.text.utf8.elementsEqual(reviewedDraft.utf8) else {
            issue = "The Mac or this draft changed while you were reviewing. Open the comparison again."
            return false
        }
        return retainRebasedDraft(for: ref, prior: prior,
                                 next: Draft(text: prior.text, revision: document.revision, baseText: body))
    }

    func prepareDraftMerge(for ref: SyncRef) -> CompanionDraftMergeAvailability {
        guard let document, document.ref == ref, documentCachedAt == nil, online, control,
              pending == nil, !busy, !loading, [.artifacts, .scratchpad].contains(ref.area),
              let current = document.completeEditableBody, let draft = cache.drafts[ref.key],
              !draft.revision.isEmpty, draft.revision != document.revision,
              let peer = link.peer else { return .unavailable }
        guard let original = draft.baseText else { return .noOriginalBase }
        switch CompanionThreeWayMerge.propose(base: original, mac: current, local: draft.text) {
        case .unavailable: return .unavailable
        case .conflict(let mac, let local): return .conflict(macLine: mac, localLine: local)
        case .proposal(let proposal):
            return .proposal(.init(ref: ref, baseRevision: draft.revision, currentRevision: document.revision,
                                   base: original, current: current, local: draft.text, peerID: peer.id,
                                   clientGeneration: generation, proposal: proposal))
        }
    }

    /// The exact reviewed base/local/current and computed proposal are
    /// revalidated immediately before durable local rebase. No SyncCommand,
    /// remote request, model call or artifact write is constructed.
    @discardableResult
    func applyMergedDraft(_ review: CompanionDraftMergeReview) -> Bool {
        guard connected, online, control, !busy, !loading, pending == nil,
              generation == review.clientGeneration, link.peer?.id == review.peerID,
              let document, document.ref == review.ref, documentCachedAt == nil,
              document.revision.utf8.elementsEqual(review.currentRevision.utf8),
              let current = document.completeEditableBody, current.utf8.elementsEqual(review.current.utf8),
              let prior = cache.drafts[review.ref.key], prior.revision.utf8.elementsEqual(review.baseRevision.utf8),
              let original = prior.baseText, original.utf8.elementsEqual(review.base.utf8),
              prior.text.utf8.elementsEqual(review.local.utf8),
              case .proposal(let recomputed) = CompanionThreeWayMerge.propose(base: original, mac: current, local: prior.text),
              recomputed == review.proposal, let merged = recomputed.text,
              merged.utf8.count <= 2 * 1024 * 1024 else {
            issue = "The exact draft, original base or Mac version changed. Review the merge again."
            return false
        }
        return retainRebasedDraft(for: review.ref, prior: prior,
                                 next: Draft(text: merged, revision: document.revision, baseText: current))
    }

    /// A reviewed local rebase must not merely rely on the composer debounce.
    /// Confirm remembered sealed persistence or restore the prior exact draft.
    /// Temporary pairings remain memory-only, with a separate normal Save.
    private func retainRebasedDraft(for ref: SyncRef, prior: Draft, next: Draft) -> Bool {
        objectWillChange.send(); cache.drafts[ref.key] = next
        if link.remembered, !flush() {
            objectWillChange.send(); cache.drafts[ref.key] = prior
            let restored = flush()
            issue = restored
                ? "The reviewed local rebase could not be saved. The original local draft and base were restored. No Mac change was sent."
                : "The local rebase could not be confirmed on disk. The original draft and base remain in memory. Keep this device open and check storage. No Mac change was sent."
            return false
        }
        issue = nil
        return true
    }

    private func scheduleSave() {
        save?.cancel()
        save = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !Task.isCancelled { self?.flush() }
        }
    }

    @discardableResult
    private func flush() -> Bool {
        save?.cancel(); save = nil
        guard !codingMonitor, link.remembered, connected else { return true }
        guard !damagedCache, let cacheIO, let cacheStamp else {
            issue = "The local sealed outbox is unavailable. Close the other writer or inspect this device's cache before sending."
            return false
        }
        do {
            cache.pending = pending
            let data = try SyncCodec.encode(cache)
            guard data.count <= 16 * 1024 * 1024 else { throw SyncProblem.large }
            let digest = Data(SHA256.hash(data: data))
            if digest == cachePlaintextDigest {
                try cacheIO.verify(expected: cacheStamp)
            } else {
                let sealed = try link.protect(data)
                self.cacheStamp = try cacheIO.write(sealed, expected: cacheStamp)
                cachePlaintextDigest = digest
            }
            cacheWarning = nil
            return true
        } catch DeviceSealedCache.Problem.needsInspection {
            cacheWarning = "A private encrypted cache transaction requires inspection. No unconfirmed local operation was cleared; do not repeat an action."
        } catch DeviceSealedCache.Problem.changed {
            cacheWarning = "The device's encrypted cache changed. It was not overwritten automatically. Keep this window open and check local storage."
        } catch {
            cacheWarning = "Couldn’t save the device draft. Keep this window open and check device storage."
        }
        issue = cacheWarning
        return false
    }

    private func purgeExactPeerCache(_ id: UUID) -> WorkspaceForgetReceipt.Cache {
        if let cacheIO, cacheIO.peerID == id {
            do { return try cacheIO.remove() }
            catch DeviceSealedCache.Problem.unsafeEntry { return .unsafeRetained }
            catch { return .unconfirmed }
        }
        return WorkspaceDeviceCacheCleanup.remove(peerID: id, directory: directory)
    }

    private func discardLegacyMonitorCache() {
        save?.cancel(); save = nil
        let previous = cacheIO, expected = cacheStamp
        let removable = !damagedCache && cache.drafts.isEmpty && cache.pending == nil && pending == nil
        let hadStorageIssue = damagedCache
        cacheIO = nil; cacheStamp = nil; cachePlaintextDigest = nil; damagedCache = false; cache = Cache(); pending = nil
        pendingResolutionNote = nil; knownNonDispatch = nil; undispatchedStaging = nil
        readback.clear(); document = nil; documentCachedAt = nil
        historyPrefix = []; previousCursor = nil
        if let focused, !focused.isCodingMonitorAllowed { closeDocument() }
        defer { previous?.release() }
        guard removable, let previous, let expected else {
            if hadStorageIssue || previous != nil {
                issue = "An older or unavailable device cache was left untouched and will not be used by the coding monitor."
            }
            return
        }
        do { _ = try previous.remove(expected: expected) }
        catch { issue = "Couldn’t safely remove the older coding monitor metadata cache; it will not be used or updated." }
    }

    private func loadCache() {
        cacheIO?.release(); cacheIO = nil; cacheStamp = nil; cachePlaintextDigest = nil
        if codingMonitor {
            // Monitor projections and grants never enter a sealed cache.
            cache = Cache(); pending = nil
            readback.clear(); catalog = SyncCatalog()
            return
        }
        guard let peer = link.peer, link.remembered else { return }
        guard let directory else {
            damagedCache = true; issue = "The device's encrypted cache directory is unavailable. This instance is read-only."; return
        }
        do {
            let io = try DeviceSealedCache(peerID: peer.id, directory: directory)
            let readback = try io.read()
            cacheIO = io; cacheStamp = readback.stamp
            guard let sealed = readback.ciphertext else { return }
            let data = try link.unprotect(sealed)
            cachePlaintextDigest = Data(SHA256.hash(data: data))
            cache = try JSONDecoder().decode(Cache.self, from: data)
            guard cache.version == 1 else { throw SyncProblem.incompatible }
            guard cache.drafts.allSatisfy({ key, value in
                guard let ref = SyncRef(draftKey: key), ref.acceptsLocalDraft,
                      value.text.utf8.count <= 2 * 1024 * 1024 else { return false }
                if let base = value.baseText {
                    return [.artifacts, .scratchpad].contains(ref.area) && !value.revision.isEmpty && base.utf8.count <= 2 * 1024 * 1024
                }
                return true
            }) else { throw SyncProblem.invalid }
            pending = cache.pending
            cache.recent = Self.offlineEntries(cache.recent)
            catalog.entries = cache.recent
        } catch {
            cacheIO?.release(); cacheIO = nil; cacheStamp = nil; cachePlaintextDigest = nil
            damagedCache = true; cache = Cache(); pending = nil
            if (error as? DeviceSealedCache.Problem) == .busy {
                issue = "Another Chipmunk instance owns this device's encrypted outbox. This instance is read-only; close the other writer before reconnecting."
            } else if (error as? DeviceSealedCache.Problem) == .needsInspection {
                issue = "An interrupted encrypted cache transaction was retained. This instance is read-only; inspect prior work on the Mac or explicitly forget the saved pairing."
            } else {
                issue = "Can’t safely read the saved outbox. Existing encrypted files were left untouched. Check prior work on the Mac."
            }
        }
    }

    func pair(host: String, port: UInt16, code: String, name: String, remember: Bool) async {
        guard !busy, !connected else { return }
        busy = true
        let attempt = generation
        defer { if generation == attempt { busy = false; startPoll() } }
        issue = nil
        lastConnectionAttempt = Date()
        lastConnectionDiagnostic = nil
        do {
            try await link.pair(host: host, port: port, code: code, name: name, remember: remember)
            guard attempt == generation else { return }
            connected = true
            scheduleLocalExpiry()
            loadCache()
            await refresh()
        } catch { if attempt == generation { report(error) } }
    }

    func cancelPairing() {
        guard !connected else { return }
        disconnect()
    }

    func restore() async {
        guard !connected, !busy else { return }
        busy = true
        let attempt = generation
        defer { if generation == attempt { busy = false; startPoll() } }
        issue = nil
        lastConnectionAttempt = Date()
        lastConnectionDiagnostic = nil
        do {
            guard try link.restore() else {
                lastConnectionDiagnostic = .noSavedPairing
                issue = "No saved Mac on this device. Pair with an invitation from your Mac."
                return
            }
            connected = true
            scheduleLocalExpiry()
            loadCache()
            await refresh()
            if attempt == generation, online, pending != nil { await resolvePending() }
        } catch { if attempt == generation { report(error) } }
    }

    private func scheduleLocalExpiry() {
        expiryTask?.cancel(); expiryTask = nil
        guard let peer = link.peer, connected else { return }
        let token = generation
        expiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, peer.expires.timeIntervalSince(self?.now() ?? Date()))))
            guard !Task.isCancelled, let self, self.generation == token,
                  self.connected, self.link.peer?.id == peer.id else { return }
            if self.link.expireIfNeeded() { self.report(DeviceLinkError.expired) }
            else { self.scheduleLocalExpiry() }
        }
    }

    func setActive(_ value: Bool) {
        if link.expireIfNeeded() { report(DeviceLinkError.expired) }
        guard active != value else { return }
        active = value
        if active { startPoll(immediate: true) }
        else {
            poll?.cancel(); poll = nil
            if connected { flush() }
            online = false
            clearLiveCodingProjection()
        }
    }

    /// A coding receipt isn't an offline claim, and an offered patch or
    /// report must not stay visible after losing the ability to check host
    /// authorization. Focus stays put so reconnection requests that exact
    /// target again; stale in-flight replies are unable to repopulate it.
    private func clearLiveCodingProjection() {
        refreshEpoch += 1; searchEpoch += 1
        let safeEntries = catalog.entries.filter { !$0.ref.isLiveCodingDetail }.map(Self.offlineCodingEntry)
        if safeEntries != catalog.entries {
            catalog.entries = safeEntries
            // Force a fresh catalog rather than send a fingerprint for a
            // filtered-in-memory view that no longer matches server bytes.
            catalog.revision = ""
        }
        if codingMonitor {
            catalog.status = "Coding monitor · reconnect for live activity"
            catalog.revision = ""
            matches = []; matchesQuery = nil
        } else {
            matches = matches.filter { !$0.ref.isLiveCodingDetail }.map(Self.offlineCodingEntry)
        }
        if focused?.area == .code || document?.ref.area == .code ||
            focused?.area == .reviews || document?.ref.area == .reviews {
            navigation += 1
            document = nil; documentCachedAt = nil; loading = false
            historyPrefix = []; previousCursor = nil
        }
    }

    private func startPoll(immediate: Bool = false) {
        guard active, connected, poll == nil else { return }
        poll = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                let streaming = self?.document?.entry.flags.contains(.running) == true
                let delay: UInt64 = self?.online == true ? (streaming ? 450 : 2500) : 5000
                if !immediate || !first { try? await Task.sleep(nanoseconds: delay * 1_000_000) }
                first = false
                guard !Task.isCancelled, let self, self.active, self.connected else { return }
                if !self.busy && !self.loading {
                    if !streaming || Date().timeIntervalSince(self.lastCatalog) > 5 { await self.refresh() }
                    else if let focused = self.focused { await self.reload(focused, at: self.navigation) }
                    if self.online, self.pending != nil, self.missingReceipts < 3, !self.busy {
                        await self.reconcile()
                    }
                }
            }
        }
    }

    func disconnect() {
        if link.expireIfNeeded() { report(DeviceLinkError.expired); return }
        // Keep the in-memory outbox available when persisting a remembered
        // pairing fails. An explicit forget is still available if desired.
        // A read-only instance that could not acquire or decode this cache
        // never owned a pending mutation. It can disconnect without trying
        // to write/erase the other process's authoritative encrypted file.
        let neverOwnedOutbox = damagedCache && cacheIO == nil && pending == nil && cache.drafts.isEmpty
        if connected, !neverOwnedOutbox, !flush() { return }
        let unconfirmedTemporary = connected && !link.remembered && pending != nil
        reset()
        if unconfirmedTemporary {
            issue = "An unconfirmed action may already have reached the Mac. Check the Mac before repeating it."
        }
    }

    private func reset() {
        generation += 1; navigation += 1; searchEpoch += 1; refreshEpoch += 1
        poll?.cancel(); poll = nil
        save?.cancel(); save = nil
        expiryTask?.cancel(); expiryTask = nil
        link.disconnect()
        cacheIO?.release(); cacheIO = nil; cacheStamp = nil; cachePlaintextDigest = nil
        damagedCache = false; pending = nil; missingReceipts = 0; cacheWarning = nil
        pendingResolutionNote = nil; knownNonDispatch = nil; undispatchedStaging = nil
        connected = false; online = false; lastHostResponse = nil
        lastConnectionAttempt = nil; lastConnectionDiagnostic = nil; busy = false; loading = false
        catalog = SyncCatalog(); cache = Cache(); matches = []; matchesQuery = nil; issue = nil
        readback.clear()
        closeDocument()
    }

    func forget() async {
        guard !busy, connected, let peer = link.peer else { return }
        busy = true
        poll?.cancel(); poll = nil
        save?.cancel(); save = nil
        refreshEpoch += 1; searchEpoch += 1; navigation += 1
        let remembered = link.remembered, hadPending = pending != nil
        var remote: WorkspaceForgetReceipt.Remote = .unconfirmed
        await acquire()
        do { try await link.revokeRemoteAccess(); remote = .confirmedRemoved }
        catch { if link.retiredPairing?.peerID == peer.id { remote = .accessEnded } }
        release()
        // Remote leave and local deletion are independent. Never let a
        // Keychain failure falsely report that remote revocation failed.
        var credential: WorkspaceForgetReceipt.Credential = remembered ? .confirmedRemoved : .notSaved
        do { try link.forget() }
        catch { credential = .unconfirmed }
        let cache: WorkspaceForgetReceipt.Cache = remembered
            ? purgeExactPeerCache(peer.id) : .notExpected
        reset()
        let receipt = WorkspaceForgetReceipt(remote: remote, credential: credential, cache: cache, hadPending: hadPending)
        recordForget(receipt, peerID: peer.id)
        issue = cleanupIssue(receipt)
    }

    private func recordForget(_ receipt: WorkspaceForgetReceipt, peerID: UUID) {
        switch receipt.cache {
        case .unsafeRetained, .unconfirmed: previousCacheCleanup = .init(peerID: peerID, receipt: receipt)
        case .removed, .absent, .notExpected:
            if previousCacheCleanup?.peerID == peerID { previousCacheCleanup = nil }
        }
        lastForgetReceipt = receipt
    }

    private func cleanupIssue(_ receipt: WorkspaceForgetReceipt) -> String? {
        if receipt.credential == .unconfirmed || receipt.cache == .unconfirmed || receipt.cache == .unsafeRetained || receipt.remote == .unconfirmed {
            return "Some cleanup could not be confirmed. Review the cleanup result below."
        }
        return nil
    }

    /// An independent prior partial result may have removed the credential,
    /// so no Keychain lookup can recover its cache ID. Keep this one exact
    /// owner-selected identity in current memory only; never enumerate peers.
    func retryPreviousCacheCleanup() {
        guard canRetryPreviousCacheCleanup, let previous = previousCacheCleanup else { return }
        busy = true; defer { busy = false }
        let cache = WorkspaceDeviceCacheCleanup.remove(peerID: previous.peerID, directory: directory)
        let receipt = WorkspaceForgetReceipt(remote: previous.receipt.remote, credential: previous.receipt.credential,
                                             cache: cache, hadPending: previous.receipt.hadPending)
        recordForget(receipt, peerID: previous.peerID)
        issue = cleanupIssue(receipt)
    }

    /// Explicit local-only removal of the single verified saved peer while
    /// disconnected. No automatic network call or directory enumeration.
    func forgetDisconnectedSaved() {
        guard !busy, !connected else { return }
        busy = true
        defer { busy = false }
        do {
            let retired = link.retiredPairing
            let savedID = try link.savedPeerForCleanup()
            if let retired, !retired.credentialRemoved, let savedID, retired.peerID != savedID {
                throw DeviceLinkError.storage // Never remove a different replacement credential.
            }
            guard let peerID = savedID ?? (retired?.wasRemembered == true ? retired?.peerID : nil) else {
                issue = "No saved pairing was found on this device. No cache was selected or removed."; return
            }
            var credential: WorkspaceForgetReceipt.Credential = .confirmedRemoved
            do {
                if let savedID { try link.forgetSavedPeer(savedID) }
                else { try link.confirmNoSavedPairing() }
            } catch { credential = .unconfirmed }
            let cache = WorkspaceDeviceCacheCleanup.remove(peerID: peerID, directory: directory)
            let receipt = WorkspaceForgetReceipt(remote: .notContacted, credential: credential, cache: cache, hadPending: false)
            recordForget(receipt, peerID: peerID)
            issue = cleanupIssue(receipt)
        } catch {
            issue = "The saved pairing could not be verified. Its credential and caches were left untouched; check Keychain."
        }
    }

    nonisolated static func monitorDocumentValid(_ doc: SyncDocument) -> Bool {
        guard doc.ref.isCodingMonitorAllowed, doc.entry.projectID == nil, doc.actions.isEmpty,
              doc.modelID == nil, doc.modes.isEmpty, doc.modeID == nil, doc.older == nil,
              doc.blocks.allSatisfy({ $0.link.map(\.isCodingMonitorAllowed) ?? true }) else { return false }
        if doc.ref.id == "main" {
            return doc.codingReceipt == nil && doc.codingReport == nil && doc.codingDiagnostics == nil &&
                doc.guidedProgress == nil && doc.sourceExcerpt == nil && doc.gitStatus == nil && doc.blocks.allSatisfy { [.status, .event, .link].contains($0.kind) }
        }
        if doc.ref.id.hasPrefix("activity:"), let receipt = doc.codingReceipt {
            return receipt.ref == doc.ref && doc.blocks == receipt.blocks && doc.codingReport == nil &&
                doc.codingDiagnostics == nil && doc.guidedProgress == nil && doc.sourceExcerpt == nil && doc.gitStatus == nil
        }
        if doc.ref.id.hasPrefix("report:"), let report = doc.codingReport {
            return report.ref == doc.ref && report.valid && doc.blocks == report.blocks &&
                doc.codingReceipt == nil && doc.codingDiagnostics == nil && doc.guidedProgress == nil && doc.sourceExcerpt == nil && doc.gitStatus == nil
        }
        if doc.ref.id.hasPrefix("diagnostics:"), let snapshot = doc.codingDiagnostics {
            return snapshot.ref == doc.ref && snapshot.valid && doc.blocks == snapshot.blocks &&
                doc.codingReceipt == nil && doc.codingReport == nil && doc.guidedProgress == nil && doc.sourceExcerpt == nil && doc.gitStatus == nil
        }
        if doc.ref.id.hasPrefix("guided:"), let progress = doc.guidedProgress {
            return progress.ref == doc.ref && progress.valid && doc.blocks == progress.blocks &&
                doc.codingReceipt == nil && doc.codingReport == nil && doc.codingDiagnostics == nil && doc.sourceExcerpt == nil && doc.gitStatus == nil
        }
        if doc.ref.id.hasPrefix("source:"), let excerpt = doc.sourceExcerpt {
            return excerpt.ref == doc.ref && excerpt.valid && doc.blocks == excerpt.blocks &&
                doc.codingReceipt == nil && doc.codingReport == nil && doc.codingDiagnostics == nil && doc.guidedProgress == nil && doc.gitStatus == nil
        }
        if doc.ref.id.hasPrefix("git:"), let status = doc.gitStatus {
            return status.ref == doc.ref && status.valid && doc.blocks == status.blocks &&
                doc.codingReceipt == nil && doc.codingReport == nil && doc.codingDiagnostics == nil && doc.guidedProgress == nil && doc.sourceExcerpt == nil
        }
        return false
    }

    private func report(_ error: Error) {
        let confirmedAccessEnd = (error as? DeviceLinkError).map { [.denied, .expired].contains($0) } == true && link.retiredPairing != nil
        if !confirmedAccessEnd && (error is CancellationError || Task.isCancelled) { return }
        if codingMonitor, let problem = error as? SyncProblem, problem == .invalid || problem == .denied {
            // Incompatible projections fail closed rather than retaining a
            // previous live monitor view while its authorization is unclear.
            catalog = SyncCatalog(); document = nil; documentCachedAt = nil
            readback.clear(); matches = []; matchesQuery = nil; online = false
        }
        let attempt = lastConnectionAttempt
        let diagnostic = LinkDiagnosticIssue(error: error)
        if let linkError = error as? DeviceLinkError {
            if linkError == .denied || linkError == .expired {
                if let retired = link.retiredPairing {
                    let hadPending = pending != nil
                    let cache = retired.wasRemembered ? purgeExactPeerCache(retired.peerID) : .notExpected
                    let credential: WorkspaceForgetReceipt.Credential = !retired.wasRemembered ? .notSaved : retired.credentialRemoved ? .confirmedRemoved : .unconfirmed
                    let receipt = WorkspaceForgetReceipt(remote: .accessEnded, credential: credential, cache: cache, hadPending: hadPending)
                    // Clear all private projection and pending body immediately,
                    // even if local Keychain/cache cleanup was not possible.
                    reset(); recordForget(receipt, peerID: retired.peerID)
                    issue = linkError.localizedDescription + (cleanupIssue(receipt).map { " " + $0 } ?? "")
                } else if connected {
                    let hadPending = pending != nil
                    reset()
                    issue = linkError.localizedDescription + (hadPending ? " An unresolved action may already have reached the Mac; inspect it there." : "")
                } else { issue = linkError.localizedDescription }
            } else {
                if linkError != .busy && linkError != .large { online = false }
                issue = linkError.localizedDescription
            }
        } else if let problem = error as? SyncProblem {
            issue = problem.localizedDescription
        } else {
            online = false
            issue = SyncProblem.offline.localizedDescription
        }
        if !online { clearLiveCodingProjection() }
        if let diagnostic {
            // A revocation resets the pairing and cache. Preserve only
            // the safe category + time for troubleshooting afterward.
            lastConnectionAttempt = attempt
            lastConnectionDiagnostic = diagnostic
        }
    }

    private func acquire() async {
        if !exchanging { exchanging = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func release() {
        if waiting.isEmpty { exchanging = false }
        else { waiting.removeFirst().resume() }
    }

    private func exchange(_ req: SyncRequest) async throws -> SyncResponse {
        let token = generation
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        guard connected, token == generation else { throw CancellationError() }
        var request = req
        request.liveCodingShares = true
        request.liveCodingDiagnostics = true
        request.liveGuidedCodingProgress = true
        request.codingEvidenceV2 = true
        request.liveSourceExcerpts = true
        request.outboxProofV2 = true
        request.liveGitStatus = true
        let bytes = try SyncCodec.encode(request)
        guard bytes.count <= SyncCodec.maxRequest else { throw SyncProblem.large }
        do {
            lastConnectionAttempt = Date()
            let raw = try await link.send(bytes)
            try Task.checkCancellation()
            guard token == generation, connected else { throw CancellationError() }
            online = true
            lastHostResponse = Date()
            lastConnectionDiagnostic = nil
            return try SyncCodec.response(raw, for: request)
        } catch {
            guard token == generation else { throw CancellationError() }
            throw error
        }
    }

    func retryConnection() async {
        if !connected { await restore(); return }
        issue = nil
        await refresh()
        if online, pending != nil { await reconcile() }
    }

    func refresh() async {
        guard connected else { return }
        refreshEpoch += 1
        let epoch = refreshEpoch
        do {
            var result = try await exchange(SyncRequest(operation: .catalog, since: catalog.revision))
            if !result.unchanged {
                guard var update = result.catalog else { throw SyncProblem.invalid }
                var visited = Set<String>()
                while let cursor = result.next {
                    guard epoch == refreshEpoch else { return }
                    guard visited.insert(cursor).inserted, visited.count <= 512 else { throw SyncProblem.invalid }
                    result = try await exchange(SyncRequest(operation: .catalog, since: update.revision, cursor: cursor))
                    guard let more = result.catalog, more.revision == update.revision, more.peerScope == update.peerScope else { throw SyncProblem.stale }
                    update.entries += more.entries
                }
                guard epoch == refreshEpoch, Set(update.entries.map(\.id)).count == update.entries.count else { return }
                if codingMonitor || update.peerScope == .codingMonitor {
                    guard update.peerScope == .codingMonitor,
                          update.entries.allSatisfy({ $0.ref.isCodingMonitorAllowed && $0.projectID == nil }),
                          update.models.isEmpty, update.selectedModel.isEmpty, update.actions.isEmpty else {
                        throw SyncProblem.invalid
                    }
                    if !codingMonitor {
                        // Verified encrypted host response, never a caller
                        // hint. Upgrade an old phone's remembered read marker
                        // only to this more restrictive monitor role.
                        do { try link.adoptAuthenticatedMonitorScope() }
                        catch {
                            guard codingMonitor else { throw SyncProblem.invalid }
                            issue = "Coding monitor is active; the local scope marker could not be saved."
                        }
                        guard codingMonitor else { throw SyncProblem.invalid }
                        discardLegacyMonitorCache()
                    }
                }
                catalog = update
                if !codingMonitor { readback.retain(Set(update.entries.map(\.ref))) }
                let recents = Self.offlineEntries(update.entries)
                if !codingMonitor, link.remembered, localWritesAvailable, cache.recent != recents {
                    cache.recent = recents
                    scheduleSave()
                }
            }
            guard epoch == refreshEpoch else { return }
            lastCatalog = Date()
            if let focused { await reload(focused, at: navigation) }
        } catch { if epoch == refreshEpoch { report(error) } }
    }

    /// Cache bounded display metadata only, never a live review or its
    /// identity. Preserve unread/results and a representative recent
    /// sample instead of spending all 40 slots on the first chat page.
    nonisolated static func offlineCodingEntry(_ entry: SyncEntry) -> SyncEntry {
        guard entry.ref == SyncRef(area: .code, id: "main") else { return entry }
        var safe = entry
        safe.flags.removeAll { [.running, .waiting, .failed].contains($0) }
        safe.subtitle = "Reconnect for current coding activity"
        return safe
    }

    nonisolated static func offlineEntries(_ entries: [SyncEntry]) -> [SyncEntry] {
        let eligible = entries.filter { entry in
            !entry.flags.contains(.waiting) && !entry.ref.isLiveCodingDetail
        }.map(offlineCodingEntry)
        let ordered = eligible.sorted {
            let left = $0.flags.contains(.unread), right = $1.flags.contains(.unread)
            if left != right { return left }
            let lhs = $0.date ?? .distantPast, rhs = $1.date ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            return $0.ref.key < $1.ref.key
        }
        var seen = Set<SyncRef>()
        var selected = Array(ordered.filter { $0.flags.contains(.unread) }.prefix(20))
        seen.formUnion(selected.map(\.ref))
        // Every visible area gets one slot before filling remaining space.
        for area in SyncArea.allCases {
            if let item = ordered.first(where: { $0.ref.area == area && !seen.contains($0.ref) }) {
                selected.append(item); seen.insert(item.ref)
            }
        }
        for item in ordered where selected.count < 40 && seen.insert(item.ref).inserted {
            selected.append(item)
        }
        return selected
    }

    func open(_ ref: SyncRef) async {
        guard connected else { return }
        if codingMonitor && !ref.isCodingMonitorAllowed {
            closeDocument()
            issue = "This pairing is a read-only coding monitor. Use the Mac or pair with a broader scope to open that item."
            return
        }
        navigation += 1
        let epoch = navigation
        focused = ref
        if document?.ref != ref {
            historyPrefix = []; previousCursor = nil
            if let copy = readback.open(ref, at: Date()) {
                documentCachedAt = copy.viewedAt
                document = copy.document
            } else {
                documentCachedAt = nil
                document = nil
            }
        }
        loading = true
        defer { if epoch == navigation { loading = false } }
        await reload(ref, at: epoch)
    }

    private func reload(_ ref: SyncRef, at epoch: Int) async {
        do {
            let previous = document
            // A readback copy deliberately omits grants and cursors.
            // Force a full host projection before rendering live actions.
            let since = documentCachedAt == nil ? previous?.revision : nil
            let response = try await exchange(SyncRequest(operation: .document, ref: ref, since: since))
            guard epoch == navigation, focused == ref else { return }
            if response.unchanged {
                guard documentCachedAt == nil, let previous else { throw SyncProblem.invalid }
                if !codingMonitor && keepRecentViews { readback.remember(previous, at: Date()) }
                return
            }
            guard var update = response.document, update.ref == ref else { throw SyncProblem.invalid }
            if codingMonitor, !Self.monitorDocumentValid(update) { throw SyncProblem.invalid }
            if !codingMonitor && keepRecentViews { readback.remember(update, at: Date()) }
            // Keep already-loaded scrollback only when it still meets the
            // same page of the same conversation. No guessed positions.
            if [.chats, .miniChips, .chip].contains(ref.area), !historyPrefix.isEmpty, let first = update.blocks.first?.id,
               let old = previous?.blocks, let position = old.firstIndex(where: { $0.id == first }) {
                historyPrefix = Array(old[..<position])
                update.blocks = historyPrefix + update.blocks
                update.older = previousCursor
            } else { historyPrefix = []; previousCursor = nil }
            documentCachedAt = nil
            document = update
        } catch {
            guard epoch == navigation else { return }
            if error as? SyncProblem == .missing {
                readback.remove(ref)
                // A host projection disappearing is not user navigation.
                // Preserve the epoch so a successful receipt can still
                // return to its stable destination (e.g. consumed offer).
                focused = nil; document = nil; documentCachedAt = nil
                loading = false; historyPrefix = []; previousCursor = nil
            }
            report(error)
            if !online, focused == ref, let copy = readback.open(ref, at: Date()) {
                // Do not roll a live streamed document backward to an
                // older completed snapshot; keep its last known view.
                if document == nil || documentCachedAt != nil || document?.revision == copy.document.revision {
                    documentCachedAt = copy.viewedAt
                    document = copy.document
                    historyPrefix = []; previousCursor = nil
                }
            }
        }
    }

    func closeDocument() {
        navigation += 1
        focused = nil; document = nil; documentCachedAt = nil; loading = false; historyPrefix = []; previousCursor = nil
    }

    func older() async {
        guard documentCachedAt == nil, let current = document, let cursor = current.older, !loading, !busy else { return }
        let epoch = navigation
        loading = true
        defer { if epoch == navigation { loading = false } }
        do {
            let response = try await exchange(SyncRequest(operation: .document, ref: current.ref, since: current.revision, cursor: cursor))
            guard epoch == navigation, let page = response.document, page.ref == current.ref, page.revision == current.revision,
                  current.revision == document?.revision else { return }
            let known = Set(current.blocks.map(\.id))
            let extra = page.blocks.filter { !known.contains($0.id) }
            guard !extra.isEmpty, page.older != cursor else { throw SyncProblem.invalid }
            historyPrefix = extra + historyPrefix
            previousCursor = page.older
            document?.blocks = extra + current.blocks
            document?.older = page.older
        } catch { if epoch == navigation { report(error) } }
    }

    func search(_ query: String) async {
        searchEpoch += 1
        let epoch = searchEpoch
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = []
        matchesQuery = nil
        guard let result = await searchWorkspace(question), epoch == searchEpoch else { return }
        matches = result
        matchesQuery = question
    }

    /// Independent page-scoped search avoids one screen replacing the
    /// query/results another screen owns. Each caller checks its task/query.
    func searchWorkspace(_ query: String) async -> [SyncEntry]? {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connected, online, Self.validSearch(question) else { return nil }
        do {
            let result = try await exchange(SyncRequest(operation: .search, query: question))
            let hits = result.matches ?? []
            if codingMonitor && !hits.allSatisfy({ $0.ref.isCodingMonitorAllowed && $0.projectID == nil }) {
                throw SyncProblem.invalid
            }
            return hits
        } catch {
            report(error)
            return nil
        }
    }

    /// Preserve the operation ID, target, body and revision reviewed by the
    /// user. Do not reconstruct a command from whichever item is now focused.
    @discardableResult
    func perform(_ command: SyncCommand) async -> Bool {
        guard online, connected else { issue = SyncProblem.offline.localizedDescription; return false }
        guard control, !busy, !loading, !damagedCache, pending == nil else {
            issue = (pending != nil ? SyncProblem.uncertain : SyncProblem.busy).localizedDescription
            return false
        }
        guard (-120...600).contains(Date().timeIntervalSince(command.created)) else {
            issue = SyncProblem.expired.localizedDescription; return false
        }
        guard command.matches(document, catalog: catalog) else {
            issue = SyncProblem.stale.localizedDescription; return false
        }
        if command.action == .edit, let target = command.target, draftConflict(for: target) {
            issue = SyncProblem.stale.localizedDescription; return false
        }
        guard let data = try? SyncCodec.encode(command), data.count + 1024 < SyncCodec.maxRequest else {
            issue = SyncProblem.large.localizedDescription; return false
        }
        busy = true; pending = command; missingReceipts = 0; issue = nil
        pendingResolutionNote = nil; knownNonDispatch = nil; undispatchedStaging = nil
        let session = generation
        defer { if session == generation { busy = false } }
        guard flush() else { rollbackUndispatchedStaging(command); return false }
        do {
            let result = try await exchange(SyncRequest(operation: .perform, command: command))
            guard let ack = result.receipt, ack.id == command.id else { throw SyncProblem.uncertain }
            return await accept(ack)
        } catch {
            guard session == generation else { return false }
            if let proof = error as? SyncVerifiedNonDispatch, proof.commandID == command.id {
                if completePending(command, rejection: proof.problem) { issue = proof.problem.localizedDescription }
            } else {
                // Only an exact authenticated proof or a terminal receipt
                // can clear a pending mutation. Legacy top-level problems
                // do not establish whether the operation already ran.
                report(error)
                if pending?.id == command.id {
                    issue = "The Mac has not provided a terminal receipt for this request. Check its original operation before retrying."
                }
            }
            return false
        }
    }

    func reconcile() async {
        guard !busy, pending != nil else { return }
        let session = generation
        busy = true
        defer { if session == generation { busy = false } }
        await resolvePending()
    }

    private func resolvePending() async {
        guard let command = pending else { return }
        if undispatchedStaging == command.id {
            rollbackUndispatchedStaging(command)
            return
        }
        if let proof = knownNonDispatch, proof.commandID == command.id {
            if completePending(command, rejection: proof.problem) { issue = proof.problem.localizedDescription }
            return
        }
        do {
            let result = try await exchange(SyncRequest(operation: .receipt, receipt: command.id))
            guard let ack = result.receipt, ack.id == command.id else { throw SyncProblem.uncertain }
            _ = await accept(ack)
        } catch {
            if pending?.id == command.id {
                missingReceipts += 1
                report(error)
            }
        }
    }

    func dismissPending(_ id: UUID) {
        guard !busy, pending?.id == id else { return }
        let previous = pending
        let previousMissingReceipts = missingReceipts
        pending = nil; missingReceipts = 0
        if !flush() {
            // The persisted outbox is still authoritative if its update
            // failed. Do not silently unblock a duplicate send.
            pending = previous
            cache.pending = previous
            missingReceipts = previousMissingReceipts
            _ = flush()
        } else {
            pendingResolutionNote = nil; knownNonDispatch = nil; undispatchedStaging = nil
        }
    }

    /// The Mac's terminal acknowledgement and the local sealed outbox update
    /// are separate evidence. Never discard the authoritative pending ID or
    /// an exact prior draft until both are confirmed. A different UTF-8 draft
    /// (even canonically equivalent Unicode) is a distinct local edit.
    private func completePending(_ command: SyncCommand, receipt: SyncReceipt? = nil,
                                 rejection: SyncProblem? = nil) -> Bool {
        guard pending?.id == command.id, (receipt != nil) != (rejection != nil),
              receipt.map({ $0.id == command.id }) ?? true else { return false }
        let originalDraft = command.target.flatMap { cache.drafts[$0.key] }
        if receipt?.problem == nil, receipt != nil, let target = command.target,
           [.send, .edit].contains(command.action),
           cache.drafts[target.key]?.text.utf8.elementsEqual(command.text.utf8) == true {
            objectWillChange.send()
            cache.drafts[target.key] = nil
        }
        pending = nil; missingReceipts = 0
        if flush() {
            pendingResolutionNote = nil; knownNonDispatch = nil; undispatchedStaging = nil
            return true
        }
        // The atomic write or its metadata confirmation may have failed.
        // Keep this exact operation blocked in memory and attempt to restore
        // its original sealed representation, never issue another mutation.
        pending = command; missingReceipts = 3
        if let target = command.target { cache.drafts[target.key] = originalDraft }
        cache.pending = command
        let restored = flush()
        let hostOutcome: String
        if let receipt {
            if let problem = receipt.problem { hostOutcome = "The Mac recorded a terminal result: \(problem.localizedDescription)" }
            else { hostOutcome = "The Mac confirmed the requested action." }
        } else { hostOutcome = "The Mac confirmed this request was not dispatched." }
        pendingResolutionNote = hostOutcome
        if let rejection { knownNonDispatch = SyncVerifiedNonDispatch(commandID: command.id, problem: rejection) }
        issue = restored
            ? "\(hostOutcome) The local outbox could not be resolved; its original sealed state was restored. Reconcile the same receipt or inspect the Mac before clearing this operation. Do not resend."
            : "\(hostOutcome) The local outbox update and rollback could not be confirmed on disk. Its original state remains in memory. Keep this device open, check storage, and retry resolving this same operation or inspect the Mac. Do not resend."
        return false
    }

    /// A failed initial durable staging never starts the transport request.
    /// The disk may nevertheless contain a newly written sealed intent if a
    /// metadata check failed, so confirm the rollback before unblocking it.
    private func rollbackUndispatchedStaging(_ command: SyncCommand) {
        guard pending?.id == command.id else { return }
        pending = nil; missingReceipts = 0; cache.pending = nil
        if flush() {
            pendingResolutionNote = nil; undispatchedStaging = nil
            issue = "The local outbox could not stage this request. Nothing was sent to the Mac."
        } else {
            pending = command; missingReceipts = 3; cache.pending = command
            undispatchedStaging = command.id
            pendingResolutionNote = "Nothing was sent from this attempt. Local staging could not be rolled back on disk."
            issue = "Nothing was sent to the Mac from this attempt, but the local outbox rollback could not be confirmed. Keep this device open and check storage before clearing the retained request."
        }
    }

    private func accept(_ receipt: SyncReceipt) async -> Bool {
        guard let command = pending, command.id == receipt.id else { return false }
        let session = generation, focus = navigation
        if receipt.problem == .uncertain || receipt.problem == .interrupted {
            missingReceipts = 3
            issue = receipt.problem?.localizedDescription
            await refresh()
            return false
        }
        guard receipt.problem == nil || receipt.target == nil else {
            issue = SyncProblem.uncertain.localizedDescription; missingReceipts = 3; return false
        }
        guard completePending(command, receipt: receipt) else { return false }
        await refresh()
        guard generation == session else { return false }
        if let problem = receipt.problem {
            issue = problem.localizedDescription
            return false
        }
        if let target = receipt.target, focus == navigation, document?.ref != target {
            if command.target?.area == .code, command.target?.id.hasPrefix("offer:") == true,
               command.target != target, issue == SyncProblem.missing.localizedDescription {
                // The accepted review intentionally disappears. Do not
                // present a missing-item warning as if the edit failed.
                issue = nil
            }
            await open(target)
        }
        return true
    }
}
