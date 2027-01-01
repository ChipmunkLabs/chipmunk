import SwiftUI

struct CompanionMark: View {
    let size: CGFloat
    var body: some View {
        #if os(iOS)
        Image("Chipmunk")
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
            .accessibilityHidden(true)
        #else
        ChipmunkMark(size: size)
        #endif
    }
}

extension Color {
    #if os(iOS)
    static let companionAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.72, blue: 0.36, alpha: 1)
            : UIColor(red: 0.64, green: 0.29, blue: 0.07, alpha: 1)
    })
    static let companionPaper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1)
            : UIColor(red: 0.985, green: 0.976, blue: 0.96, alpha: 1)
    })
    static let companionSurface = Color(uiColor: .secondarySystemGroupedBackground)
    #else
    static let companionAccent = Color.warmAccent
    static let companionPaper = Color(nsColor: .windowBackgroundColor)
    static let companionSurface = Color(nsColor: .controlBackgroundColor)
    #endif
}

/// Presented sheets sit above the phone's root scene cover. Keep these
/// known sensitive presentations covered independently before UIKit's
/// app-switcher snapshot, without changing their active-state controls.
enum CompanionPrivacyCoverPolicy {
    static func covers(_ phase: ScenePhase) -> Bool { phase != .active }
}

#if os(iOS)
private struct CompanionSensitiveSheetCover: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let covered = CompanionPrivacyCoverPolicy.covers(phase)
        content
            .privacySensitive()
            .accessibilityHidden(covered)
            .allowsHitTesting(!covered)
            .overlay {
                if covered {
                    ZStack {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                        CompanionMark(size: 72)
                    }
                    .accessibilityHidden(true)
                }
            }
            .transaction {
                if covered {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
            }
    }
}
#endif

extension View {
    @ViewBuilder func companionSensitiveSheetCover() -> some View {
        #if os(iOS)
        modifier(CompanionSensitiveSheetCover())
        #else
        self.privacySensitive()
        #endif
    }

    func companionCard(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(Color.companionSurface, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Color.primary.opacity(0.08)))
    }

    func companionPage() -> some View {
        self.frame(maxWidth: 800, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder func companionTitle(_ title: String) -> some View {
        #if os(iOS)
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        #else
        navigationTitle(title)
        #endif
    }

    @ViewBuilder func companionInput() -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.never)
        #else
        autocorrectionDisabled()
        #endif
    }
}

struct CompanionPrimary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
            .background(Color.companionAccent, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.52)
            .contentShape(Capsule())
    }
}

struct CompanionEmpty: View {
    let symbol: String
    let title: String
    let hint: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title).foregroundStyle(Color.companionAccent)
                .padding(17).background(Color.companionAccent.opacity(0.09), in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(hint).foregroundStyle(.secondary).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).padding(.vertical, 32)
    }
}

extension SyncArea {
    var title: String {
        switch self {
        case .chats: return "Chats"
        case .projects: return "Projects"
        case .artifacts: return "Artifacts"
        case .chip: return "Chip"
        case .miniChips: return "MiniChips"
        case .code: return "Code"
        case .inbox: return "Inbox"
        case .schedules: return "Schedule"
        case .reviews: return "Code Review"
        case .plugins: return "Plugins"
        case .scratchpad: return "Scratchpad"
        case .settings: return "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right"
        case .projects: return "folder"
        case .artifacts: return "doc.text"
        case .chip: return "at"
        case .miniChips: return "person.2"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .inbox: return "tray"
        case .schedules: return "calendar"
        case .reviews: return "text.magnifyingglass"
        case .plugins: return "puzzlepiece.extension"
        case .scratchpad: return "pencil.and.outline"
        case .settings: return "gearshape"
        }
    }

    var creation: SyncAction? {
        switch self {
        case .chats: return .newChat
        case .projects: return .newProject
        case .artifacts: return .newArtifact
        case .schedules: return .newSchedule
        default: return nil
        }
    }

    var emptyHint: String {
        switch self {
        case .chats: return "Conversations you start here or on the Mac will appear here."
        case .projects: return "Group related chats and documents in a project."
        case .artifacts: return "Open a draft, compare its history or save a new version on the Mac."
        case .code: return "Run reviewed coding checks and edits on the Mac to see live-only redacted receipts. Offer a specific edit to this device for review."
        case .inbox: return "Scheduled results and requests for your attention will appear here."
        case .schedules: return "Schedule a local prompt while Chipmunk is running on your Mac."
        case .reviews: return "Open a patch in Code Review on the Mac to inspect it here."
        default: return "Check \(title) on the Mac and refresh this workspace."
        }
    }
}

extension SyncAction {
    var label: String {
        switch self {
        case .newChat: return "New chat"
        case .newProject: return "New project"
        case .newArtifact: return "New artifact"
        case .newSchedule: return "New task"
        case .send: return "Send"
        case .stop: return "Stop"
        case .retry: return "Retry"
        case .rename: return "Rename"
        case .pin: return "Pin"
        case .unpin: return "Unpin"
        case .archive: return "Archive"
        case .unarchive: return "Unarchive"
        case .move: return "Move to project"
        case .selectModel: return "Model"
        case .selectMode: return "Mode"
        case .edit: return "Save changes"
        case .restoreVersion: return "Restore version"
        case .approve: return "Approve edit"
        case .decline: return "Reject edit"
        case .review: return "Review patch"
        case .saveNote: return "Add note"
        case .pause: return "Pause"
        case .resume: return "Resume"
        case .runNow: return "Run now"
        case .markRead: return "Mark as read"
        case .handoff: return "Hand off to MiniChips"
        case .disable: return "Disable"
        case .enable: return "Enable"
        case .openOnMac: return "Open on Mac"
        }
    }
}
