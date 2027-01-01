import SwiftUI
import ChipmunkCore

enum WorkspaceAppearance: String, CaseIterable {
    case system = "System", light = "Light", dark = "Dark"

    /// Apply one app-wide override, including inactive windows. Clearing it
    /// restores live system appearance changes without reopening the window.
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// An opaque sRGB color, stored canonically as #RRGGBB. Never persist
/// platform Color descriptions, dynamic/system colors, or arbitrary blobs.
struct WorkspaceCustomAccent: RawRepresentable, Hashable, Sendable {
    static let storageKey = "accentThemeCustom"
    static let storageNameKey = "accentThemeCustomName"
    static let initial = WorkspaceCustomAccent(red: 92, green: 117, blue: 219)
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red; self.green = green; self.blue = blue
    }

    init?(rawValue: String) {
        let digits = Array(rawValue.utf8)
        guard digits.count == 7, digits.first == 35,
              digits.dropFirst().allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let value = UInt32(rawValue.dropFirst(), radix: 16) else { return nil }
        self.init(red: UInt8((value >> 16) & 255), green: UInt8((value >> 8) & 255), blue: UInt8(value & 255))
    }

    var rawValue: String { String(format: "#%02X%02X%02X", Int(red), Int(green), Int(blue)) }

    @MainActor init?(color: Color) {
        // ColorPicker may yield Display P3 or extended values. Convert to
        // standard sRGB and normalize the displayed components, without alpha.
        guard let color = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let components = [color.redComponent, color.greenComponent, color.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8((min(1, max(0, value)) * 255).rounded()) }
        self.init(red: byte(components[0]), green: byte(components[1]), blue: byte(components[2]))
    }

    var color: Color {
        Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }

    private var luminance: Double {
        func linear(_ component: UInt8) -> Double {
            let x = Double(component) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(with other: Self) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private func blended(toward target: Self, step: Int) -> Self {
        func mix(_ from: UInt8, _ to: UInt8) -> UInt8 {
            UInt8((Double(from) + Double(Int(to) - Int(from)) * Double(step) / 255).rounded())
        }
        return Self(red: mix(red, target.red), green: mix(green, target.green), blue: mix(blue, target.blue))
    }

    /// Keep the saved color intact. Adapt only its displayed accent to meet
    /// 4.5:1 against conservative representative dark/light surfaces.
    func readable(dark: Bool) -> Self {
        let backdrop = Self.referenceSurface(dark: dark)
        if contrast(with: backdrop) >= 4.5 { return self }
        let target = dark ? Self(red: 255, green: 255, blue: 255) : Self(red: 0, green: 0, blue: 0)
        var low = 1, high = 255
        while low < high {
            let middle = (low + high) / 2
            if blended(toward: target, step: middle).contrast(with: backdrop) >= 4.5 { high = middle }
            else { low = middle + 1 }
        }
        return blended(toward: target, step: low)
    }

    static func referenceSurface(dark: Bool) -> Self {
        dark ? Self(red: 46, green: 46, blue: 46) : Self(red: 237, green: 237, blue: 237)
    }

    var prefersDarkInk: Bool {
        contrast(with: Self(red: 0, green: 0, blue: 0)) >= contrast(with: Self(red: 255, green: 255, blue: 255))
    }

    var adaptiveColor: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let readable = self.readable(dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            return NSColor(srgbRed: CGFloat(readable.red) / 255, green: CGFloat(readable.green) / 255,
                           blue: CGFloat(readable.blue) / 255, alpha: 1)
        })
    }
}

/// Retain the original preference key/string representation for built-ins;
/// a custom theme encodes its selected color in the same AppStorage value.
enum WorkspaceTheme: RawRepresentable, CaseIterable, Hashable {
    case chipmunk, claude, chatGPT, cursor, custom(WorkspaceCustomAccent)

    static let allCases: [Self] = [.chipmunk, .claude, .chatGPT, .cursor]

    init?(rawValue: String) {
        switch rawValue {
        case "Chipmunk": self = .chipmunk
        case "Claude": self = .claude
        case "ChatGPT": self = .chatGPT
        case "Cursor": self = .cursor
        default:
            guard rawValue.hasPrefix("Custom:"),
                  let color = WorkspaceCustomAccent(rawValue: String(rawValue.dropFirst("Custom:".count))) else { return nil }
            self = .custom(color)
        }
    }

