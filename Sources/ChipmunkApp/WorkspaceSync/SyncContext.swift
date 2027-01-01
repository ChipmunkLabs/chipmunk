#if os(macOS)
import Foundation
import ChipmunkCore

@MainActor
extension SyncContext {
    private func ref(_ area: SyncArea, _ id: String = "main") -> SyncRef { SyncRef(area: area, id: id) }
    private func flag(_ value: Bool, _ flag: SyncFlag) -> [SyncFlag] { value ? [flag] : [] }
    private var idle: Bool { !model.isGenerating && !model.resetting && !model.changingProvider && !model.branchingChat && !model.projectActions.busy }
    private var editActions: [SyncAction] { writable ? [.openOnMac] : [] }
    private func bounded(_ text: String, limit: Int = 256 * 1024) -> String {
        if text.utf8.count <= limit { return text }
        return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "\n[Excerpt truncated; open on Mac for full text.]"
    }

    func chatEntry(_ summary: SessionSummary) -> SyncEntry {
        let flags = flag(model.current?.id == summary.id, .active)
            + flag(model.history.index.pins.contains(summary.id), .pinned)
            + flag(model.history.index.archived.contains(summary.id), .archived)
            + flag(model.current?.id == summary.id && model.isStreaming, .running)
        return SyncEntry(ref: ref(.chats, summary.id), title: summary.displayTitle, subtitle: summary.model ?? "",
                         projectID: model.projects.project(for: summary.id)?.id.uuidString, flags: flags, date: summary.updatedAt)
    }

    private func liveCodingEntries() -> [SyncEntry] {
        guard supportsLiveCodingShares else { return [] }
        var entries = codingReceipts().map(\.entry)
        if let report = host.sharedReport(for: peer) { entries.append(report.entry) }
        if let snapshot = diagnosticSnapshot() { entries.append(snapshot.entry) }
        if supportsGuidedCodingProgress, let progress = host.sharedGuided(for: peer) { entries.append(progress.entry) }
        if supportsSourceExcerpts, let excerpt = host.sharedSource(for: peer) { entries.append(excerpt.entry) }
        if let gitSnapshot, let status = host.gitStatusStillDisclosed(gitSnapshot, to: peer) { entries.append(status.entry) }
        return entries
    }

    /// Deliberately early projection: do not collect conversations, project
    /// metadata, model names, artifacts, active raw review or plugin records
    /// for a monitor and then filter the result.
    private func monitorCatalog() throws -> SyncCatalog {
        var entries = [SyncEntry(ref: ref(.code), title: "Code", subtitle: "Coding monitor · read only",
            flags: flag(model.projectActions.checking != nil || model.projectActions.editing, .running))]
        entries += liveCodingEntries()
        var result = SyncCatalog(entries: entries, status: "Coding monitor · live read only", peerScope: .codingMonitor)
        result.revision = try SyncCodec.fingerprint(result)
        return result
    }

