import Foundation
import SwiftUI

/// Only this typed operation is implemented. No arbitrary method, URL, shell
/// argument or model-discovered write tool can enter the approval path.
struct PluginIssueDraft: Equatable, Sendable {
    let repository: String
    let title: String
    let body: String

    func validate() throws {
        guard let parsed = GitHubPullRequest(repository + "#1"), parsed.repository == repository,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.utf8.count <= 256,
              title.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              body.utf8.count <= 16 * 1024, !body.utf8.contains(0) else {
            throw PluginIssue("Enter owner/repository, a single-line title (up to 256 bytes) and a body up to 16 KiB.")
        }
    }


}

struct PluginIssueReceipt: Equatable, Sendable, Decodable {
    struct Author: Equatable, Sendable, Decodable {
        let login: String
        let id: Int64?
        init(login: String, id: Int64? = nil) { self.login = login; self.id = id }
    }
    let number: Int
    let html_url: URL
    let user: Author
    let title: String
    let body: String?

    func matches(_ draft: PluginIssueDraft, login: String) -> Bool {
        guard number > 0, title.utf8.elementsEqual(draft.title.utf8), (body ?? "").utf8.elementsEqual(draft.body.utf8),
              !login.isEmpty, login.caseInsensitiveCompare(user.login) == .orderedSame,
              let components = URLComponents(url: html_url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "github.com", components.port == nil,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { return false }
        return !components.percentEncodedPath.contains("%")
            && components.path.caseInsensitiveCompare("/\(draft.repository)/issues/\(number)") == .orderedSame
    }

    func matches(_ draft: PluginIssueDraft, actor: GitHubWriteActor) -> Bool {
        actor.valid && user.id == actor.id && user.login == actor.login && matches(draft, login: actor.login)
    }
}

struct PluginIssuePreview: Identifiable, Equatable {
    let id = UUID()
    let project: UUID
    let ticket: PluginLibrary.Ticket
    let grant: UUID
    let account: String
    let draft: PluginIssueDraft
    let expires = Date().addingTimeInterval(300)
}

/// Local display receipt after exact adapter readback. The original title,
/// body and actor are not retained in the in-memory result list.
struct PluginIssueDisplayReceipt: Equatable, Sendable { let number:Int; let html_url:URL }
enum PluginIssueOutcome: Equatable {
    case created(PluginIssueDisplayReceipt), uncertain, notSent
}

extension PluginTools {
    static func createIssue(_ account: PluginAccount, draft: PluginIssueDraft,
                            execute: GitHubBoundWriteSession.CLI = { try await GitHubPullRequest.execute($0) },
                            http: @escaping GitHubBoundWriteSession.HTTP = { try await PluginHTTP.send($0).data },
                            beforeMutation: @escaping PluginMutationGate) async throws -> PluginIssueReceipt {
        try draft.validate()
        let session = try await GitHubBoundWriteSession.bind(account, execute: execute, http: http)
        try Task.checkCancellation()
        let response = try await session.createIssue(draft, beforeMutation: beforeMutation)
        guard let receipt = try? JSONDecoder().decode(PluginIssueReceipt.self, from: response),
              receipt.matches(draft, actor: session.actor),
              let path = GitHubPullRequest(draft.repository + "#\(receipt.number)") else { throw PluginIssue.invalidResponse }
        let readback = try await session.readIssue(path)
        guard let verified = try? JSONDecoder().decode(PluginIssueReceipt.self, from: readback),
              verified.number == receipt.number, verified.matches(draft, actor: session.actor) else { throw PluginIssue.invalidResponse }
        return verified
    }
}

struct PluginIssueWriteView: View {
    @ObservedObject var library: PluginLibrary
    let project: UUID
    let projectName: String
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var title = ""
    @State private var issueBody = ""
    @State private var error: String?
    @State private var previewID:UUID?
    @State private var confirmedID:UUID?

