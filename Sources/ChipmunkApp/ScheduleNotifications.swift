import Foundation
import SwiftUI
import UserNotifications

/// Notifications are always generic (including lock-screen text). A local
/// result is still visible in the schedule inbox when a notification fails.
enum ScheduleNoticeMode: String, Codable, CaseIterable {
    case off = "Off", attention = "Failures only", all = "Results and failures"

    func includes(_ state: ScheduleRun.State) -> Bool {
        switch self {
        case .off: return false
        case .attention: return state == .failed
        case .all: return state == .complete || state == .failed
        }
    }

    var detail: String {
        switch self {
        case .off: return "Results stay in the in-app inbox."
        case .attention: return "Notify only for newly failed automatic runs."
        case .all: return "Notify for newly completed or failed automatic runs."
        }
    }
}

struct ScheduleNotice: Equatable {
    let identifier: String
    let title: String
    let body: String

    init(namespace: UUID, runID: UUID, state: ScheduleRun.State) {
        identifier = "chipmunk.schedule.\(namespace.uuidString).\(runID.uuidString)"
        title = "Chipmunk Schedule"
        body = state == .failed ? "A scheduled task needs attention. Open your Schedule inbox."
                                : "A scheduled result is ready. Open your Schedule inbox."
    }
}

/// Tests use an injected in-memory transport. Only an actual non-temporary
/// app library receives the system transport, and it never prompts on launch.
@MainActor
protocol ScheduleNoticeCenter: AnyObject {
    func authorization() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func add(_ notice: ScheduleNotice) async throws
    func clear(prefix: String) async
    func clear(id: String)
}