    func catalog() throws -> SyncCatalog {
        if peer.isCodingMonitor { return try monitorCatalog() }
        var entries = model.sessions.map(chatEntry)
        for project in model.projects.folders {
            entries.append(SyncEntry(ref: ref(.projects, project.id.uuidString), title: project.name,
                            subtitle: "Project", flags: flag(project.localOnly == true, .localOnly)))
        }
        for item in model.artifacts.items {
            entries.append(SyncEntry(ref: ref(.artifacts, item.id.uuidString), title: item.displayTitle,
                          subtitle: item.kind.rawValue, projectID: item.projectID?.uuidString,
                          flags: flag(item.pinned, .pinned), date: item.modified))
        }
        entries += [
            SyncEntry(ref: ref(.chip), title: "Chip", subtitle: model.chip.mode.rawValue, flags: flag(model.isChipStreaming, .running)),
            SyncEntry(ref: ref(.code), title: "Code", subtitle: "Local review and approved project actions",
                      flags: flag(model.projectActions.checking != nil || model.projectActions.editing, .running)),
            SyncEntry(ref: ref(.reviews), title: model.codeReview.title.isEmpty ? "Code Review" : model.codeReview.title,
                      subtitle: "Active review", flags: flag(model.codeReview.loading || model.workspaceGeneration == .review, .running)),
            SyncEntry(ref: ref(.scratchpad), title: "Scratchpad", subtitle: "Mac's scratch document"),
            SyncEntry(ref: ref(.settings), title: "Settings", subtitle: "Local model status; manage access on Mac"),
            SyncEntry(ref: ref(.miniChips, MiniChipArchive.teamID.uuidString), title: "Team", subtitle: "MiniChips",
                      flags: flag(model.miniChips.workingRoom == MiniChipArchive.teamID, .running))
        ]
        for member in model.miniChips.members {
            entries.append(SyncEntry(ref: ref(.miniChips, member.id.uuidString), title: member.name,
                                     subtitle: member.role, flags: flag(!member.active, .paused) + flag(model.miniChips.workingRoom == member.id, .running)))
        }
        for job in model.schedule.tasks {
            entries.append(SyncEntry(ref: ref(.schedules, job.id.uuidString), title: job.title, subtitle: job.summary,
                                     flags: flag(job.paused, .paused) + flag(model.schedule.active?.taskID == job.id, .running), date: job.nextFire))
        }
        for run in model.schedule.runs {
            entries.append(SyncEntry(ref: ref(.inbox, run.id.uuidString), title: run.title, subtitle: run.state.rawValue,
                                     flags: flag(run.unread, .unread) + flag(run.state == .running, .running)
                                    + flag([.failed, .interrupted].contains(run.state), .failed), date: run.finished ?? run.started))
        }
        // Bounded, redacted request identities. These entries are read-only
        // observations; they do not share commands, output, paths or grants.
        entries += liveCodingEntries()
        // Only the controller explicitly offered this edit sees its
        // review entry. A newly issued offer has a new identity, so a
        // stale Inbox row can never silently open a different approval.
        if let offer = currentEditOffer() {
            entries.append(SyncEntry(ref: ref(.code, "offer:" + offer.id.uuidString), title: "Review shared code edit",
                                     subtitle: "Your Mac requested a decision", flags: [.waiting],
                                     date: model.projectActions.pending?.expires))
        }
        for plugin in WorkspacePlugin.allCases {
            entries.append(SyncEntry(ref: ref(.plugins, plugin.id), title: plugin.name,
                subtitle: model.plugins.enabled.contains(plugin) ? "Connected" : "Unavailable or paused",
                flags: flag(model.plugins.enabled.contains(plugin), .connected) + flag(model.plugins.paused.contains(plugin), .paused)))
        }
        var actions: [SyncAction] = []
        if writable && idle { actions = [.newChat, .newProject, .newArtifact]; if ready { actions.append(.newSchedule) } }
        var result = SyncCatalog(entries: entries, models: model.models.map { SyncOption(id: $0.name, title: $0.name) },
                                 selectedModel: model.selectedModel, status: model.canUseEndpoint ? "Local model available" : "Mac model unavailable", actions: actions)
        result.revision = try SyncCodec.fingerprint(result)
        return result
    }

    private func codingReceipts() -> [SyncCodingReceipt] {
        Self.projectCodingActivity(model.projectActions.events,
                                   pending: model.projectActions.pending?.id,
                                   checking: model.projectActions.checking?.id)
            .map { $0.forPeer(evidenceV2: supportsCodingEvidenceV2) }
    }

    private func diagnosticSnapshot() -> SyncCodingDiagnostics? {
        // Withhold the whole exact owner-approved snapshot if the client
        // cannot decode its typed runner. Do not alter reviewed row evidence.
        guard supportsLiveCodingDiagnostics, let snapshot = host.sharedDiagnostics(for: peer),
              snapshot.evidence.supported(evidenceV2: supportsCodingEvidenceV2) else { return nil }
        return snapshot
    }

