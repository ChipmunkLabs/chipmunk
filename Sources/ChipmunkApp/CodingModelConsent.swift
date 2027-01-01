import Foundation
import CryptoKit
import ChipmunkCore

/// One exact ephemeral local model request. The visible review and dispatch
/// use the same immutable strings. No authorization or raw prompt is stored
/// in this consent's durable history, and approval cannot be restored.
struct CodingPreparedModelRequest {
    enum Purpose: String { case guided, planner, investigation, manualSuggestion, newFileDraft, fileQuestion, batchSuggestion }
    let purpose: Purpose
    let prompt: String
    let instructions: String
    let endpoint: LocalAPIEndpoint
    let model: String
    let effort: String?
    let clientID: UUID
    let generation: LocalGenerationContract
    let rootIdentity: Data
    let session: String?
    let snapshot: UUID

    init(prompt: String, instructions: String, endpoint: LocalAPIEndpoint, model: String,
         rootIdentity: Data, session: String?, snapshot: UUID, purpose: Purpose = .guided, effort: String? = nil, clientID: UUID, generation: LocalGenerationContract = .plainText) {
        self.purpose = purpose; self.prompt = prompt; self.instructions = instructions
        self.endpoint = endpoint; self.model = model; self.effort = effort; self.clientID = clientID; self.rootIdentity = rootIdentity
        self.session = session; self.snapshot = snapshot; self.generation = generation
    }

    var digest: Data {
        var hash = SHA256()
        func append(_ bytes: Data) {
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        append(Data("chipmunk-coding-model-consent-v4".utf8))
        append(Data(purpose.rawValue.utf8))
        append(rootIdentity)
        append(Data(snapshot.uuidString.utf8))
        append(Data([session == nil ? 0 : 1]))
        append(Data((session ?? "").utf8))
        append(Data(endpoint.url.absoluteString.utf8))
        append(Data(clientID.uuidString.utf8))
        append(Data(generation.rawValue.utf8))
        append(Data(generation.reviewDescription.utf8))
        append(Data(model.utf8))
        append(Data([effort == nil ? 0 : 1]))
        append(Data((effort ?? "").utf8))
        append(Data(instructions.utf8))
        append(Data(prompt.utf8))
        return Data(hash.finalize())
    }

    func budget(advertised: Int?) -> ContextBudgetEstimate {
        ContextBudgetEstimate(instructions: instructions, prompt: prompt, selected: [], total: 0, advertisedContext: advertised)
    }

    func matchesRoute(endpoint: LocalAPIEndpoint?, model: String, root: ProjectFolderScope?, session: String?, snapshot: UUID?,
                      effort: String? = nil, clientID: UUID?) -> Bool {
        self.clientID == clientID && self.endpoint == endpoint && self.model.utf8.elementsEqual(model.utf8) &&
        self.effort == effort && self.rootIdentity == root?.identity && self.session == session && self.snapshot == snapshot
    }
}

@MainActor
final class CodingModelConsent {
    static let validity: TimeInterval = 180
    private let digest: Data
    let issuedAt: Date
    private let monotonicDeadline = ContinuousClock.now.advanced(by: .seconds(180))
    let id = UUID()
    private var consumed = false

    init(reviewed request: CodingPreparedModelRequest, now: Date = Date()) {
        digest = request.digest
        issuedAt = now
    }

    func permits(_ request: CodingPreparedModelRequest, now: Date = Date(),
                 monotonicNow: ContinuousClock.Instant = .now) -> Bool {
        !consumed && now >= issuedAt && now.timeIntervalSince(issuedAt) < Self.validity &&
            monotonicNow < monotonicDeadline && digest == request.digest
    }

    /// Consume on every attempt, even if the input or route changed or
    /// expired. A mismatched attempt never leaves a replayable old approval.
    func consume(_ request: CodingPreparedModelRequest, now: Date = Date(),
                 monotonicNow: ContinuousClock.Instant = .now) -> CodingAuthorizedModelRequest? {
        let allowed = permits(request, now: now, monotonicNow: monotonicNow)
        consumed = true
        return allowed ? CodingAuthorizedModelRequest(request: request, expires: issuedAt.addingTimeInterval(Self.validity), monotonicDeadline: monotonicDeadline) : nil
    }
}


/// A consumed approval yields precisely one dispatch capability. Even a
/// copied reference cannot stream twice, nor can a caller swap the strings.
@MainActor
final class CodingAuthorizedModelRequest {
    let request: CodingPreparedModelRequest
    private let expires: Date
    private let monotonicDeadline: ContinuousClock.Instant
    private var dispatched = false
    fileprivate init(request: CodingPreparedModelRequest, expires: Date, monotonicDeadline: ContinuousClock.Instant) {
        self.request = request; self.expires = expires; self.monotonicDeadline = monotonicDeadline
    }

    func stream(client: OMLXClient, now: @MainActor () -> Date = { Date() },
                monotonicNow: @MainActor () -> ContinuousClock.Instant = { .now },
                stillCurrent: @MainActor () async throws -> Void) async throws -> String {
        guard !dispatched else { throw ProjectProblem("This exact model request approval was already used.") }
        dispatched = true
        try Task.checkCancellation()
        guard client.reviewedClientID == request.clientID, client.matchesReviewedEndpoint(request.endpoint) else {
            throw ProjectProblem("The actual model client does not match the reviewed route. Review again.")
        }
        if request.generation != .plainText {
            guard request.purpose == .guided, request.endpoint.isOnDevice,
                  request.model.utf8.elementsEqual(AppleOnDevice.modelID.utf8), request.effort == nil else {
                throw ProjectProblem("This Apple response format requires an approved on-device Guided request.")
            }
        }
        guard now() < expires, monotonicNow() < monotonicDeadline else {
            throw ProjectProblem("The exact model approval expired. Review again.")
        }
        try await stillCurrent()
        try Task.checkCancellation()
        // Async source eligibility is not a lease extension. Do not send
        // even a consumed payload after its original approval deadline.
        guard now() < expires, monotonicNow() < monotonicDeadline else {
            throw ProjectProblem("The exact model approval expired during source validation. Review again.")
        }
        let result = try await WorkspaceReply.stream(client: client, model: request.model,
            instructions: request.instructions,
            messages: [ChatMessage(position: 1, role: .user, content: request.prompt, state: .complete)],
            reasoningEffort: request.effort, generation: request.generation) { _ in }
        try Task.checkCancellation()
        try await stillCurrent()
        return result
    }
}
