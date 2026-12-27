import SwiftUI
import ChipmunkCore

/// Secondary destinations share a window and a single route back to the
/// conversation. No new scene or panel is created when navigating here.
struct WorkspaceDestination: View {
    let page: WorkspacePage
    @ObservedObject var model: ChatViewModel
    let back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackToChat(action: back)
                Spacer()
                ChipmunkMark(size: 26)
            }
            .foregroundStyle(Color.readableSecondary)
            .padding(.horizontal, 16).padding(.vertical, 8)
            Divider()
            switch page {
            case .chip:
                emptyState("Chip", detail: "Your Chipmunk companion is coming soon.") {
                    ChipmunkMark(size: 84, monochrome: true)
                }
            case .schedule:
                emptyState("Schedule", detail: "Scheduling is coming soon.") {
                    page.icon.font(.system(size: 46, weight: .light))
                }
            case .plugins:
                emptyState("Plugins", detail: "Plugin support is coming soon.") {
                    page.icon.font(.system(size: 46, weight: .light))
                }
            case .artifacts:
                artifacts
            case .review, .settings, .chat: EmptyView()
            }
        }
    }

    private func emptyState<Icon: View>(_ title: String, detail: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 12) {
            icon().padding(.bottom, 6).accessibilityHidden(true)
            Text(title).font(.system(size: 30, weight: .medium, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 14)).foregroundStyle(Color.readableSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var artifacts: some View {
        let items = ChatArtifact.extract(from: model.current?.messages ?? [])
        if items.isEmpty {
            emptyState("Artifacts", detail: "Code blocks from replies in this chat will appear here.") {
                page.icon.font(.system(size: 44, weight: .light))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    title
                    Text("From this chat").foregroundStyle(Color.readableSecondary)
                    ForEach(items) { item in ArtifactCard(item: item) }
                }
                .frame(maxWidth: 760).padding(36)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var title: some View {
        Text(page.rawValue).font(.system(size: 28, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

struct ChatArtifact: Identifiable {
    let id: String
    let language: String
    let code: String

    static func extract(from messages: [ChatMessage]) -> [Self] {
        messages.filter { $0.role == .assistant && $0.state == .complete }.flatMap { message in
            MarkdownParseCache.blocks(for: message.content).enumerated().compactMap { index, block in
                guard case let .codeBlock(language, code) = block, !code.isEmpty else { return nil }
                return Self(id: "\(message.id)-\(index)", language: language ?? "Code", code: code)
            }
        }
    }
}

private struct ArtifactCard: View {
    let item: ChatArtifact
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.language).font(.headline).lineLimit(1)
                Spacer()
                Button {
                    copied = MessageClipboard.copy(item.code)
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .padding(.horizontal, 8).frame(height: 26)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if !Task.isCancelled { copied = false }
                }
            }
            Divider()
            ScrollView(.horizontal) {
                Text(verbatim: item.code).font(.body.monospaced())
                    .textSelection(.enabled).fixedSize()
            }
        }
        .padding(18)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
    }
}