    /// Project persisted events into safe typed receipts. Every raw detail
    /// string (including old commands that may contain absolute paths and
    /// task output) is deliberately ignored. The active IDs are host-owned,
    /// not supplied in a link request. A retained Started event alone never
    /// claims a running process after an interruption or archival truncation.
    static func projectCodingActivity(_ events: [ProjectActions.Event], pending: UUID?, checking: UUID?) -> [SyncCodingReceipt] {
        guard events.count <= 200, Set(events.map(\.id)).count == events.count else { return [] }
        var order: [UUID] = []
        var grouped: [UUID: [ProjectActions.Event]] = [:]
        for event in events {
            if grouped[event.requestID] == nil { order.append(event.requestID) }
            grouped[event.requestID, default: []].append(event)
        }
        func kind(_ label: String) -> SyncCodingReceipt.Event.Kind {
            switch label {
            case "Review requested": return .reviewRequested
            case "Shared for review": return .sharedForReview
            case "Started": return .started
            case "Applied": return .applied
            case "Read files": return .sourceRead
            case "Declined": return .declined
            case "Expired": return .expired
            case "Interrupted": return .interrupted
            case "Stopped": return .stopped
            case "Failed": return .failed
            case "Needs attention": return .needsInspection
            case "Finished": return .finished
            case "Recovery reviewed": return .recoveryReviewed
            default: return .other
            }
        }
        return order.prefix(60).compactMap { id in
            guard let retained = grouped[id], let newest = retained.first else { return nil }
            let newestKind = kind(newest.label)
            var check: SyncCodingCheckEvidence?
            var state: SyncCodingReceipt.State
            if let evidence = newest.checkEvidence, evidence.valid {
                let derived = SyncCodingReceipt.checkState(evidence)
                let requiredKind: SyncCodingReceipt.Event.Kind = evidence.actualExit != 0 ? .failed :
                    (evidence.observation == .noTests || evidence.reviewedSourceChanged == true) ? .needsInspection : .finished
                if newestKind == requiredKind { check = evidence; state = derived }
                else { state = .unknown }
            } else {
                switch newestKind {
                case .reviewRequested, .sharedForReview: state = pending == id ? .awaitingMacReview : .unknown
                case .started: state = checking == id ? .running : .unknown
                case .applied: state = .applied
                case .sourceRead: state = .sourceRead
                case .declined: state = .declined
                case .expired: state = .expired
                case .interrupted: state = .interrupted
                case .stopped: state = .stopped
                case .failed: state = .failed
                case .needsInspection: state = .needsInspection
                case .finished: state = .finishedUnknown
                case .recoveryReviewed: state = .recoveryReviewed
                case .other: state = .unknown
                }
            }
            let history = retained.prefix(32).reversed().map { event in
                SyncCodingReceipt.Event(id: event.id, date: event.time, kind: kind(event.label))
            }
            return SyncCodingReceipt(requestID: id, state: state, latest: newest.time, check: check, events: history)
        }
    }

    private func currentEditOffer() -> WorkspaceHost.Offer? {
        guard writable, let offer = host.offer, offer.device == peer.id,
              let request = model.projectActions.pending, request.id == offer.request,
              request.expires > Date(), request.session == model.current?.id,
              request.root == model.coding.root, case .edit = request.action else { return nil }
        return offer
    }

    private func message(_ m: ChatMessage) -> SyncBlock {
        SyncBlock(id: m.id.uuidString, kind: m.role == .user ? .user : .assistant,
                  text: bounded(m.content), detail: m.state == .complete ? "" : m.state.rawValue,
                  date: m.at, flags: flag(m.state != .complete || m.content.utf8.count > 256 * 1024, .partial))
    }

