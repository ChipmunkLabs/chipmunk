import SwiftUI
import ChipmunkCore

/// Captures the source conversation and project scope when the user chooses
/// a turn. The model revalidates this exact review immediately before saving.
struct ChatBranchReview: Identifiable {
    let id = UUID()
    let source: Session
    let message: ChatMessage
    let mode: ChatBranchMode
    let project: ChatProjects.Project?
    let standaloneFolder: ProjectFolder?
    let sectionID: UUID?
    let sectionName: String?
    let copiedCount: Int

    var sourceTitle: String {
        let raw = source.title == "New session" || source.title.isEmpty
            ? (source.messages.first(where: { $0.role == .user })?.content ?? "Untitled chat") : source.title
        let clean = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String((clean.isEmpty ? "Untitled chat" : clean).prefix(100))
    }

    var suggestedTitle: String { String("Branch · \(sourceTitle)".prefix(160)) }
    var draft: String? { mode == .editPrompt ? message.content : nil }
    var laterCount: Int { max(0, source.messages.count - copiedCount - (mode == .editPrompt ? 1 : 0)) }

    var scope: String {
        let location = [sectionName, project?.name, standaloneFolder == nil ? nil : "Linked folder chat"]
            .compactMap { $0 }.joined(separator: " / ")
        return location.isEmpty ? "Outside projects" : location
    }

    static func validTitle(_ title: String) -> Bool {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clean.isEmpty && clean.count <= 160 &&
            clean.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}

enum ChatBranchIssue: String, LocalizedError {
    case busy = "Wait for the current operation to finish before branching."
    case changed = "The original conversation or its project changed. Open the turn again to review a new branch."
    case history = "The original draft or branch metadata could not be saved. The original conversation is unchanged."
    case scope = "The original project or linked folder could not be saved for the branch. No unscoped copy was created."
    case write = "The branch could not be saved. The original conversation and draft are unchanged."
    case uncertain = "The branch’s save could not be verified. Your original is unchanged. Check the chat list before trying again."
    var errorDescription: String? { rawValue }
}

struct ChatBranchSheet: View {
    let review: ChatBranchReview
    let create: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var saving = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "arrow.triangle.branch", title: review.mode == .editPrompt ? "Edit in new branch" : "Branch from here",
                         detail: review.mode == .editPrompt
                         ? "Start with the earlier conversation and edit this prompt in a new draft."
                         : "Start a separate chat with the conversation up to and including this message.")
            VStack(alignment: .leading, spacing: 8) {
                info("Original", review.sourceTitle)
                info("Location", review.scope)
                info("Copied", review.copiedCount == 1 ? "1 message" : "\(review.copiedCount) messages")
                if review.laterCount > 0 { info("Left in original", "\(review.laterCount) later messages") }
                if review.project?.localOnly == true {
                    Label("Local-only project settings stay in effect.", systemImage: "lock")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                if let folder = review.standaloneFolder {
                    Label(folder.label, systemImage: "folder").font(.caption).foregroundStyle(Color.readableSecondary)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 5) {
                Text(review.mode == .editPrompt ? "Prompt placed in new draft" : "Branch point")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                ScrollView {
                    Text(verbatim: String(review.message.content.prefix(12_000)))
                        .font(.system(size: 12)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }.frame(height: 96)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                if review.message.content.count > 12_000 {
                    Text("Preview shortened. The full message will be preserved.").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
                if review.message.state != .complete {
                    Text("This message was not completed. Its original status is preserved.").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("New chat title").font(.caption.weight(.medium))
                TextField("New chat title", text: $title).workspaceField().disabled(saving)
            }
            Text("The original chat and its draft stay intact. No model request is sent.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(ActionStyle(.quiet)).disabled(saving)
                Button {
                    saving = true
                    issue = nil
                    Task {
                        do { try await create(title); dismiss() }
                        catch { issue = error.localizedDescription; saving = false }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if saving { ProgressView().controlSize(.small) }
                        Text(saving ? "Saving…" : "Create branch")
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(saving || !ChatBranchReview.validTitle(title))
            }
        }.padding(24).frame(width: 500)
            .interactiveDismissDisabled(saving)
            .onAppear { if title.isEmpty { title = review.suggestedTitle } }
    }

    private func info(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.readableSecondary).font(.caption)
                .frame(width: 105, alignment: .leading)
            Text(verbatim: value).font(.callout.weight(.medium)).lineLimit(2)
            Spacer(minLength: 0)
        }
    }
}