    var rawValue: String {
        switch self {
        case .chipmunk: return "Chipmunk"
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        case .cursor: return "Cursor"
        case .custom(let color): return "Custom:" + color.rawValue
        }
    }

    var customAccent: WorkspaceCustomAccent? {
        if case let .custom(color) = self { return color }; return nil
    }

    var color: Color {
        switch self {
        case .chipmunk: return .warmAccent
        case .claude: return Color(red: 0.83, green: 0.45, blue: 0.32)
        case .chatGPT: return Color(nsColor: .labelColor)
        case .cursor: return Color(red: 0.47, green: 0.49, blue: 0.94)
        case .custom(let color): return color.adaptiveColor
        }
    }

    var tint: Color { self == .chipmunk ? .blue : color }

    func customControlInk(dark: Bool) -> Color {
        customAccent?.readable(dark: dark).prefersDarkInk == true ? .black : .white
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = WorkspaceTheme.chipmunk
}

extension EnvironmentValues {
    var workspaceTheme: WorkspaceTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General", appearance = "Appearance", sidebar = "Sidebar", companion = "Menu bar & Chip", codeWorkspace = "Code workspace"
    case api = "Local models", cloud = "Cloud models", usage = "Usage & limits", privacy = "Privacy & access"
    case storage = "Storage", reset = "Data & backup", help = "Help & shortcuts"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .sidebar: return "sidebar.left"
        case .companion: return "menubar.rectangle"
        case .codeWorkspace: return "chevron.left.forwardslash.chevron.right"
        case .api: return "server.rack"
        case .cloud: return "cloud"
        case .usage: return "chart.bar.xaxis"
        case .privacy: return "lock.shield"
        case .storage: return "internaldrive"
        case .reset: return "externaldrive"
        case .help: return "questionmark.circle"
        }
    }
    var detail: String {
        switch self {
        case .general: return "Make everyday conversations work the way you like."
        case .appearance: return "Personalize colors, appearance and app artwork."
        case .sidebar: return "Choose what appears in the workspace and set its order."
        case .companion: return "Manage the menu bar shortcut and optional floating desktop Chip."
        case .codeWorkspace: return "Customize project source reading, working-copy editing and understand check safety."
        case .api: return "Use Apple Intelligence or connect your own local model server."
        case .cloud: return "Set up optional providers and review individual external requests."
        case .usage: return "See recorded usage and manage your local request limit."
        case .privacy: return "Understand what leaves this Mac, and review connection and project permissions."
        case .storage: return "Check library size, optimize eligible history and inspect retained replies."
        case .reset: return "Manage backups, library locations, restore and destructive reset."
        case .help: return "Find common actions, keyboard shortcuts, version and manual software updates."
        }
    }
    var keywords: String {
        switch self {
        case .general: return "chat composer enter keyboard shortcut return send startup scroll follow reply text response style"
        case .appearance: return "dark light system theme accent custom color picker hex RGB logo icon seasonal holiday colors import export chiptheme palette saved surface paper slate share"
        case .sidebar: return "navigation pin unpin More reorder tools hide show customize"
        case .companion: return "menu bar desktop floating pet Chip quiet motion snooze"
        case .codeWorkspace: return "code editor source font text size lexical syntax colors line numbers gutter indent tab spaces working copy undo redo trusted sandbox restricted Python tests"
        case .api: return "Apple Intelligence Foundation Models oMLX Ollama LM Studio API local endpoint key server model picker"
        case .cloud: return "OpenAI Claude Anthropic ChatGPT billing accounts paid API key"
        case .usage: return "stats tokens requests daily quota cap rolling count limit rate free cost"
        case .privacy: return "permission grant access plugin GitHub Gmail pairing paired Mac Link device schedule project write consent"
        case .storage: return "disk free space cleanup optimize optimization old scheduled results artifact versions size library reply recovery checkpoint quarantine interrupted partial large chats"
        case .reset: return "restore import export backup erase reset data delete switch library"
        case .help: return "about version help keyboard shortcuts documentation support commands getting started updates GitHub release"
        }
    }
    static func matches(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return allCases.filter { section in
            let haystack = [section.rawValue, section.detail, section.keywords].joined(separator: " ")
            return words.allSatisfy { haystack.localizedStandardContains($0) }
        }
    }
    static let groups: [(String, [Self])] = [
        ("Workspace", [.general, .appearance, .codeWorkspace, .sidebar, .companion]),
        ("Models & access", [.api, .cloud, .usage, .privacy]),
        ("Library", [.storage, .reset]),
        ("Support", [.help])
    ]
}