    func document(_ target: SyncRef, cursor: String? = nil) async throws -> SyncDocument {
        guard !peer.isCodingMonitor || target.isCodingMonitorAllowed else { throw SyncProblem.denied }
        guard let entry = try catalog().entries.first(where: { $0.ref == target }) else { throw SyncProblem.missing }
        var d = SyncDocument(entry: entry, actions: editActions)
        let id = UUID(uuidString: target.id)
        switch target.area {
        case .chats:
            let session = try await model.conversation(id: target.id)
            d.modelID = model.current?.id == session.id ? model.selectedModel : session.model
            d.blocks = session.messages.map(message)
            if model.current?.id == session.id && model.isStreaming {
                d.blocks.append(SyncBlock(id: "live", kind: .assistant, text: bounded(model.draftReply), flags: [.running, .partial]))
            }
            if writable {
                if idle {
                    d.actions += [.rename, .move, .selectModel]
                    d.actions.append(model.history.index.pins.contains(session.id) ? .unpin : .pin)
                    d.actions.append(model.history.index.archived.contains(session.id) ? .unarchive : .archive)
                    if ready { d.actions.append(.send) }
                }
                if model.current?.id == session.id && model.linkedGenerationOwned(by: peer.id) { d.actions.append(.stop) }
            }
        case .projects:
            guard let project = model.projects.folders.first(where: { $0.id == id }) else { throw SyncProblem.missing }
            d.blocks = try catalog().entries.filter { $0.projectID == project.id.uuidString }.map {
                SyncBlock(id: $0.id, kind: .link, title: $0.title, detail: $0.subtitle, link: $0.ref)
            }
            if writable && idle { d.actions.append(.rename) }
        case .artifacts:
            guard let item = model.artifacts.items.first(where: { $0.id == id }) else { throw SyncProblem.missing }
            d.blocks = [SyncBlock(id: "body", kind: .body, text: item.body)]
            d.blocks += item.revisions.reversed().map { SyncBlock(id: $0.id.uuidString, kind: .version, title: $0.label, text: bounded($0.body, limit: 32 * 1024), date: $0.created, flags: flag($0.body.utf8.count > 32 * 1024, .partial)) }
            d.blocks += (item.sources ?? []).map {
                SyncBlock(id: $0.id.uuidString, kind: .source, title: $0.title, text: bounded($0.text),
                          flags: flag($0.text.utf8.count > 256 * 1024, .partial))
            }
            if writable && idle && !model.artifacts.unsaved && !model.artifacts.loadFailed && model.artifacts.proposal == nil && model.artifacts.revising == nil {
                d.actions += [.edit, .rename, item.pinned ? .unpin : .pin]
                if item.revisions.contains(where: { $0.body.utf8.count <= 32 * 1024 }) { d.actions.append(.restoreVersion) }
            }
        case .chip:
            d.blocks = model.chip.messages.map(message)
            d.modelID = model.chip.modelID
            d.modes = ChipConversation.Mode.allCases.map { SyncOption(id: $0.rawValue, title: $0.rawValue) }
            d.modeID = model.chip.mode.rawValue
            if writable && idle { d.actions += [.selectModel, .selectMode]; if ready { d.actions.append(.send) } }
        case .miniChips:
            guard let id else { throw SyncProblem.missing }
            d.blocks = (model.miniChips.archive.rooms[id] ?? []).flatMap { assignment in
                [SyncBlock(id: assignment.id.uuidString, kind: .user, text: bounded(assignment.prompt), date: assignment.created,
                           flags: flag(assignment.prompt.utf8.count > 256 * 1024, .partial))] +
                assignment.turns.map { turn in
                    SyncBlock(id: turn.id.uuidString, kind: .assistant, title: turn.name, text: bounded(turn.text),
                              detail: turn.state.rawValue, flags: flag(turn.state != .complete || turn.text.utf8.count > 256 * 1024, .partial))
                }
            }
            if writable && idle && ready && model.miniChips.workingRoom == nil { d.actions.append(.send) }
        case .schedules:
            guard let job = model.schedule.tasks.first(where: { $0.id == id }) else { throw SyncProblem.missing }
            d.blocks = [SyncBlock(id: "prompt", kind: .text, title: "Prompt", text: job.prompt),
                        SyncBlock(id: "status", kind: .status, title: "Schedule", text: job.summary, detail: job.modelID, date: job.nextFire)]
            d.modelID = job.modelID
            if writable && idle && !model.schedule.needsFlush {
                if job.nextFire != nil { d.actions.append(job.paused ? .resume : .pause) }
                if !job.paused && model.schedule.unavailable(job, model: model) == nil { d.actions.append(.runNow) }
            }
        case .inbox:
            guard let run = model.schedule.runs.first(where: { $0.id == id }) else { throw SyncProblem.missing }
            d.blocks = [
                SyncBlock(id: "prompt", kind: .user, text: run.prompt),
                SyncBlock(id: "result", kind: .output, title: run.state.rawValue, text: bounded(run.output),
                          detail: run.problem ?? "", flags: flag(run.state != .complete || run.output.utf8.count > 256 * 1024, .partial))
            ]
            if writable && run.unread { d.actions.append(.markRead) }
        case .plugins:
            guard let plugin = WorkspacePlugin(rawValue: target.id) else { throw SyncProblem.missing }
            d.blocks = [SyncBlock(id: "summary", kind: .status, title: plugin.name, text: plugin.summary)]
            // A paired device may pause a plugin, never establish or widen its grants.
            if writable && model.plugins.enabled.contains(plugin) { d.actions.append(.disable) }
        case .scratchpad:
            d.blocks = [SyncBlock(id: "body", kind: .body, text: bounded(model.scratch.document), flags: flag(model.scratch.document.utf8.count > 256 * 1024, .partial))]
            // Edits require the local window/selection grant; phone only views.
        case .reviews:
            let review = model.codeReview
            if let patch = review.patch {
                d.blocks.append(SyncBlock(id: patch.id.uuidString, kind: .diff, text: bounded(patch.text),
                                          flags: flag(patch.text.utf8.count > 256 * 1024, .partial)))
            }
            if !review.feedback.isEmpty { d.blocks.append(SyncBlock(id: "feedback", kind: .output, title: "Review", text: bounded(review.feedback))) }
        case .settings:
            d.blocks = [SyncBlock(id: "model", kind: .status, title: "Local model", text: model.selectedModel.isEmpty ? "Unavailable" : model.selectedModel)]
        case .code:
            if target.id.hasPrefix("git:") {
                guard let gitSnapshot, let status = host.gitStatusStillDisclosed(gitSnapshot, to: peer), status.ref == target else { throw SyncProblem.missing }
                d.actions = []; d.gitStatus = status; d.blocks = status.blocks
            } else if target.id.hasPrefix("source:") {
                guard supportsSourceExcerpts, let excerpt = host.sharedSource(for: peer), excerpt.ref == target else { throw SyncProblem.missing }
                d.actions = []; d.sourceExcerpt = excerpt; d.blocks = excerpt.blocks
            } else if target.id.hasPrefix("guided:") {
                guard supportsGuidedCodingProgress, let progress = host.sharedGuided(for: peer), progress.ref == target else { throw SyncProblem.missing }
                d.actions = []; d.guidedProgress = progress; d.blocks = progress.blocks
            } else if target.id.hasPrefix("diagnostics:") {
                guard let snapshot = diagnosticSnapshot(), snapshot.ref == target else { throw SyncProblem.missing }
                d.actions = []; d.codingDiagnostics = snapshot; d.blocks = snapshot.blocks
            } else if target.id.hasPrefix("report:") {
                guard let report = host.sharedReport(for: peer), report.ref == target else { throw SyncProblem.missing }
                d.actions = []; d.codingReport = report; d.blocks = report.blocks
            } else if target.id.hasPrefix("activity:") {
                guard let receipt = codingReceipts().first(where: { $0.ref == target }) else { throw SyncProblem.missing }
                d.actions = []
                d.codingReceipt = receipt
                d.blocks = receipt.blocks
            } else if target.id == "main" && supportsLiveCodingShares {
                let recent = codingReceipts().prefix(30)
                d.blocks = [SyncBlock(id: "activity-intro", kind: .status,
                    title: "Recent coding activity",
                    text: peer.isCodingMonitor ? "Follow recorded coding activity only. This monitor cannot edit, approve or run a check." : "Follow recorded requests and actual process evidence. Code changes and checks still require exact Mac approval.")]
                d.blocks += recent.map { receipt in
                    SyncBlock(id: receipt.ref.key, kind: .link, title: receipt.entry.title,
                              detail: receipt.entry.subtitle, date: receipt.latest,
                              link: receipt.ref, flags: receipt.entry.flags)
                }
            } else if target.id == "main" {
                // Legacy protocol-v1 clients do not know how to withhold
                // live-only receipts or reports on loss of authorization.
                // Retain generic event labels, never new link identities or
                // shared report data for a client that did not opt in.
                d.blocks = codingReceipts().prefix(30).flatMap { receipt in
                    receipt.events.suffix(2).map {
                        SyncBlock(id: $0.id.uuidString, kind: .event, title: $0.kind.title, date: $0.date)
                    }
                }
            } else {
                // Explicitly offered edit is its own review; unrelated history
                // may not be mistaken for part of the granted patch.
                d.actions = []
            }
            if let offered = currentEditOffer(),
               target.id == "main" || target.id == "offer:" + offered.id.uuidString,
               let request = model.projectActions.pending, case .edit(let edit) = request.action {
                d.blocks.append(SyncBlock(id: offered.id.uuidString, kind: .approval, title: "Review this exact edit on the Mac", date: request.expires))
                d.blocks.append(SyncBlock(id: "patch", kind: .diff, text: edit.patch.text))
                if writable { d.actions += [.approve, .decline] }
            }
        }
        // Hash the complete projection, not the page, so stale commands fail.
        d.revision = try SyncCodec.fingerprint(d)
        if cursor != nil && ![.chats, .miniChips, .chip].contains(target.area) { throw SyncProblem.invalid }
        if [.chats, .miniChips, .chip].contains(target.area) {
            let end: Int
            if let cursor { guard let index = Int(cursor), index > 0, index <= d.blocks.count else { throw SyncProblem.stale }; end = index }
            else { end = d.blocks.count }
            var start = end
            var bytes = 0
            while start > 0 && end - start < 80 {
                let size = d.blocks[start - 1].text.utf8.count
                if bytes + size > 800 * 1024 && start != end { break }
                bytes += size; start -= 1
            }
            d.blocks = Array(d.blocks[start..<end])
            d.older = start > 0 ? String(start) : nil
        }
        return d
    }

