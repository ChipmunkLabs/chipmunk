import SwiftUI

/// A local-only chat draft from the redacted receipt contract, never a model
/// call, command, report/source snapshot, remote grant or operation ID.
struct CompanionCodingFollowUpOrigin: Identifiable, Equatable {
    let id = UUID()
    let ref: SyncRef
    let revision: String
    let receipt: SyncCodingReceipt

    static func capture(document: SyncDocument?, online: Bool, control: Bool) -> Self? {
        guard online, control, let doc = document, doc.ref.area == .code,
              doc.ref.id.hasPrefix("activity:"), !doc.revision.isEmpty,
              doc.actions.isEmpty, let receipt = doc.codingReceipt, receipt.ref == doc.ref,
              ![.awaitingMacReview, .running].contains(receipt.displayState),
              doc.codingReport == nil, doc.codingDiagnostics == nil, doc.guidedProgress == nil,
              doc.sourceExcerpt == nil, doc.gitStatus == nil else { return nil }
        return Self(ref: doc.ref, revision: doc.revision, receipt: receipt)
    }

    func available(document: SyncDocument?, online: Bool, control: Bool) -> Bool {
        guard let fresh = Self.capture(document: document, online: online, control: control) else { return false }
        return fresh.ref == ref && fresh.revision == revision && fresh.receipt == receipt
    }

    var redactedSummary: String {
        var rows = ["Historical coding receipt from my Mac (redacted):",
                    "Status: " + receipt.displayState.title]
        if let check = receipt.check, check.valid, SyncCodingReceipt.checkState(check) == receipt.displayState {
            rows.append("Runner: " + check.runner.rawValue)
            rows.append("Actual process exit: \(check.actualExit)")
            rows.append("Evidence: " + check.explanation)
        }
        rows.append("This is one recorded outcome, not a claim that the entire task or project passed.")
        return rows.joined(separator: "\n")
    }

    var suggestedQuestion: String {
        switch receipt.displayState {
        case .failed, .needsInspection, .interrupted, .stopped:
            return "Investigate this recorded outcome and propose the safest next step. Ask before running another check or applying changes."
        case .noTests, .checkUnconfirmed, .finishedUnknown, .unknown:
            return "Explain what evidence is missing and suggest a verification step. Do not treat this outcome as a confirmed pass."
        default:
            return "Summarize what this receipt establishes and what should still be verified before the next change."
        }
    }
}

/// Capture both the exact existing local draft and the exact new text before
/// offering the user an append button. Never replace an existing draft, and
/// never persist the expiring receipt reference or revision with the text.
struct CompanionCodingFollowUpReview: Identifiable, Equatable {
    let id = UUID()
    let origin: CompanionCodingFollowUpOrigin
    let target: SyncRef
    let targetTitle: String
    let targetProjectID: String?
    let previousDraft: String
    let proposed: String
    let combined: String
    var appends: Bool { !previousDraft.isEmpty }

    static func prepare(_ origin: CompanionCodingFollowUpOrigin, target: SyncEntry,
                        question: String, existingDraft: String) -> Self? {
        guard target.ref.area == .chats, !target.flags.contains(.archived),
              !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !question.utf8.contains(0), question.utf8.count <= SyncAction.send.textByteLimit,
              existingDraft.utf8.count <= SyncAction.send.textByteLimit, !existingDraft.utf8.contains(0) else { return nil }
        let proposed = origin.redactedSummary + "\n\nFollow-up request:\n" + question
        let merged = existingDraft.isEmpty ? proposed : existingDraft + "\n\n" + proposed
        guard merged.utf8.count <= SyncAction.send.textByteLimit else { return nil }
        return Self(origin: origin, target: target.ref, targetTitle: target.title, targetProjectID: target.projectID,
                    previousDraft: existingDraft, proposed: proposed, combined: merged)
    }

    func matches(document: SyncDocument?, catalog: SyncCatalog, currentDraft: String,
                 online: Bool, control: Bool, pending: Bool) -> Bool {
        guard !pending, origin.available(document: document, online: online, control: control),
              currentDraft.utf8.elementsEqual(previousDraft.utf8),
              let current = catalog.entries.first(where: { $0.ref == target }),
              current.ref.area == .chats, !current.flags.contains(.archived),
              current.title.utf8.elementsEqual(targetTitle.utf8), current.projectID == targetProjectID else { return false }
        return true
    }
}

extension WorkspaceClient {
    /// The actual local apply seam is shared by the sheet and native fixture.
    /// No SyncCommand, remote request or send is constructed here.
    @discardableResult
    func applyCodingFollowUp(_ review: CompanionCodingFollowUpReview) -> Bool {
        guard connected, canAct, !codingMonitor, documentCachedAt == nil,
              review.matches(document: document, catalog: catalog,
                             currentDraft: draft(for: review.target), online: online,
                             control: control, pending: pending != nil) else { return false }
        return commitReviewedCodingFollowUp(review.combined, previous: review.previousDraft, for: review.target)
    }
}

struct CompanionCodingFollowUpSheet: View {
    let origin: CompanionCodingFollowUpOrigin
    @EnvironmentObject private var client: WorkspaceClient
    @EnvironmentObject private var navigation: CompanionNavigation
    @Environment(\.dismiss) private var dismiss
    @State private var targetID: String?
    @State private var chatQuery = ""
    @State private var question = ""
    @State private var review: CompanionCodingFollowUpReview?
    @State private var issue: String?

