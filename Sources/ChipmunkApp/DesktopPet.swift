import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct PetPlacement: Codable, Equatable {
    let display: UInt32
    let x: Double
    let y: Double

    init(display: UInt32, origin: CGPoint, in frame: CGRect, side: CGFloat) {
        self.display = display
        x = min(1, max(0, (origin.x - frame.minX) / max(1, frame.width - side)))
        y = min(1, max(0, (origin.y - frame.minY) / max(1, frame.height - side)))
    }
    func origin(in frame: CGRect, side: CGFloat) -> CGPoint {
        CGPoint(x: frame.minX + min(1, max(0, x)) * max(0, frame.width - side),
                y: frame.minY + min(1, max(0, y)) * max(0, frame.height - side))
    }
}

@MainActor final class DesktopPet: ObservableObject {
    enum Size: String, Codable, CaseIterable {
        case small = "Mini", medium = "Regular", large = "Large"
        var side: CGFloat { self == .small ? 40 : self == .medium ? 80 : 120 }
    }
    enum Motion: String, Codable, CaseIterable {
        case still = "Still", slow = "Slow", normal = "Normal"
    }
    struct Options: Codable {
        var enabled = false
        var size = Size.medium
        var motion = Motion.normal
        var sound = false
        var appearance = DesktopChipAppearance.plush
        var personalID: UUID?
        private enum CodingKeys: String, CodingKey { case enabled, size, motion, sound, appearance, personalID }
        init() {}
        init(from decoder: Decoder) throws {
            let value = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try value.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
            size = try value.decodeIfPresent(Size.self, forKey: .size) ?? .medium
            motion = try value.decodeIfPresent(Motion.self, forKey: .motion) ?? .normal
            sound = try value.decodeIfPresent(Bool.self, forKey: .sound) ?? false
            // A stored v1 preference predates Plush. Keep the visual
            // choice existing owners already made; only fresh installs use Plush.
            appearance = try value.decodeIfPresent(DesktopChipAppearance.self, forKey: .appearance) ?? .pixel
            personalID = try value.decodeIfPresent(UUID.self, forKey: .personalID)
        }
    }
    private static let preferenceKey = "desktopChipSettings.v1"
    private static let placementKey = "desktopChipLocation.v1"
    private let preferences: UserDefaults?
    private let personalArchive: WorkspaceArchive
    @Published private(set) var personalPets: [DesktopPersonalPet] = []
    @Published private(set) var personalIssue: String?
    @Published var options: Options {
        didSet {
            preferences?.set(try? JSONEncoder().encode(options), forKey: Self.preferenceKey)
            if oldValue.appearance != options.appearance || oldValue.personalID != options.personalID {
                lastFrames = [:]; lastFrame = nil
            }
            if !options.enabled { snoozedUntil = nil; snoozeTimer?.cancel() }
            updateVisibility()
        }
    }
    @Published private(set) var snoozedUntil: Date?
    @Published private(set) var signal = PetSignal(.idle, .chip)
    private var status = PetTimeline()
    private weak var model: ChatViewModel?
    private var navigate: ((WorkspaceCommand) -> Void)?
    private var panel: NSPanel?
    private var face: PetFaceView?
    private var timer: Timer?
    private var snoozeTimer: Task<Void, Never>?
    private var lastFrames: [Int: DesktopChipSprite] = [:]
    private var lastFrame: Int?
    private var screenObserver: AnyCancellable?
    private var linkedRefresh: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    var visible: Bool { panel?.isVisible == true && timer != nil }
    var position: CGRect? { panel?.frame }