    func apply(_ c: SyncCommand, authorized: @MainActor () -> Bool) async throws -> SyncRef? {
        guard !model.branchingChat else { throw SyncProblem.busy }
        guard writable, authorized() else { throw SyncProblem.denied }
        let id = c.target.flatMap { UUID(uuidString: $0.id) }
        switch c.action {
        case .newChat:
            guard idle else { throw SyncProblem.busy }
            let createdID = try await model.createSessionReturningID(in: try checkProject(c.projectID), authorized: authorized)
            return ref(.chats, createdID)
        case .newProject:
            guard idle, let id = model.projects.create(c.title) else { throw SyncProblem.invalid }
            return ref(.projects, id.uuidString)
        case .newArtifact:
            guard idle, let id = model.artifacts.create(title: c.title, body: c.text, projectID: try checkProject(c.projectID)),
                  !model.artifacts.unsaved else { throw SyncProblem.unsaved }
            return ref(.artifacts, id.uuidString)
        case .newSchedule:
            guard idle, let date = c.date, date > Date(), let selected = model.endpoint else { throw SyncProblem.invalid }
            let name = try checkModel(c.modelID)
            guard let opt = c.option, let cadence = ScheduledPrompt.Cadence.allCases.first(where: { $0.rawValue.lowercased() == opt.lowercased() }) else { throw SyncProblem.invalid }
            let job = ScheduledPrompt(title: c.title, prompt: c.text, modelID: name, endpoint: selected.url.absoluteString, start: date, cadence: cadence)
            guard model.schedule.save(job) else { throw SyncProblem.unsaved }
            return ref(.schedules, job.id.uuidString)
        default: break
        }
        guard let target = c.target else { throw SyncProblem.invalid }
        switch target.area {
        case .chats:
            let session = try await model.conversation(id: target.id)
            guard authorized() else { throw SyncProblem.denied }
            // Revalidate after a suspending read, before mutating or opening a chat.
            guard try await document(target).revision == c.revision, authorized() else { throw SyncProblem.stale }
            switch c.action {
            case .send, .selectModel:
                guard idle else { throw SyncProblem.busy }
                let selected = try checkModel(c.action == .selectModel ? c.option : c.modelID ?? (model.current?.id == session.id ? model.selectedModel : session.model))
                if model.current?.id != session.id { await model.openSession(id: session.id) }
                guard authorized(), model.current?.id == session.id, model.current?.nextEvent == session.nextEvent, idle else { throw SyncProblem.stale }
                model.selectedModel = selected
                if c.action == .send { try await model.acceptLinkedPrompt(c.text, change: c.id, session: session, device: peer.id, model: selected) }
            case .stop:
                guard model.current?.id == session.id, model.linkedGenerationOwned(by: peer.id) else { throw SyncProblem.stale }
                model.stopLinkedGeneration(from: peer.id)
            case .rename: try await model.renameLinkedSession(session, title: c.title, authorized: authorized)
            case .move: model.projects.move(session.id, to: try checkProject(c.projectID))
            case .pin, .unpin: model.history.pin(session.id); guard model.history.issue == nil else { throw SyncProblem.unsaved }
            case .archive, .unarchive: model.history.archive(session.id); guard model.history.issue == nil else { throw SyncProblem.unsaved }
            default: throw SyncProblem.denied
            }
        case .projects:
            guard c.action == .rename, let id, model.projects.canName(c.title, excluding: id) else { throw SyncProblem.invalid }
            model.projects.rename(id, to: c.title)
        case .artifacts:
            guard let item = model.artifacts.items.first(where: { $0.id == id }) else { throw SyncProblem.missing }
            switch c.action {
            case .edit: try model.artifacts.acceptLinkedEdit(item, body: c.text, change: c.id)
            case .rename: model.artifacts.edit(item.id, title: c.title); model.artifacts.flush()
            case .pin, .unpin: model.artifacts.pin(item.id)
            case .restoreVersion:
                guard let option = c.option, let revision = UUID(uuidString: option), item.revisions.contains(where: { $0.id == revision && $0.body.utf8.count <= 32 * 1024 }) else { throw SyncProblem.invalid }
                model.artifacts.restore(item.id, revision: revision)
            default: throw SyncProblem.denied
            }
            guard !model.artifacts.unsaved else { throw SyncProblem.unsaved }
        case .chip:
            switch c.action {
            case .selectMode:
                guard let value = c.option.flatMap(ChipConversation.Mode.init(rawValue:)) else { throw SyncProblem.invalid }
                model.chip.mode = value
            case .selectModel: model.chip.modelID = try checkModel(c.option)
            case .send:
                guard idle, model.chip.draft.isEmpty else { throw SyncProblem.busy }
                model.chip.modelID = try checkModel(model.chip.modelID.isEmpty ? nil : model.chip.modelID)
                guard model.canSendToChip else { throw SyncProblem.busy }
                model.chip.draft = c.text
                model.sendToChip(linkedDevice: peer.id)
                guard model.isChipStreaming else { throw SyncProblem.unsaved }
            default: throw SyncProblem.denied
            }
        case .miniChips:
            guard c.action == .send, let id, model.miniChips.workingRoom == nil else { throw SyncProblem.busy }
            model.miniChips.select(id)
            guard model.miniChips.roomID == id, model.miniChips.draft.isEmpty else { throw SyncProblem.busy }
            model.miniChips.draft = c.text
            try model.miniChips.send(using: model, requestID: c.id)
            model.recordLinkedTeamStart(peer.id)
        case .schedules:
            guard let id else { throw SyncProblem.missing }
            switch c.action {
            case .pause, .resume: model.schedule.togglePause(id); guard !model.schedule.needsFlush, model.schedule.issue == nil else { throw SyncProblem.unsaved }
            case .runNow: guard model.schedule.run(id, using: model) else { throw SyncProblem.busy }
            default: throw SyncProblem.denied
            }
        case .inbox:
            guard c.action == .markRead, let id else { throw SyncProblem.denied }
            model.schedule.markRead(id)
            guard !model.schedule.needsFlush else { throw SyncProblem.unsaved }
        case .plugins:
            guard c.action == .disable, let plugin = WorkspacePlugin(rawValue: target.id) else { throw SyncProblem.denied }
            model.plugins.setPaused(true, for: plugin)
        case .code:
            guard let offer = currentEditOffer(),
                  target.id == "main" || target.id == "offer:" + offer.id.uuidString,
                  let request = model.projectActions.pending else { throw SyncProblem.stale }
            if c.action == .approve {
                let applied = await model.projectActions.approve(request.id, model: model, paired: true, stillAuthorized: {
                    authorized() && writable && host.transport.isAuthorized(peer) &&
                    currentEditOffer()?.id == offer.id && currentEditOffer()?.request == request.id
                })
                guard applied else {
                    guard authorized(), writable, host.transport.isAuthorized(peer) else { throw SyncProblem.denied }
                    guard host.offer?.id == offer.id, host.offer?.request == request.id else { throw SyncProblem.stale }
                    // A failed apply may have consumed pending after a real
                    // attempted write; do not misreport that uncertainty as
                    // a harmless old revision simply because pending is nil.
                    throw SyncProblem.uncertain
                }
            } else if c.action == .decline { model.projectActions.discard(paired: true) }
            else { throw SyncProblem.denied }
            // Never withdraw a different owner offer made after this exact
            // asynchronous decision. The ledger still records this outcome.
            if host.offer?.id == offer.id { host.withdraw() }
            // The ephemeral review no longer exists after the decision.
            // Navigate the successful receipt to the stable Code history.
            return ref(.code)
        default: throw SyncProblem.denied
        }
        return target
    }
}

#endif