    private var options: [SyncEntry] {
        client.catalog.entries(in: .chats).filter { !$0.flags.contains(.archived) }
            .sorted {
                let left = $0.date ?? .distantPast, right = $1.date ?? .distantPast
                if $0.flags.contains(.pinned) != $1.flags.contains(.pinned) { return $0.flags.contains(.pinned) }
                return left == right ? $0.ref.key < $1.ref.key : left > right
            }
    }
    private var target: SyncEntry? { options.first { $0.ref.id == targetID } }
    private var allMatching: [SyncEntry] {
        let term = chatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.utf8.count <= 256 else { return [] }
        if term.isEmpty { return options }
        let projects = Dictionary(uniqueKeysWithValues: client.catalog.entries(in: .projects).map { ($0.ref.id, $0.title) })
        return options.filter { entry in
            entry.title.localizedCaseInsensitiveContains(term) ||
            entry.projectID.flatMap { projects[$0] }?.localizedCaseInsensitiveContains(term) == true
        }
    }
    private var matchingOptions: [SyncEntry] {
        var filtered = Array(allMatching.prefix(100))
        if let target, !filtered.contains(where: { $0.ref == target.ref }) { filtered.insert(target, at: 0) }
        return filtered
    }
    private var current: Bool {
        client.connected && client.canAct && !client.codingMonitor && client.documentCachedAt == nil &&
            origin.available(document: client.document, online: client.online, control: client.control)
    }
    private func label(_ entry: SyncEntry) -> String {
        let project = client.catalog.entries(in: .projects).first { $0.ref.id == entry.projectID }?.title
        return entry.title + (project.map { " · " + $0 } ?? "") +
            (entry.date.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("Prepare local chat draft", systemImage: "square.and.pencil").font(.title2.bold())
                Text("No message is sent and no action starts. Only the redacted receipt summary and your question enter the local draft. Review the exact append before opening the existing chat.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !client.link.remembered {
                    Text("Temporary pairing: this local draft stays in memory until disconnect. Remembered pairings save it privately on this device.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !current {
                    Label("The receipt or connection changed. Reopen the latest live receipt before applying a draft.", systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if let review {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Review local draft for").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: review.targetTitle).font(.headline)
                        Text(review.appends ? "Append to the exact existing draft" : "Create a local draft").font(.subheadline.weight(.medium))
                        Text(verbatim: review.combined).font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityIdentifier("coding-followup-merge-preview")
                        if !review.matches(document: client.document, catalog: client.catalog,
                                           currentDraft: client.draft(for: review.target), online: client.online,
                                           control: client.control, pending: client.pending != nil) {
                            Text("The chat, receipt or existing draft changed. Review again; nothing will be overwritten.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Button(review.appends ? "Append locally and open chat" : "Create local draft and open chat") {
                            apply(review)
                        }.buttonStyle(CompanionPrimary())
                            .disabled(!current || !review.matches(document: client.document, catalog: client.catalog,
                                currentDraft: client.draft(for: review.target), online: client.online,
                                control: client.control, pending: client.pending != nil))
                            .accessibilityIdentifier("apply-coding-followup-draft")
                        Button("Back to question") { self.review = nil; issue = nil }.buttonStyle(.bordered)
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Receipt summary").font(.headline)
                        Text(verbatim: origin.redactedSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                    TextField("Filter existing chats", text: $chatQuery).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("coding-followup-chat-filter")
                    Picker("Existing chat", selection: $targetID) {
                        Text("Choose a chat").tag(String?.none)
                        ForEach(matchingOptions) { entry in Text(verbatim: label(entry)).tag(Optional(entry.ref.id)) }
                    }.pickerStyle(.menu).disabled(!current)
                    if allMatching.count > 100 {
                        Text("Showing up to 100 recent or matching chats. Filter by title or project to find older chats.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if !chatQuery.isEmpty {
                        Text("\(allMatching.count) matching chats; the selected chat stays visible.").font(.caption).foregroundStyle(.secondary)
                    }
                    if options.isEmpty {
                        Text("No available existing chat. Open or create a chat separately, then return to the receipt.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let target, client.hasDraft(for: target.ref) {
                        Label("This chat has a local draft. The next review will show the exact append.", systemImage: "doc.text")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Your follow-up question").font(.headline)
                    TextEditor(text: $question).frame(minHeight: 125)
                        .accessibilityLabel("Follow-up question")
                        .companionCard()
                    if question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Use a suggested question") { question = origin.suggestedQuestion }
                            .buttonStyle(.bordered)
                    }
                    Button("Review local draft…") {
                        guard current, let target else { return }
                        guard let next = CompanionCodingFollowUpReview.prepare(origin, target: target, question: question,
                            existingDraft: client.draft(for: target.ref)) else {
                            issue = "Enter a question and keep the combined draft within the message size limit."; return
                        }
                        review = next; issue = nil
                    }.buttonStyle(CompanionPrimary())
                        .disabled(!current || target == nil || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("review-coding-followup-draft")
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
                Button("Cancel") { dismiss() }.buttonStyle(.bordered)
            }.padding(20).frame(maxWidth: 560)
        }
        .scrollDismissesKeyboard(.interactively)
        .companionSensitiveSheetCover()
        #if os(macOS)
        .frame(width: 560).frame(minHeight: 500)
        #endif
    }

    private func apply(_ review: CompanionCodingFollowUpReview) {
        guard current, review.matches(document: client.document, catalog: client.catalog,
                  currentDraft: client.draft(for: review.target), online: client.online,
                  control: client.control, pending: client.pending != nil) else {
            issue = "The receipt, selected chat or local draft changed. Review again."
            return
        }
        guard client.applyCodingFollowUp(review) else {
            issue = client.issue ?? "The local draft couldn't be updated safely. Review the existing draft again."
            return
        }
        navigation.open(review.target)
        dismiss()
    }
}