    init(preferences: UserDefaults? = nil, directory: URL? = nil) {
        self.preferences = preferences
        let archive = WorkspaceArchive(directory: directory, filename: "personal-desktop-pets.json", limit: 12 * 1024 * 1024)
        personalArchive = archive
        let saved = preferences?.data(forKey: Self.preferenceKey)
            .flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
        var assets: [DesktopPersonalPet] = []
        var issue: String?
        do {
            assets = try archive.load([DesktopPersonalPet].self) ?? []
            guard assets.count <= DesktopPersonalPet.maxCount,
                  Set(assets.map(\.id)).count == assets.count,
                  assets.allSatisfy({ $0.image != nil }) else { throw DesktopPersonalPet.Issue.storage }
        } catch {
            assets = []
            issue = DesktopPersonalPet.Issue.storage.localizedDescription
        }
        var choice = saved
        if choice.appearance == .personal, !assets.contains(where: { $0.id == choice.personalID }) {
            choice.appearance = .plush; choice.personalID = nil
        }
        options = choice
        personalPets = assets
        personalIssue = issue
    }

    var selectedPersonal: DesktopPersonalPet? {
        personalPets.first { $0.id == options.personalID }
    }

    func select(_ appearance: DesktopChipAppearance) {
        guard appearance != .personal || selectedPersonal != nil else { return }
        options.appearance = appearance
    }

    func selectPersonal(_ id: UUID) {
        guard personalPets.contains(where: { $0.id == id }) else { return }
        var next = options
        next.appearance = .personal; next.personalID = id
        options = next
    }

    func importPersonal(_ url: URL) throws {
        guard personalIssue == nil else { throw DesktopPersonalPet.Issue.storage }
        guard personalPets.count < DesktopPersonalPet.maxCount else { throw DesktopPersonalPet.Issue.full }
        let asset = try DesktopPersonalPet.open(url)
        let next = personalPets + [asset]
        do { try personalArchive.save(next) }
        catch { throw DesktopPersonalPet.Issue.storage }
        personalPets = next
        selectPersonal(asset.id)
    }

    func removePersonal(_ id: UUID) throws {
        guard personalIssue == nil else { throw DesktopPersonalPet.Issue.storage }
        guard personalPets.contains(where: { $0.id == id }) else { return }
        let next = personalPets.filter { $0.id != id }
        do { try personalArchive.save(next) }
        catch { throw DesktopPersonalPet.Issue.storage }
        personalPets = next
        if options.personalID == id {
            var choice = options
            if choice.appearance == .personal { choice.appearance = .plush }
            choice.personalID = nil
            options = choice
        }
    }

    func resetPersonalPets() throws {
        do { try personalArchive.remove() }
        catch { throw DesktopPersonalPet.Issue.storage }
        personalPets = []; personalIssue = nil
        var choice = options
        if choice.appearance == .personal { choice.appearance = .plush }
        choice.personalID = nil
        options = choice
    }


    func bind(_ owner: ChatViewModel, navigate: @escaping (WorkspaceCommand) -> Void) {
        model = owner
        self.navigate = navigate
        updateVisibility()
    }

    func reset() throws {
        do { try resetPersonalPets() }
        catch {
            personalIssue = DesktopPersonalPet.Issue.storage.localizedDescription
            throw DesktopPersonalPet.Issue.storage
        }
        options = Options()
        preferences?.removeObject(forKey: Self.preferenceKey)
        preferences?.removeObject(forKey: Self.placementKey)
        status = PetTimeline()
        signal = status.current
    }