struct WorkspaceSettings: View {
    @ObservedObject var model: ChatViewModel
    @Binding var appearance: WorkspaceAppearance
    @Binding var theme: WorkspaceTheme
    @Binding var automatic: Bool
    @Binding var manual: WorkspaceLogo
    let back: () -> Void
    var origin = WorkspacePage.chat
    var preferredSection: SettingsSection? = nil
    @State private var pane = SettingsSection.general
    @State private var query = ""

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 730
            let compact = bounds.size.height < 660
            HStack(spacing: 0) {
                if wide {
                    navigation
                    Divider().ignoresSafeArea()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if !wide {
                            HStack {
                                ChipmunkMark(size: 28)
                                Text("Settings").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                Spacer()
                                backButton
                            }
                            searchField
                            WorkspaceChoice(label: "Settings category", icon: pane.symbol, values: SettingsSection.matches(query),
                                            selection: $pane, title: { $0.rawValue }, summary: { $0.detail })
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 12) {
                                Image(systemName: pane.symbol).font(.system(size: 21, weight: .medium))
                                    .foregroundStyle(theme.customAccent != nil ? theme.color : Color.warmAccent).frame(width: 42, height: 42)
                                    .background((theme.customAccent != nil ? theme.color : Color.warmAccent).opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                                    .accessibilityHidden(true)
                                Text(pane.rawValue).font(.system(size: compact ? 25 : 29, weight: .semibold))
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Text(pane.detail).font(.callout).foregroundStyle(Color.readableSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        settingsContent(compact: compact).id(pane)
                    }
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(.horizontal, wide ? 34 : 18).padding(.vertical, compact ? 20 : 30)
                    .frame(maxWidth: .infinity)
                }
                .id(pane)
            }
        }
        .onAppear {
            if let preferredSection { pane = preferredSection }
            else if origin == .stats { pane = .usage }
            else if origin != .chat { pane = .api }
        }
        .onChange(of: preferredSection) { if let section = $0 { pane = section } }
    }

    @ViewBuilder private func settingsContent(compact: Bool) -> some View {
        switch pane {
        case .general: GeneralWorkspaceSettings(model: model)
        case .codeWorkspace: CodingWorkspaceSettings(enabled: !model.resetting && !model.changingProvider)
        case .api: LocalAPISettings(model: model).id(model.resetEpoch)
        case .cloud: CloudSettings(model: model, accounts: model.accounts).id(model.resetEpoch)
        case .appearance:
            AppearanceSettings(appearance: $appearance, theme: $theme, automatic: $automatic, manual: $manual,
                               compact: compact, libraries: model.libraries)
        case .sidebar: SidebarWorkspaceSettings()
        case .companion: CompanionWorkspaceSettings(pet: model.pet)
        case .usage: UsageWorkspaceSettings(model: model, ledger: model.usage)
        case .privacy: PrivacyWorkspaceSettings(model: model)
        case .storage:
            if let libraries = model.libraries {
                StorageSettings(model: model, libraries: libraries, schedule: model.schedule).id(model.resetEpoch)
            } else {
                Text("This isolated workspace has no persistent library storage.").foregroundStyle(Color.readableSecondary)
            }
        case .reset: ResetSettings(model: model)
        case .help: HelpWorkspaceSettings(model: model)
        }
    }