    private var inScope: Bool { library.projectID == project && library.supportsIssueCreation && library.canUse(.github) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create GitHub issue").font(.title2.bold())
            Text(verbatim: projectName).foregroundStyle(Color.readableSecondary)
            if let account = library.label(.github) { Text(verbatim: account) }
            Text("Destination: github.com · api.github.com").font(.callout.monospaced())
            Text("For this reviewed operation, Chipmunk temporarily requests the selected GitHub CLI account credential without refreshing it. The same credential verifies account identity, creates the issue and reads it back; it is not saved or shown.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let confirmedID,library.isIssueSending(confirmedID) {
                HStack { ProgressView().controlSize(.small); Text("Waiting for GitHub…") }
            } else if let confirmedID,let result=library.issueOutcome(for:confirmedID) {
                switch result {
                case .created(let receipt):
                    Label("Issue #\(receipt.number) created", systemImage: "checkmark.circle.fill")
                    Link("Open verified issue", destination: receipt.html_url)
                case .uncertain:
                    Text("GitHub did not confirm the outcome. Check the repository before trying again; the issue may already exist.")
                        .foregroundStyle(.orange)
                case .notSent:
                    Text("No issue mutation was dispatched. Verify the account, destination and receipt storage before reviewing again.")
                }
            } else if confirmedID != nil {
                Text("This action's receipt is no longer available in the current project/connection. Check GitHub before reviewing another creation.").foregroundStyle(.orange)
            } else if !inScope {
                Text("The project or GitHub connection changed. Close this window and start again.")
            } else if !library.canCreateIssue {
                Text("Allow issue creation in this project? This permits issue previews only. Every issue still requires its own confirmation. Access lasts until revoked, paused, disconnected or quit.")
                Text("This does not change your GitHub account permissions. Creating an issue may notify other people or trigger repository automation.")
                    .foregroundStyle(Color.readableSecondary)
                Button("Allow issue creation in project") { library.setIssueAllowed(true, project: project) }.buttonStyle(ActionStyle(.primary))
            } else if let preview=library.issuePreview,preview.project==project,preview.id==previewID {
                Text("Review exactly what will be sent").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: preview.account)
                        Text(verbatim: preview.draft.repository).font(.callout.monospaced())
                        Text(verbatim: preview.draft.title).font(.headline)
                        Text(verbatim: preview.draft.body.isEmpty ? "(empty body)" : preview.draft.body)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 250)
                Text("This creates a real issue and may notify others or trigger repository automation. Confirm once within five minutes.")
                    .foregroundStyle(Color.readableSecondary)
                HStack {
                    Button("Edit draft") { discardOwnPreview() }.buttonStyle(ActionStyle())
                    Spacer()
                    Button("Create issue now") {
                        if inScope,library.confirmIssue(preview.id) { confirmedID=preview.id; previewID=nil }
                        else { error=library.providerWriteBlockedMessage ?? "Preview expired or access changed. Review again."; discardOwnPreview() }
                    }.buttonStyle(ActionStyle(.primary))
                }
            } else {
                TextField("owner/repository", text: $repository).workspaceField()
                TextField("Issue title", text: $title).workspaceField()
                Text("Issue body").font(.headline)
                TextEditor(text: $issueBody).frame(height: 130).border(Color.secondary.opacity(0.3))
                Button("Review issue…") {
                    error = nil
                    do { previewID=try library.prepareIssue(.init(repository:repository,title:title,body:issueBody)).id }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Divider()
            HStack {
                if inScope && library.canCreateIssue && !library.issueSending {
                    Button("Revoke issue access") { library.setIssueAllowed(false, project: project) }
                        .buttonStyle(ActionStyle(.quiet))
                }
                Spacer()
                Button(confirmedID != nil ? "Done" : "Cancel") { discardOwnPreview(); dismiss() }
                    .buttonStyle(ActionStyle())
            }
        }.padding(24).frame(width: 510)
            .onDisappear { discardOwnPreview() }
    }

    private func discardOwnPreview() {
        if let previewID { library.discardIssuePreview(previewID) }
        previewID=nil
    }
}