    func snooze(seconds: TimeInterval = 1800) {
        guard options.enabled else { return }
        snoozeTimer?.cancel()
        snoozedUntil = Date().addingTimeInterval(seconds)
        updateVisibility()
        snoozeTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            self?.resume()
        }
    }

    func resume() {
        snoozeTimer?.cancel()
        snoozeTimer = nil
        snoozedUntil = nil
        updateVisibility()
    }

    func openTask() {
        guard let model, !model.resetting else { return }
        let previous = signal
        tick()
        // A stale click can only navigate. It can never accept, run or
        // dismiss the decision that happened to be showing previously.
        if let id = previous.request, id != signal.request { return }
        navigate?(signal.page)
    }

    private func updateVisibility() {
        guard options.enabled, snoozedUntil == nil, model != nil else {
            timer?.invalidate()
            timer = nil
            screenObserver = nil
            panel?.orderOut(nil)
            panel?.contentView = nil
            panel?.close()
            panel = nil
            face = nil
            lastFrame = nil
            lastFrames = [:]
            return
        }
        if panel == nil {
            let window = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.title = "Desktop Chip"
            let view = PetFaceView()
            view.pet = self
            window.contentView = view
            face = view
            panel = window
            screenObserver = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .sink { [weak self] _ in Task { @MainActor in self?.reposition() } }
        }
        reposition()
        tick()
        panel?.orderFrontRegardless()
        if timer == nil {
            let source = Timer(timeInterval: 0.125, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.tick()
                }
            }
            source.tolerance = 0.022
            RunLoop.main.add(source, forMode: .common)
            timer = source
        }
    }

    private func screenID(_ screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    private func reposition() {
        guard let panel else { return }
        let stored = preferences?.data(forKey: Self.placementKey).flatMap { try? JSONDecoder().decode(PetPlacement.self, from: $0) }
        guard let screen = NSScreen.screens.first(where: { screenID($0) == stored?.display }) ?? panel.screen ?? NSScreen.main else { return }
        let side = options.size.side
        let area = screen.visibleFrame
        let initial = CGPoint(x: area.maxX - side - 20, y: area.minY + 16)
        let place = stored ?? PetPlacement(display: screenID(screen), origin: initial, in: area, side: side)
        panel.setFrame(CGRect(origin: place.origin(in: area, side: side), size: CGSize(width: side, height: side)),
                       display: true)
    }

    func savePosition() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let place = PetPlacement(display: screenID(screen), origin: panel.frame.origin, in: screen.visibleFrame, side: options.size.side)
        preferences?.set(try? JSONEncoder().encode(place), forKey: Self.placementKey)
        panel.setFrameOrigin(place.origin(in: screen.visibleFrame, side: options.size.side))
    }

    private func tick() {
        guard let model, let panel, let face else { return }
        let now = Date()
        if model.macPeer.connected && !model.macPeer.working && linkedRefresh == nil &&
            now.timeIntervalSince(lastRefresh) > 4 && now.timeIntervalSince(model.macPeer.receivedAt ?? .distantPast) > 3 {
            lastRefresh = now
            linkedRefresh = Task { [weak self, weak model] in
                defer { self?.linkedRefresh = nil }
                await model?.macPeer.refresh()
            }
        }
        let inputs = PetSignal.read(model, now: now)
        status.accept(inputs, sequence: status.sequence &+ 1, complete: PetTimeline.latestCompletion(model), at: now)
        if signal != status.current {
            if options.sound && status.current.state == .waiting { NSSound.beep() }
            signal = status.current
            lastFrames = [:]
            lastFrame = nil
        }
        let still = options.motion == .still || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let fps: Double = signal.state.active ? 6 : signal.state == .complete ? 4 : 2
        let frame = still ? 0 : Int(now.timeIntervalSinceReferenceDate * fps / (options.motion == .slow ? 2 : 1)) % 8
        if lastFrame != frame {
            let sprite = lastFrames[frame] ?? DesktopChipSprite(signal.state, frame: frame,
                appearance: options.appearance, personal: options.appearance == .personal ? selectedPersonal?.image : nil)
            lastFrames[frame] = sprite
            face.show(sprite, label: signal.state.rawValue)
            lastFrame = frame
        }
        if !face.dragging && !face.showingMenu {
            let outside = !face.containsPixel(panel.mouseLocationOutsideOfEventStream)
            if panel.ignoresMouseEvents != outside { panel.ignoresMouseEvents = outside }
        }
    }
}

@MainActor private final class PetFaceView: NSView {
    weak var pet: DesktopPet?
    private var sprite: DesktopChipSprite?
    private var start: NSPoint?
    private var origin: NSPoint?
    private(set) var showingMenu = false
    var dragging: Bool { start != nil }

