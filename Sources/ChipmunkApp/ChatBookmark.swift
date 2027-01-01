import SwiftUI
import ChipmunkCore

/// Personal navigation metadata. Never copied into a model prompt, artifact,
/// plugin request, reviewed branch, or linked-device transcript projection.
struct ChatBookmark: Identifiable, Codable, Equatable {
    let messageID: UUID
    let createdAt: Date
    var label: String?
    var id: UUID { messageID }
    static let maxPerChat = 256
    static let maxTotal = 50_000

    init(messageID: UUID, label: String? = nil, createdAt: Date = Date()) {
        self.messageID = messageID
        self.label = Self.normalized(label)
        self.createdAt = createdAt
    }

    static func normalized(_ label: String?) -> String? {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return label
    }

    static func validLabel(_ label: String?) -> Bool {
        guard let label = normalized(label) else { return true }
        return label.count <= 80 && label.utf8.count <= 256
            && label.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    var valid: Bool { Self.validLabel(label) && Self.normalized(label) == label }
}

struct BookmarkEdit: Identifiable {
    let id = UUID()
    let sessionID: String
    let messageID: UUID
    let original: ChatBookmark?
    let preview: String
}

struct BookmarkEditor: View {
    let edit: BookmarkEdit
    let save: (String?) -> Bool
    @State private var label = ""
    @State private var issue = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "bookmark", title: edit.original == nil ? "Bookmark message" : "Edit bookmark",
                         detail: "A personal label makes this message easier to find in the conversation outline.")
            Text(verbatim: edit.preview).lineLimit(3).font(.callout)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                TextField("Label (optional)", text: $label).workspaceField()
                Text("Stored on this Mac as navigation metadata, never sent to a model.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            if issue { Text("The message or bookmark changed, or storage is unavailable. Close and try again.").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Save bookmark") {
                    if save(ChatBookmark.normalized(label)) { dismiss() }
                    else { issue = true }
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(!ChatBookmark.validLabel(label))
            }
        }.padding(24).frame(width: 440)
            .onAppear { label = edit.original?.label ?? "" }
    }
}

struct MessageBookmarkControl: View {
    @ObservedObject var history: ChatHistory
    let sessionID: String
    let messageID: UUID
    let toggle: () -> Void
    let edit: () -> Void

    private var bookmark: ChatBookmark? { history.index.bookmark(chatID: sessionID, messageID: messageID) }

    var body: some View {
        Menu {
            Button(bookmark == nil ? "Bookmark message" : "Remove bookmark", action: toggle)
            Button(bookmark == nil ? "Bookmark with label…" : "Edit label…", action: edit)
        } label: {
            Image(systemName: bookmark == nil ? "bookmark" : "bookmark.fill")
                .foregroundStyle(bookmark == nil ? Color.readableSecondary : Color.warmAccent)
                .frame(width: 24, height: 24)
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(WorkspaceButtonStyle()).fixedSize()
            .disabled(history.loadFailed)
            .accessibilityLabel(bookmark == nil ? "Bookmark message" : "Bookmarked message")
            .help(bookmark?.label ?? (bookmark == nil ? "Bookmark this message" : "Edit or remove bookmark"))
    }
}
