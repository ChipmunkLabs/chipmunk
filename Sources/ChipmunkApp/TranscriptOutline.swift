import SwiftUI
import ChipmunkCore

enum OutlineScope: String, CaseIterable, Identifiable {
    case all = "All", prompts = "Prompts", bookmarks = "Bookmarks"
    var id: Self { self }
}

struct TranscriptOutlineEntry: Identifiable, Equatable {
    let id: UUID
    let role: MessageRole
    let state: MessageState
    let number: Int
    let preview: String
    let bookmark: ChatBookmark?

    var roleLabel: String { role == .user ? "You" : "Chipmunk" }

    static func preview(_ content: String) -> String {
        let sample = content.prefix(241)
        let short = String(sample.prefix(240)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return short.isEmpty ? "Empty message" : String(short.prefix(160)) + (sample.count > 240 || short.count > 160 ? "…" : "")
    }

    static func make(messages: [ChatMessage], bookmarks: [ChatBookmark], scope: OutlineScope, query: String) -> [Self] {
        let saved = Dictionary(bookmarks.map { ($0.messageID, $0) }, uniquingKeysWith: { first, _ in first })
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return messages.enumerated().compactMap { index, message in
            let bookmark = saved[message.id]
            guard scope != .prompts || message.role == .user,
                  scope != .bookmarks || bookmark != nil else { return nil }
            let preview = Self.preview(message.content)
            guard term.isEmpty || preview.localizedStandardContains(term) || bookmark?.label?.localizedStandardContains(term) == true
            else { return nil }
            return Self(id: message.id, role: message.role, state: message.state, number: index + 1,
                        preview: preview, bookmark: bookmark)
        }
    }
}

struct TranscriptOutline: View {
    let session: Session
    @ObservedObject var history: ChatHistory
    let jump: (UUID) -> Void
    let latest: () -> Void
    @State private var scope: OutlineScope = .all
    @State private var query = ""
    @FocusState private var filterFocused: Bool

    private var entries: [TranscriptOutlineEntry] {
        TranscriptOutlineEntry.make(messages: session.messages, bookmarks: history.index.bookmarks(in: session.id),
                                    scope: scope, query: query)
    }

    var body: some View {
        let rows = entries
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "list.bullet.rectangle").foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
                Text("Conversation outline").font(.headline)
                Spacer()
                Text("\(session.messages.count) messages").font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Picker("Show messages", selection: $scope) {
                ForEach(OutlineScope.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
                TextField("Filter outline", text: $query).textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onSubmit { if let first = rows.first { jump(first.id) } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear filter")
                }
            }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            if rows.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: scope == .bookmarks ? "bookmark" : "magnifyingglass")
                        .font(.title2).foregroundStyle(Color.readableSecondary)
                    Text(scope == .bookmarks && query.isEmpty ? "No bookmarks yet" : "No matching messages").font(.callout.weight(.medium))
                    Text(scope == .bookmarks && query.isEmpty ? "Use the bookmark menu beside any message." : "Try a different filter or use Find to search full message text.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, minHeight: 135)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(rows) { row in
                            Button { jump(row.id) } label: {
                                HStack(alignment: .top, spacing: 7) {
                                    Text("\(row.number)").monospacedDigit().font(.caption)
                                        .foregroundStyle(Color.readableSecondary).frame(width: 30, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 5) {
                                            Text(row.roleLabel).font(.caption.weight(.semibold))
                                            if row.state != .complete {
                                                Text(row.state.rawValue.capitalized).font(.caption2).foregroundStyle(.orange)
                                            }
                                            if let bookmark = row.bookmark {
                                                Image(systemName: "bookmark.fill").font(.caption2).foregroundStyle(Color.warmAccent)
                                                if let label = bookmark.label {
                                                    Text(verbatim: label).font(.caption2.weight(.semibold)).foregroundStyle(Color.readableSecondary).lineLimit(1)
                                                }
                                            }
                                        }
                                        Text(verbatim: row.preview).font(.callout)
                                            .foregroundStyle(Color.readableSecondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(8).contentShape(Rectangle())
                            }.buttonStyle(WorkspaceButtonStyle())
                                .accessibilityLabel("Message \(row.number), \(row.roleLabel), \(row.bookmark?.label ?? row.preview), \(row.state.rawValue)")
                                .accessibilityHint("Jump to message")
                        }
                    }.padding(.trailing, 4)
                }.frame(maxHeight: 330)
            }
            Divider()
            HStack {
                Text("This chat only").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Jump to latest", action: latest).buttonStyle(ActionStyle(.secondary, compact: true))
            }
        }.padding(14).frame(width: 350)
            .onAppear { filterFocused = true }
    }
}