    func show(_ sprite: DesktopChipSprite, label: String) {
        self.sprite = sprite
        if toolTip != label {
            toolTip = label
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel("Chip · \(label). Open activity.")
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        context.interpolationQuality = sprite?.prefersNearestNeighbor == true ? .none : .high
        if let image = sprite?.image { context.draw(image, in: bounds) }
        else { NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: "Chip")?.draw(in: bounds) }
    }

    func containsPixel(_ point: CGPoint) -> Bool {
        guard bounds.contains(point), let sprite else { return false }
        let x = Int(point.x * CGFloat(sprite.pixelSide) / bounds.width)
        let y = sprite.pixelSide - 1 - Int(point.y * CGFloat(sprite.pixelSide) / bounds.height)
        return sprite.opaque(x: x, y: y)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard containsPixel(event.locationInWindow), let window else { return }
        start = window.convertPoint(toScreen: event.locationInWindow)
        origin = window.frame.origin
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let origin, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        window.setFrameOrigin(NSPoint(x: origin.x + point.x - start.x, y: origin.y + point.y - start.y))
    }
    override func mouseUp(with event: NSEvent) {
        defer { start = nil; origin = nil }
        guard let start, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        if hypot(point.x - start.x, point.y - start.y) < 4 { pet?.openTask() }
        else { pet?.savePosition() }
    }
    override func accessibilityPerformPress() -> Bool { pet?.openTask(); return true }
    override func rightMouseDown(with event: NSEvent) {
        showingMenu = true
        defer { showingMenu = false }
        let menu = NSMenu()
        for (name, action) in [("Open activity", #selector(openActivity)), ("Hide for 30 minutes", #selector(snooze)),
                               ("Turn off desktop Chip", #selector(disable))] {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func openActivity() { pet?.openTask() }
    @objc private func snooze() { pet?.snooze() }
    @objc private func disable() { pet?.options.enabled = false }
}

struct PetControls: View {
    @ObservedObject var pet: DesktopPet
    @State private var error: String?
    @State private var removing: DesktopPersonalPet?
    @State private var removeAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Toggle(isOn: $pet.options.enabled) {
                Label("Show desktop Chip", systemImage: "leaf").font(.headline)
            }.toggleStyle(.switch)
            Text("Appearance").font(.headline)
            HStack(spacing: 8) {
                appearance(.pixel, subtitle: "Original dotted sprite")
                appearance(.plush, subtitle: "Soft full-body Chip")
            }
            HStack {
                Text("Personal pets").font(.headline)
                Spacer()
                Button("Import image…", action: chooseImage)
                    .buttonStyle(ActionStyle(compact: true))
                    .disabled(pet.personalIssue != nil || pet.personalPets.count >= DesktopPersonalPet.maxCount)
            }
            Text("PNG or JPEG, up to 8 MB. Your selected image is copied into this Mac’s private library; the original stays where it is. Personal pets use gentle motion and activity markers.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if !pet.personalPets.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 7)], spacing: 7) {
                    ForEach(pet.personalPets) { asset in
                        let isSelected = pet.options.appearance == .personal && pet.options.personalID == asset.id
                        VStack(alignment: .center, spacing: 5) {
                            Button { pet.selectPersonal(asset.id) } label: {
                                VStack(spacing: 5) {
                                    preview(DesktopChipSprite(.idle, frame: 0, appearance: .personal, personal: asset.image))
                                    Text(verbatim: asset.name).font(.caption.weight(.medium)).lineLimit(1)
                                    if isSelected { Label("Selected", systemImage: "checkmark.circle.fill").font(.caption2) }
                                    else { Text("Choose").font(.caption2).foregroundStyle(Color.readableSecondary) }
                                }.frame(maxWidth: .infinity).padding(7)
                            }.buttonStyle(WorkspaceButtonStyle(radius: 9))
                            Button("Remove…") { removing = asset }
                                .font(.caption2).buttonStyle(.link)
                                .accessibilityLabel("Remove " + asset.name)
                        }
                        .padding(4).background(Color.primary.opacity(isSelected ? 0.11 : 0.035), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            if pet.personalIssue != nil || !pet.personalPets.isEmpty {
                Button("Reset personal pets…") { removeAll = true }
                    .font(.caption).buttonStyle(.link)
            }
            if let message = error ?? pet.personalIssue { Text(message).font(.caption).foregroundStyle(.orange) }

            if pet.options.enabled {
                Divider()
                CompactWorkspaceTabs(label: "Desktop Chip size", options: DesktopPet.Size.allCases, selection: $pet.options.size, title: { $0.rawValue })
                CompactWorkspaceTabs(label: "Desktop Chip motion", options: DesktopPet.Motion.allCases, selection: $pet.options.motion, title: { $0.rawValue })
                Toggle("Sound when a decision is ready", isOn: $pet.options.sound)
                HStack {
                    Text("Drag Chip to move. Click to open the current activity.").font(.callout).foregroundStyle(Color.readableSecondary)
                    Spacer()
                    if pet.snoozedUntil != nil { Button("Show now") { pet.resume() }.buttonStyle(.link) }
                    else { Button("Hide for 30 min") { pet.snooze() }.buttonStyle(.link) }
                }
            }
        }
        .confirmationDialog("Remove personal pet?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { asset in
            Button("Remove " + asset.name, role: .destructive) {
                do { try pet.removePersonal(asset.id); error = nil }
                catch { self.error = error.localizedDescription }
                removing = nil
            }
        } message: { _ in Text("Only Chipmunk’s private copy is deleted. The original image is untouched.") }
        .confirmationDialog("Reset custom pets?", isPresented: $removeAll, titleVisibility: .visible) {
            Button("Remove all personal copies", role: .destructive) {
                do { try pet.resetPersonalPets(); error = nil }
                catch { self.error = error.localizedDescription }
            }
        } message: { Text("This removes the app’s private image copies and selects Plush if needed. Source images are not changed.") }
    }

    private func preview(_ sprite: DesktopChipSprite) -> some View {
        Group {
            if let bitmap = sprite.image {
                Image(decorative: bitmap, scale: 1, orientation: .up)
                    .resizable().interpolation(sprite.prefersNearestNeighbor ? .none : .high)
                    .scaledToFit()
            } else { Image(systemName: "photo").font(.title3) }
        }.frame(width: 58, height: 58).accessibilityHidden(true)
    }

    private func appearance(_ appearance: DesktopChipAppearance, subtitle: String) -> some View {
        let selected = pet.options.appearance == appearance
        return Button { pet.select(appearance) } label: {
            VStack(spacing: 4) {
                preview(DesktopChipSprite(.idle, frame: 0, appearance: appearance))
                Text(appearance.rawValue).font(.callout.weight(.semibold))
                Text(subtitle).font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(1)
                if selected { Label("Selected", systemImage: "checkmark.circle.fill").font(.caption2) }
                else { Text("Choose").font(.caption2).foregroundStyle(Color.readableSecondary) }
            }.padding(9).frame(maxWidth: .infinity)
                .background(Color.primary.opacity(selected ? 0.12 : 0.045), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Color.warmAccent.opacity(0.52) : Color.clear))
        }.buttonStyle(WorkspaceButtonStyle(radius: 11))
            .accessibilityLabel(appearance.rawValue + " desktop pet")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseImage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.png, .jpeg]
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.prompt = "Import pet"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do { try pet.importPersonal(url); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct PetMenu: View {
    @ObservedObject var pet: DesktopPet
    var body: some View {
        Toggle("Desktop Chip", isOn: $pet.options.enabled)
        if pet.options.enabled {
            if pet.snoozedUntil != nil { Button("Show desktop Chip") { pet.resume() } }
            else {
                Button("Open activity · \(pet.signal.state.rawValue)") { pet.openTask() }
                Button("Hide for 30 minutes") { pet.snooze() }
            }
        }
    }
}
