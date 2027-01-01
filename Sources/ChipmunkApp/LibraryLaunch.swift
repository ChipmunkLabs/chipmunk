import SwiftUI

/// Keep the launch model (and its exclusive lease) alive through the last
/// window closing. A failed launch must not load a different profile or
/// start a scheduled prompt in the background.
@MainActor
final class LibraryLaunch: ObservableObject {
    enum Issue: Error, Equatable {
        case missing, index, projects, storage, inUse

        var title: String {
            switch self {
            case .missing: return "Library unavailable"
            case .index: return "Library list unreadable"
            case .projects: return "Project settings unreadable"
            case .storage: return "Can’t open library storage"
            case .inUse: return "Chipmunk is already running"
            }
        }
        var message: String {
            switch self {
            case .missing:
                return "The restored library or one of its folders is missing. Return it to its original location and reopen Chipmunk, or switch to your original library on the next launch."
            case .index:
                return "Chipmunk couldn’t read the list of restored libraries. Quit and recover the library preferences from a backup. Your saved libraries have been left in place."
            case .projects:
                return "Chipmunk couldn’t load project assignments or local-only settings. Quit and recover the library preferences from a backup before opening these chats."
            case .storage:
                return "Check that the library is a writable folder on this Mac, with enough free space and no redirected storage folders. Then reopen Chipmunk."
            case .inUse:
                return "Another copy has this library open. Return to that copy or quit it before reopening this one."
            }
        }
    }

    let locations: LibraryLocations
    let model: ChatViewModel?
    let issue: Issue?

    init(_ locations: LibraryLocations, autoLoad: Bool = true) {
        self.locations = locations
        do {
            try locations.prepareForLaunch()
            model = locations.makeModel(autoLoad: autoLoad)
            issue = nil
        } catch {
            model = nil
            issue = error as? Issue ?? .storage
        }
    }
}

struct LibraryRecovery: View {
    let locations: LibraryLocations
    let issue: LibraryLaunch.Issue

    var body: some View {
        VStack(spacing: 18) {
            ChipmunkMark(size: 64)
            Text(issue.title).font(.system(size: 24, weight: .bold, design: .rounded))
            Text(issue.message).font(.body).lineSpacing(4).multilineTextAlignment(.center)
                .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if issue != .inUse {
                Text(verbatim: locations.directory.path).font(.caption.monospaced())
                    .foregroundStyle(Color.readableSecondary).textSelection(.enabled)
                    .multilineTextAlignment(.center)
            }
            HStack {
                if issue == .missing {
                    Button("Use original library next time") {
                        locations.select(nil)
                        NSApp.terminate(nil)
                    }.buttonStyle(ActionStyle())
                }
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(ActionStyle(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28).frame(width: 490).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