    private var backButton: some View {
        BackToChat(action: back, title: origin == .chat ? "Back to chat" : "Back to \(origin.rawValue)")
            .foregroundStyle(Color.readableSecondary)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.readableSecondary).accessibilityHidden(true)
            TextField("Find a setting…", text: $query).textFieldStyle(.plain)
                .accessibilityLabel("Search settings")
                .accessibilityIdentifier("settings-search")
                .onSubmit { if let match = SettingsSection.matches(query).first { pane = match } }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.font(.system(size: 13)).padding(9)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 10) {
            backButton
            HStack(spacing: 9) {
                ChipmunkMark(size: 27)
                Text("Settings").font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
            }.padding(.horizontal, 7).padding(.top, 8)
            searchField
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    let matches = SettingsSection.matches(query)
                    if matches.isEmpty {
                        Text("No matching settings. Try a shorter search.").font(.callout)
                            .foregroundStyle(Color.readableSecondary).padding(7)
                    }
                    ForEach(SettingsSection.groups, id: \.0) { name, values in
                        let shown = values.filter { matches.contains($0) }
                        if !shown.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
                                    .padding(.leading, 9).padding(.bottom, 3)
                                ForEach(shown) { item in
                                    Button { pane = item; query = "" } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: item.symbol).font(.system(size: 14, weight: .medium)).frame(width: 18)
                                            Text(item.rawValue).lineLimit(1)
                                            Spacer(minLength: 0)
                                        }
                                        .font(.system(size: 13, weight: item == pane ? .semibold : .regular))
                                        .padding(.horizontal, 10).frame(height: 32)
                                        .background(Color.primary.opacity(item == pane ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }.buttonStyle(WorkspaceButtonStyle(radius: 8))
                                        .accessibilityIdentifier("settings-section-\(item)")
                                        .accessibilityAddTraits(item == pane ? .isSelected : [])
                                }
                            }
                        }
                    }
                }.padding(.vertical, 3)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Circle().fill(Color.green.opacity(0.8)).frame(width: 7, height: 7)
                Text("Local-first workspace").font(.caption).foregroundStyle(Color.readableSecondary)
                Spacer(minLength: 0)
            }.padding(.horizontal, 8)
                .accessibilityLabel("Local-first workspace; optional connections have separate access")
        }
        .disabled(model.resetting || model.changingProvider)
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
        .frame(width: 221)
        .background(.regularMaterial, ignoresSafeAreaEdges: .vertical)
    }
}

private struct AppearanceSettings: View {
    @Binding var appearance: WorkspaceAppearance
    @Binding var theme: WorkspaceTheme
    @Binding var automatic: Bool
    @Binding var manual: WorkspaceLogo
    let compact: Bool
    var libraries: LibraryLocations? = nil
    @Environment(\.workspaceLogo) private var activeLogo

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 20) {
            HStack(spacing: 10) {
                ForEach(WorkspaceAppearance.allCases, id: \.self) { mode in
                    choice(mode.rawValue, selected: appearance == mode, select: { appearance = mode }) {
                        VStack(spacing: 9) {
                            ModePreview(mode: mode).frame(height: compact ? 46 : 64)
                            Text(mode.rawValue).font(.system(size: 13, weight: .medium))
                        }
                        .padding(10)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Accent theme").font(.headline)
                HStack(spacing: 10) {
                    ForEach(WorkspaceTheme.allCases, id: \.self) { option in
                        choice(option.rawValue, selected: theme == option, select: { theme = option }) {
                            HStack(spacing: 7) {
                                Circle().fill(option.color).frame(width: 13, height: 13)
                                Text(option.rawValue).lineLimit(1)
                            }
                            .frame(height: 38)
                        }
                    }
                }
                CustomAccentSettings(theme: $theme, libraries: libraries)
            }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("App logo").font(.headline)
                        Text(automatic ? "Showing \(activeLogo.name) · Pick a logo to turn off auto-switching."
                                       : "Used in Chipmunk and the Dock.")
                            .font(.callout).foregroundStyle(Color.readableSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 14)
                    Toggle("Auto-switch for holidays", isOn: $automatic)
                        .toggleStyle(.switch)
                        .help("Automatically switch logos on holidays using your Mac’s local date.")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(WorkspaceLogo.allCases, id: \.self) { logo in
                        choice(logo.name, selected: activeLogo == logo, select: {
                            manual = logo
                            automatic = false
                        }) {
                            VStack(spacing: compact ? 6 : 9) {
                                ChipmunkMark(size: compact ? 46 : 56, logo: logo)
                                Text(logo.name).lineLimit(1).minimumScaleFactor(0.85)
                            }
                            .padding(.vertical, compact ? 9 : 14)
                        }
                    }
                }
            }
        }
        .padding(.top, compact ? 2 : 12)
    }

    private func choice<Content: View>(_ name: String, selected: Bool, select: @escaping () -> Void,
                                        @ViewBuilder label: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button(action: select) {
            label()
                .frame(maxWidth: .infinity)
                .background(selected ? theme.color.opacity(0.07) : Color.primary.opacity(0.022), in: shape)
                .overlay(shape.strokeBorder(selected ? theme.color : Color.primary.opacity(0.11),
                                            lineWidth: selected ? 1.8 : 1))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 12))
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The remembered custom RGB value survives switching to a preset; choosing
/// a new color explicitly activates Custom. No global system setting changes.
struct CustomAccentSettings: View {
    @Binding var theme: WorkspaceTheme
    var libraries: LibraryLocations? = nil
    @AppStorage(WorkspaceCustomAccent.storageKey) private var remembered = WorkspaceCustomAccent.initial.rawValue
    @AppStorage(WorkspaceCustomAccent.storageNameKey) private var rememberedName = ThemePassport.defaultName
    @AppStorage(WorkspaceSurfaceStyle.storageKey) private var surface = WorkspaceSurfaceStyle.studio
    @State private var hex = ""
    @FocusState private var hexFocused: Bool

