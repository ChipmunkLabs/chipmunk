import ChipmunkCore
import Foundation

/// These reviews live only in the open native agenda panel. The source
/// identifier, account names, raw EventKit objects and access are never
/// carried into the destination draft/task.
struct LocalAgendaDraftPlan: Identifiable, Equatable, Sendable {
    let id = UUID()
    let queryID: UUID
    let origin: CustomMCPResultOrigin
    let scope: CustomMCPScope
    let destination: LocalAgendaDestination
    let range: LocalAgendaRange
    let selected: Set<UUID>
    let originalDraft: String
    let addition: String
    let expires = Date().addingTimeInterval(300)
}

struct LocalAgendaScheduleIntent: Identifiable, Equatable, Sendable {
    let id = UUID()
    let queryID: UUID
    let origin: CustomMCPResultOrigin
    let scope: CustomMCPScope
    let destination: LocalAgendaDestination
    let range: LocalAgendaRange
    let item: LocalAgendaItem
    let start: Date
    let zoneID: String
    let modelID: String
    let endpoint: String
    let includeSummary: Bool
    let title: String
    let prompt: String
    let expires = Date().addingTimeInterval(300)

    /// An exact timed occurrence only. All-day date-only values do not
    /// imply a time, and the existing scheduler uses minute precision.
    static func timing(for item: LocalAgendaItem, zoneID: String, now: Date = Date()) -> Date? {
        guard !item.allDay, let zone = TimeZone(identifier: zoneID), item.start.timeIntervalSinceReferenceDate.isFinite else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let minute = calendar.dateInterval(of: .minute, for: item.start)?.start, minute > now else { return nil }
        return minute
    }

    static func localRoute(endpoint: String, modelID: String) -> Bool {
        !modelID.isEmpty && LocalAPIEndpoint.stored(endpoint)?.url.absoluteString == endpoint
    }

    /// Handoff only: no save or enable. The existing scheduler's reviewed
    /// editor must be finished separately, including its local model selection.
    func unsavedTask() -> ScheduledPrompt {
        var task = ScheduledPrompt(title: title, prompt: prompt, modelID: modelID, endpoint: endpoint,
                                   start: start, zoneID: zoneID, cadence: .once)
        task.paused = true
        return task
    }
}

extension ChatViewModel {
    /// Add exact selected text to the originally captured regular draft.
    /// No model route, chat message, or scheduled task is sent or created here.
    @discardableResult
    func insertLocalAgendaDraft(_ reviewID: UUID, registry: LocalAgendaRegistry,
                                destination: LocalAgendaDestination, range: LocalAgendaRange) throws -> Bool {
        guard !resetting, !isGenerating,
              let scope = CustomMCPScope.current(projects: projects, chatID: current?.id)
        else { throw LocalAgendaIssue.stale }
        let next = try registry.claimDraft(reviewID, origin: .chat(current?.id), scope: scope,
                                          destination: destination, range: range, draft: draftPrompt)
        draftPrompt = next
        requestComposerFocus()
        return true
    }

    /// Supply an unsaved, paused task to the existing editor. No schedule,
    /// EventKit item, notification or model request is created from this call.
    func agendaScheduleDraft(_ reviewID: UUID, registry: LocalAgendaRegistry,
                             destination: LocalAgendaDestination, range: LocalAgendaRange) throws -> ScheduledPrompt {
        guard !resetting, !isGenerating, !changingProvider, !discoveringModels,
              let scope = CustomMCPScope.current(projects: projects, chatID: current?.id),
              let endpoint, models.contains(where: { $0.name == selectedModel })
        else { throw LocalAgendaIssue.stale }
        return try registry.claimScheduleIntent(reviewID, origin: .chat(current?.id), scope: scope,
                                                destination: destination, range: range,
                                                modelID: selectedModel, endpoint: endpoint.url.absoluteString)
    }
}