@MainActor
final class SystemScheduleNoticeCenter: ScheduleNoticeCenter {
    // UNUserNotificationCenter.current() can raise an Objective-C exception
    // in an unbundled SwiftPM test or CLI process. The real packaged app is
    // the only context in which the system backend may be constructed.
    static var supported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" &&
            Bundle.main.bundleIdentifier == "com.kdh462009.chipmunk"
    }
    private var center: UNUserNotificationCenter { .current() }
    func authorization() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }
    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert])
    }
    func add(_ notice: ScheduleNotice) async throws {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        // No task name, path, prompt, output, provider, account, or sound.
        try await center.add(UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
    }
    func clear(prefix: String) async {
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
    }
    func clear(id: String) {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}

@MainActor
final class ScheduleNotifications: ObservableObject {
    private struct Configuration: Codable {
        var version = 1
        var namespace = UUID()
        var mode = ScheduleNoticeMode.off
    }
    private let archive: WorkspaceArchive
    private let center: (any ScheduleNoticeCenter)?
    private var writer: FileHandle?
    private var config = Configuration()
    private var epoch = UUID()
    private var attempted: [UUID] = []
    @Published private(set) var mode = ScheduleNoticeMode.off
    @Published private(set) var changing = false
    @Published private(set) var issue: String?
    @Published private(set) var status: String = "Not checked"

    var enabledForLibrary: Bool { center != nil && archive.directory != nil && writer != nil && !loadFailed }
    private var loadFailed = false
    private var storageClosed = false

    init(directory: URL?, center: (any ScheduleNoticeCenter)? = nil) {
        archive = WorkspaceArchive(directory: directory, filename: "schedule-notifications.json")
        self.center = center
        guard center != nil, directory != nil else { return }
        do {
            writer = try archive.acquireWriter()
            config = try archive.load(Configuration.self) ?? Configuration()
            guard config.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            mode = config.mode
        } catch {
            loadFailed = true
            issue = "Couldn't read notification preferences; notifications remain off."
        }
    }

    deinit { WorkspaceArchiveStamp.releaseWriter(writer) }

    /// An explicit owner shutdown lets another library instance reopen even
    /// when an async caller still retains this inert object. Closing cannot
    /// be used to resume writes or permission requests on the old instance.
    @discardableResult
    func closeStorage() -> Bool {
        guard !changing, !storageClosed else { return false }
        storageClosed = true
        epoch = UUID()
        WorkspaceArchiveStamp.releaseWriter(writer)
        writer = nil
        return true
    }

    private var prefix: String { "chipmunk.schedule.\(config.namespace.uuidString)." }

    /// Called only by an explicit UI action. Permission state is queried before
    /// requesting and the chosen mode is persisted only after authorization.
    @discardableResult
    func configure(_ next: ScheduleNoticeMode) async -> Bool {
        guard enabledForLibrary, !changing, let center else { return false }
        changing = true
        defer { changing = false }
        issue = nil
        if next != .off {
            let state = await center.authorization()
            if state == .notDetermined {
                do {
                    guard try await center.requestAuthorization() else {
                        status = "Not permitted"; issue = "Notifications are off in macOS. The inbox is still available."
                        return false
                    }
                } catch {
                    issue = "Couldn't request notification permission."; return false
                }
            } else if !Self.permitted(state) {
                status = "Not permitted"; issue = "Allow Chipmunk notifications in System Settings, then try again."
                return false
            }
            guard Self.permitted(await center.authorization()) else {
                status = "Not permitted"; issue = "Notification permission was not granted."; return false
            }
        }
        var proposed = config
        proposed.mode = next
        do {
            try archive.save(proposed)
            let oldPrefix = prefix
            config = proposed; mode = next; epoch = UUID()
            status = next == .off ? "Off" : "Permitted"
            if next == .off { await center.clear(prefix: oldPrefix) }
            return true
        } catch {
            issue = "Couldn't save notification preferences. No setting was changed."
            return false
        }
    }

    func checkAuthorization() async {
        guard enabledForLibrary, let center else { status = "Unavailable in this library"; return }
        let current = epoch
        let state = await center.authorization()
        guard current == epoch else { return }
        switch state {
        case .notDetermined: status = "Not requested"
        case .denied: status = "Not permitted"
        default: status = Self.permitted(state) ? "Permitted" : "Unavailable"
        }
    }

    /// Only a newly persisted automatic model result can notify. Historical
    /// results, manual runs, quiet baseline skips and interrupted recovery
    /// never call this. A failure to notify cannot trigger another model run.
    func consider(_ run: ScheduleRun, automatic: Bool, persisted: Bool) async {
        guard enabledForLibrary, !changing, automatic, persisted, run.unread, run.finished != nil,
              mode.includes(run.state), !attempted.contains(run.id), let center else { return }
        attempted.append(run.id)
        if attempted.count > 128 { attempted.removeFirst(attempted.count - 128) }
        let current = epoch
        let notice = ScheduleNotice(namespace: config.namespace, runID: run.id, state: run.state)
        guard Self.permitted(await center.authorization()), current == epoch, !changing,
              mode.includes(run.state) else { return }
        do {
            try await center.add(notice)
            if current != epoch || !mode.includes(run.state) { center.clear(id: notice.identifier) }
        } catch {
            if current == epoch { issue = "Couldn't deliver a notification. Check the Schedule inbox." }
        }
    }

    /// No real notification settings or other apps' notifications are changed.
    func reset() throws {
        guard center != nil, archive.directory != nil else { return }
        guard !changing, !storageClosed else { throw CocoaError(.fileLocking) }
        if writer == nil { writer = try archive.acquireWriter() }
        let previousPrefix = prefix
        let wasEnabled = mode != .off
        try archive.remove()
        config = Configuration()
        loadFailed = false
        mode = .off; status = "Off"; issue = nil; epoch = UUID()
        attempted = []
        if wasEnabled, let center { Task { await center.clear(prefix: previousPrefix) } }
    }

    private static func permitted(_ state: UNAuthorizationStatus) -> Bool {
        state == .authorized || state == .provisional
    }
}

struct ScheduleNotificationsView: View {
    @ObservedObject var notifications: ScheduleNotifications
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ScheduleNoticeMode.off
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "bell", title: "Schedule notifications",
                         detail: "Optional local macOS notifications")
            Text("Show a generic reminder when an automatic task completes or needs attention. No task title, prompt, output, sound, or linked-service data appears in the alert.")
                .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(ScheduleNoticeMode.allCases, id: \.self) { choice in
                    Button { selection = choice } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selection == choice ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection == choice ? Color.accentColor : Color.readableSecondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(choice.rawValue).font(.callout.weight(.medium))
                                Text(choice.detail).font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                            Spacer()
                        }.padding(9).contentShape(Rectangle())
                    }.buttonStyle(WorkspaceButtonStyle(radius: 8))
                        .accessibilityAddTraits(selection == choice ? .isSelected : [])
                }
            }.disabled(working || !notifications.enabledForLibrary)
            HStack {
                Label("macOS: " + notifications.status, systemImage: "shield").font(.caption)
                    .foregroundStyle(Color.readableSecondary)
                Spacer()
                Button("Recheck") { Task { await notifications.checkAuthorization() } }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
                    .disabled(working || !notifications.enabledForLibrary)
            }
            if let issue = notifications.issue {
                Text(issue).font(.callout).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("Manual runs, historical results and unchanged-source checks do not alert you. The in-app inbox remains the reliable result record.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Save preference") {
                    working = true
                    Task {
                        let saved = await notifications.configure(selection)
                        working = false
                        if saved { dismiss() }
                    }
                }.buttonStyle(ActionStyle(.primary))
                    .disabled(working || !notifications.enabledForLibrary || selection == notifications.mode)
            }
        }.padding(22).frame(width: 480)
            .onAppear { selection = notifications.mode; Task { await notifications.checkAuthorization() } }
    }
}
