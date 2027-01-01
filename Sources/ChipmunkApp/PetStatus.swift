import ChipmunkCore
import Foundation

enum PetStatus: String, CaseIterable {
    case idle = "Idle", resting = "Resting", listening = "Listening", thinking = "Thinking"
    case writing = "Writing", checking = "Checking", delegating = "Handing off", waiting = "Review needed"
    case paused = "Paused", error = "Needs attention", complete = "Complete", disconnected = "Disconnected"

    var priority: Int {
        switch self {
        case .waiting: return 100
        case .error: return 90
        case .listening: return 85
        case .checking, .delegating: return 80
        case .thinking, .writing: return 75
        case .paused: return 60
        case .disconnected: return 55
        case .complete: return 50
        case .idle, .resting: return 0
        }
    }
    var active: Bool { [.thinking, .writing, .listening, .checking, .delegating].contains(self) }
}

struct PetSignal: Equatable {
    var state: PetStatus
    var page: WorkspaceCommand
    var request: UUID?
    init(_ state: PetStatus, _ page: WorkspaceCommand, request: UUID? = nil) {
        self.state = state
        self.page = page
        self.request = request
    }

    /// Only display-safe values cross into the overlay. Never forward a
    /// prompt, model response, file name, project path or connected account.
    @MainActor static func read(_ model: ChatViewModel, now: Date) -> [Self] {
        var signals: [Self] = []
        if let pending = model.projectActions.pending, pending.expires > now {
            signals.append(Self(.waiting, .code, request: pending.id))
        }
        if let proposal = model.scratch.preview { signals.append(Self(.waiting, .scratch, request: proposal.id)) }
        if model.artifacts.proposal != nil { signals.append(Self(.waiting, .artifact)) }
        // A plugin review is just a signal; opening Plugins never approves
        // it, and the exact pending ID is rechecked before navigation.
        if let preview = model.plugins.issuePreview, preview.expires > now {
            signals.append(Self(.waiting, .plugins, request: preview.id))
        }
        if let preview = model.plugins.gmailDraftPreview, preview.expires > now {
            signals.append(Self(.waiting, .plugins, request: preview.id))
        }
        if let preview = model.plugins.expandedPreview, preview.expires > now {
            signals.append(Self(.waiting, .plugins, request: preview.id))
        }
        if let preview = model.plugins.customPlugins.preview, preview.expires > now {
            signals.append(Self(.waiting, .plugins, request: preview.id))
        }
        if model.plugins.issueSending || model.plugins.gmailDraftSending || model.plugins.expandedSending ||
            model.plugins.customPlugins.busy {
            signals.append(Self(.checking, .plugins))
        }
        if model.projectActions.checking != nil || model.projectActions.editing {
            signals.append(Self(.checking, .code))
        } else if model.projectActions.issue != nil || model.projectActions.events.first?.label == "Failed" {
            signals.append(Self(.error, .code))
        }
        if model.scratch.audio.recording { signals.append(Self(.listening, .scratch)) }
        if model.schedule.runs.contains(where: { $0.unread && [.failed, .interrupted].contains($0.state) }) ||
            model.schedule.loadFailed || model.schedule.needsFlush { signals.append(Self(.error, .schedule)) }
        if model.errorNotice != nil { signals.append(Self(.error, .chat)) }
        if model.chip.problem != nil { signals.append(Self(.error, .chip)) }
        if model.isStreaming { signals.append(Self(model.draftReply.isEmpty ? .thinking : .writing, .chat)) }
        if model.isChipStreaming {
            let last = model.chip.messages.last
            signals.append(Self(last?.role == .assistant && last?.content.isEmpty == false ? .writing : .thinking, .chip))
        }
        switch model.workspaceGeneration {
        case .miniChips:
            let team = model.miniChips
            if team.pauseAfterTurn { signals.append(Self(.paused, .team)) }
            else if team.pendingHandoff { signals.append(Self(.delegating, .team)) }
            else { signals.append(Self(team.liveText.isEmpty ? .thinking : .writing, .team)) }
        case .review: signals.append(Self(model.codeReview.feedback.isEmpty ? .checking : .writing, .review))
        case .schedule: signals.append(Self(model.schedule.liveText.isEmpty ? .thinking : .writing, .schedule))
        case .scratch: signals.append(Self(.thinking, .scratch))
        case .artifacts: signals.append(Self(.writing, .artifact))
        case .code: signals.append(Self(.thinking, .code))
        default: break
        }
        if model.codeReview.loading { signals.append(Self(.checking, .review)) }
        if model.macPeer.connected {
            if !model.macPeer.online || now.timeIntervalSince(model.macPeer.receivedAt ?? .distantPast) > 10 {
                signals.append(Self(.disconnected, .mac))
            } else if let edit = model.macPeer.view?.edit, edit.expires > now {
                signals.append(Self(.waiting, .mac))
            } else if model.macPeer.view?.streaming != nil { signals.append(Self(.writing, .mac)) }
        }
        if !model.connection.isConnected && !model.isGenerating && !model.macPeer.online {
            signals.append(Self(.disconnected, .settings))
        }
        return signals
    }
}

/// The desktop samples the current owner state atomically on the main actor.
/// Paired updates arrive as complete snapshots. Never treat lost connectivity
/// or a canceled task as successful completion.
struct PetTimeline {
    private(set) var current = PetSignal(.idle, .chip)
    private(set) var sequence: UInt64 = 0
    private var idleSince: Date?
    private var celebrateUntil: Date?
    private var lastCompletion: UUID?
    private var destination = WorkspaceCommand.chat

    mutating func accept(_ inputs: [PetSignal], sequence: UInt64, complete: (UUID, WorkspaceCommand)?, at now: Date) {
        guard sequence > self.sequence else { return }
        self.sequence = sequence
        if let complete, lastCompletion != complete.0 {
            lastCompletion = complete.0
            destination = complete.1
            celebrateUntil = now.addingTimeInterval(5)
        }
        if let first = inputs.max(by: { $0.state.priority < $1.state.priority }) {
            current = first
            idleSince = nil
            if first.state == .disconnected { celebrateUntil = nil }
        } else if let until = celebrateUntil, until > now {
            current = PetSignal(.complete, destination)
            idleSince = nil
        } else {
            if idleSince == nil { idleSince = now }
            current = PetSignal(now.timeIntervalSince(idleSince ?? now) >= 60 ? .resting : .idle, .chip)
        }
    }

    @MainActor static func latestCompletion(_ model: ChatViewModel) -> (UUID, WorkspaceCommand)? {
        var done: [(Date, UUID, WorkspaceCommand)] = []
        if let reply = model.current?.messages.last, reply.role == .assistant, reply.state == .complete {
            done.append((reply.at, reply.id, .chat))
        }
        if let reply = model.chip.messages.last, reply.role == .assistant, reply.state == .complete {
            done.append((reply.at, reply.id, .chip))
        }
        if let run = model.schedule.runs.first, run.state == .complete, run.unread, let time = run.finished {
            done.append((time, run.id, .schedule))
        }
        if let event = model.projectActions.events.first, ["Finished","Applied"].contains(event.label) {
            done.append((event.time, event.id, .code))
        }
        guard let latest = done.max(by: { $0.0 < $1.0 }), abs(latest.0.timeIntervalSinceNow) < 5 else { return nil }
        return (latest.1, latest.2)
    }
}