    private var accent: WorkspaceCustomAccent {
        theme.customAccent ?? WorkspaceCustomAccent(rawValue: remembered) ?? .initial
    }

    private var exchangeBaseline: ThemeExchangeBaseline {
        .init(theme: theme, remembered: remembered, name: rememberedName, surface: surface)
    }

    private var visibleName: String {
        ThemePassport.validName(rememberedName) ? rememberedName : ThemePassport.defaultName
    }

    private var proposed: WorkspaceCustomAccent? {
        WorkspaceCustomAccent(rawValue: hex.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var selection: Binding<Color> {
        Binding(get: { accent.color }, set: { color in
            if let color = WorkspaceCustomAccent(color: color) { apply(color) }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                ColorPicker("Custom accent color", selection: selection, supportsOpacity: false)
                    .labelsHidden().accessibilityLabel("Choose custom accent color")
                VStack(alignment: .leading, spacing: 2) {
                    Text(visibleName).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(theme.customAccent == nil ? "Saved color · not active" : "Custom accent is active")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 4)
                if theme.customAccent == nil {
                    Button("Use custom") { apply(accent) }.buttonStyle(ActionStyle(.secondary, compact: true))
                } else {
                    Button("Restore Chipmunk") { theme = .chipmunk }.buttonStyle(ActionStyle(.quiet, compact: true))
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { hexEditor; Spacer(minLength: 6); previews }
                VStack(alignment: .leading, spacing: 9) { hexEditor; previews }
            }
            if !hex.isEmpty && proposed == nil {
                Text("Enter # followed by six hexadecimal digits.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("Choose any opaque color. Its displayed accent adjusts in light and dark to maintain readability. Your original color is preserved.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Workspace surface").font(.callout.weight(.medium))
            CompactWorkspaceTabs(label: "Workspace surface", options: WorkspaceSurfaceStyle.allCases, selection: $surface, title: { $0.rawValue })
            Text(surface.detail + " · applies to Chipmunk only, in light and dark mode.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Divider()
            ThemeCollectionSettings(accent: accent, baseline: exchangeBaseline, apply: applyReview)
            ThemeExchangeControls(accent: accent, baseline: exchangeBaseline, libraries: libraries, apply: applyReview)
        }
        .padding(13)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
        .onAppear {
            if let active = theme.customAccent, remembered != active.rawValue {
                remembered = active.rawValue
                rememberedName = ThemePassport.defaultName
            }
            hex = accent.rawValue
        }
        .onChange(of: theme) { value in
            if let active = value.customAccent, remembered != active.rawValue {
                remembered = active.rawValue
                rememberedName = ThemePassport.defaultName
            }
            if !hexFocused { hex = accent.rawValue }
        }
        .onChange(of: remembered) { _ in
            if !hexFocused { hex = accent.rawValue }
        }
    }

    private var hexEditor: some View {
        HStack(spacing: 8) {
            TextField("#RRGGBB", text: $hex).font(.system(.callout, design: .monospaced))
                .focused($hexFocused).workspaceField(focused: hexFocused).frame(width: 113)
                .accessibilityLabel("Custom accent hex color")
                .onSubmit { if let proposed { apply(proposed) } }
            Button("Apply color") { if let proposed { apply(proposed) } }
                .buttonStyle(ActionStyle(.secondary, compact: true)).disabled(proposed == nil)
        }
    }

    private var previews: some View {
        HStack(spacing: 7) {
            swatch(dark: false)
            swatch(dark: true)
        }.fixedSize()
    }

    private func swatch(dark: Bool) -> some View {
        let sample = accent.readable(dark: dark)
        return HStack(spacing: 4) {
            Text("Aa").font(.caption.weight(.semibold)).foregroundStyle(sample.color)
            Circle().fill(sample.color).frame(width: 10, height: 10)
        }
        .padding(.horizontal, 8).frame(height: 27)
        .background(WorkspaceCustomAccent.referenceSurface(dark: dark).color, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.14)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(dark ? "Dark" : "Light") accent preview, \(sample.rawValue)")
    }

    private func applyReview(_ review: ThemeImportReview) throws {
        let next = try review.applied(to: exchangeBaseline)
        remembered = next.remembered; rememberedName = next.name
        surface = next.surface; theme = next.theme; hex = next.remembered
    }

    private func apply(_ value: WorkspaceCustomAccent) {
        if remembered != value.rawValue { rememberedName = ThemePassport.defaultName }
        remembered = value.rawValue
        theme = .custom(value)
        hex = value.rawValue
    }
}

/// Small live previews use the current accent without changing the window.
private struct ModePreview: View {
    let mode: WorkspaceAppearance
    @Environment(\.workspaceTheme) private var theme

    var body: some View {
        ZStack {
            preview(dark: mode == .dark)
            if mode == .system {
                preview(dark: true)
                    .mask(HStack(spacing: 0) { Color.clear; Color.black })
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityHidden(true)
    }

    private func preview(dark: Bool) -> some View {
        HStack(spacing: 0) {
            Color.primary.opacity(0.07).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(theme.color).frame(width: 42, height: 9)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Capsule().fill(Color.primary.opacity(0.3)).frame(height: 4)
                Capsule().fill(Color.primary.opacity(0.18)).frame(width: 48, height: 4)
            }
            .padding(.horizontal, 12)
        }
        .background(dark ? Color(white: 0.14) : .white)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

enum LocalServerPreset: String, CaseIterable {
    case omlx = "oMLX", ollama = "Ollama", lmStudio = "LM Studio"
    var address: String {
        let port = self == .omlx ? 8000 : self == .ollama ? 11434 : 1234
        return "http://127.0.0.1:\(port)/v1"
    }
}

struct LocalAPISettings: View {
    @ObservedObject var model: ChatViewModel
    @State private var useApple = false
    @State private var address = ""
    @State private var apiKey = ""
    @State private var folder: URL?
    @State private var picking = false
    @State private var diagnosing = false
    @State private var discoveringLocal = false

    private var parsed: LocalAPIEndpoint? { useApple ? .onDevice : LocalAPIEndpoint(address) }
    private var sameEndpoint: Bool { parsed != nil && parsed == model.endpoint }
    private var returningToSavedLocal: Bool {
        !useApple && model.endpoint?.isOnDevice == true && parsed != nil && parsed == model.savedLocalEndpoint
    }
    private var busy: Bool {
        model.isGenerating || model.discoveringModels || model.changingProvider || model.resetting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Local provider").font(.headline)
                Spacer()
                Button("Find servers…") { discoveringLocal = true }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
                    .help("Explicitly check common loopback model-list addresses")
                Button("Diagnostics…") { diagnosing = true }
                    .buttonStyle(ActionStyle(.secondary, compact: true))
                    .help("Inspect the configured local route and copy a redacted support report")
                if model.endpoint != nil {
                    Button("Disconnect") { connect(nil) }.buttonStyle(ActionStyle(compact: true))
                        .help("Forget the endpoint and its API key. Keep all chats.")
                }
            }
            CompactWorkspaceTabs(label: "Local provider", options: [false, true], selection: $useApple,
                          title: { $0 ? "Apple Intelligence" : "Local server" },
                          symbol: { $0 ? "apple.logo" : "server.rack" })
                .onChange(of: useApple) { _ in
                    apiKey = ""
                    folder = sameEndpoint ? model.keyFile?.directory : nil
                }
            if model.endpoint != nil && (!model.chip.messages.isEmpty || model.chip.hasDraft) {
                Text("Chip conversations and drafts are saved separately for each provider on this Mac.")
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if useApple {
                Label(AppleOnDevice.available ? "Available on this Mac" : "On-device model unavailable",
                      systemImage: AppleOnDevice.available ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.headline).padding(.top, 7)
                Text(AppleOnDevice.available ? "Use Apple’s built-in language model for free on-device inference, without a server or key. Best for short conversations and small edits; context and device limits apply."
                     : AppleOnDevice.Issue.unavailable.localizedDescription)
                    .foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            } else { networkFields }
            Spacer(minLength: 0)
            Divider()
            HStack {
                status
                Spacer(minLength: 6)
                Button(useApple ? (sameEndpoint ? "Check availability" : "Use Apple Intelligence") : sameEndpoint && apiKey.isEmpty ? "Refresh models" : returningToSavedLocal && apiKey.isEmpty && folder == nil ? "Return to local server" : "Save and connect") {
                    connect(parsed, key: useApple || apiKey.isEmpty ? nil : apiKey)
                }
                .keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                .disabled(parsed == nil || (useApple && !AppleOnDevice.available && !sameEndpoint) || (sameEndpoint && model.hasAPIKey && apiKey.isEmpty && folder != model.keyFile?.directory))
            }.frame(minHeight: 36)
        }
        .padding(.vertical, 20)
        .disabled(busy)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if let url = try? result.get() { folder = url }
        }
        .sheet(isPresented: $diagnosing) { LocalModelDiagnosticsSheet(model: model) }
        .sheet(isPresented: $discoveringLocal) {
            LocalServerDiscoveryView(selectionLabel: { _ in "Use address" }, select: { result in
                useApple = false; address = result.address
            })
        }
        .onAppear { load() }
        .onDisappear { apiKey = "" }
    }

    private func load() {
        useApple = model.endpoint?.isOnDevice == true
        address = useApple ? model.savedLocalEndpoint?.url.absoluteString ?? "" : model.endpoint?.url.absoluteString ?? ""
        folder = useApple ? nil : model.keyFile?.directory
    }

    @ViewBuilder private var networkFields: some View {
        HStack(spacing: 6) {
            ForEach(LocalServerPreset.allCases, id: \.self) { source in
                Button(source.rawValue) { address = source.address }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).help(source.address)
            }
        }
        TextField("http://localhost:1234/v1", text: $address)
            .workspaceField().accessibilityLabel("API base URL")
            .onChange(of: address) { _ in
                apiKey = ""
                folder = sameEndpoint ? model.keyFile?.directory : nil
            }
        if let parsed {
            Text(verbatim: parsed.url.absoluteString)
                .font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                .help(parsed.url.absoluteString)
        } else {
            Text("OpenAI-compatible server on localhost, 127.0.0.1 or [::1]. A bare address uses /v1.")
                .font(.callout).foregroundStyle(Color.readableSecondary)
        }
        Divider().padding(.vertical, 3)
        HStack {
            Text("API key").font(.headline)
            Text("Optional").foregroundStyle(.secondary)
            Spacer()
            if sameEndpoint && model.hasAPIKey {
                Button("Forget key") { connect(parsed, key: "") }.buttonStyle(ActionStyle(compact: true))
            }
        }
        if returningToSavedLocal {
            Text("Return to your previous server without re-entering its existing key. Enter a replacement only if needed.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }
        SecureField(sameEndpoint && model.hasAPIKey ? "Key configured · Enter a replacement" : "Enter your API key", text: $apiKey)
            .workspaceField().accessibilityLabel("API key")
            .disabled(parsed == nil)
        HStack {
            if model.libraries?.isTemporary != true {
                Button(folder == nil ? "Choose save folder…" : "Change folder…") { picking = true }
                    .buttonStyle(ActionStyle(compact: true))
                    .disabled(parsed == nil)
            }
            if let folder {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                Spacer()
                Button { self.folder = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Use only for this session")
            } else {
                Text("In memory only").foregroundStyle(.secondary)
            }
        }
        Group {
            if sameEndpoint && model.hasAPIKey && folder != model.keyFile?.directory && apiKey.isEmpty {
                Text("Re-enter the key to change how it’s saved.")
            } else if folder == nil {
                Text("Without a save folder, the key is forgotten when you disconnect or quit.")
            } else {
                Text("Chipmunk encrypts the key in this folder and keeps the encryption key in macOS Keychain.")
            }
        }
        .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func connect(_ endpoint: LocalAPIEndpoint?, key: String? = nil) {
        let destination = folder
        apiKey = ""
        Task {
            if endpoint?.isOnDevice == true {
                if model.endpoint?.isOnDevice == true { await model.refreshConnection() }
                else { await model.chooseAppleModel(forChip: false) }
            } else if model.endpoint?.isOnDevice == true, let endpoint, endpoint == model.savedLocalEndpoint,
                      key == nil, destination == nil {
                await model.chooseSavedLocalProvider()
            } else {
                await model.applyEndpoint(endpoint, apiKey: key, saveIn: destination)
            }
            if model.credentialIssue == nil {
                load()
            }
        }
    }

    @ViewBuilder private var status: some View {
        if model.isGenerating {
            Text("Finish or stop the reply before switching.")
        } else if model.discoveringModels || model.changingProvider {
            ProgressView().controlSize(.small)
            Text("Connecting…")
        } else if let issue = model.credentialIssue {
            Text(issue).font(.caption).foregroundStyle(.red).help(issue)
        } else if sameEndpoint {
            if let notice = model.errorNotice, notice.action == .retryConnection {
                Text(notice.message).font(.caption).lineLimit(3).help(notice.message)
            } else if model.connection.isConnected {
                Label(model.models.isEmpty ? "Connected · No models found" : "\(model.models.count) available", systemImage: "checkmark.circle")
            } else {
                Text("No connection")
            }
        }
    }
}

private struct ResetSettings: View {
    @ObservedObject var model: ChatViewModel
    @State private var confirming = false
    @State private var confirmation = ""
    @State private var result = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let libraries = model.libraries {
                if libraries.isTemporary {
                    Label("Temporary library", systemImage: "clock").font(.headline)
                    Text("Quitting normally removes this separate library. Files you export or edit elsewhere will stay on disk.")
                } else {
                    LibrarySettings(model: model, libraries: libraries)
                }
                Divider().padding(.vertical, 6)
            }
            Label("Reset this library", systemImage: "trash").font(.headline)
            Text("Delete this library’s chats, Chip and MiniChip histories, reviews, artifacts, scheduled tasks, results, drafts and project assignments. Clear shared settings and saved keys, disconnect accounts and restore the original appearance.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Other libraries, exported backups and project files stay intact. Active Mac links will disconnect.")
                .foregroundStyle(Color.readableSecondary)
            Divider()
            if !model.canReset {
                Text("Finish the current operation before resetting.").font(.callout)
            }
            Button("Reset this library…", role: .destructive) {
                confirmation = ""
                result = ""
                confirming = true
            }.buttonStyle(ActionStyle(.danger)).disabled(!model.canReset)
            Text(result).font(.callout)
            Spacer()
        }
        .padding(.vertical, 22)
        .sheet(isPresented: $confirming) {
            VStack(alignment: .leading, spacing: 14) {
                SheetHeading(icon: "exclamationmark.triangle", title: "Reset this library?")
                if let libraries = model.libraries {
                    Text(libraries.isTemporary ? "Temporary library" : libraries.label(libraries.active))
                        .font(.headline)
                }
                Text("This permanently deletes this library’s data and clears shared settings and saved keys. Other libraries and backups stay intact. Type RESET to confirm.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("RESET", text: $confirmation).workspaceField()
                HStack {
                    Spacer()
                    Button("Cancel") { confirming = false }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    Button("Delete and reset", role: .destructive) {
                        Task {
                            do {
                                try await model.fullReset()
                                WorkspaceAppearance.system.apply()
                                result = "This library and its settings have been reset."
                            } catch {
                                result = "Reset didn’t finish. \(error.localizedDescription)"
                            }
                            confirmation = ""
                            confirming = false
                        }
                    }
                    .buttonStyle(ActionStyle(.danger)).disabled(confirmation != "RESET" || !model.canReset)
                }
            }
            .padding(22).frame(width: 380)
            .disabled(model.resetting)
            .interactiveDismissDisabled(model.resetting)
        }
    }
}
