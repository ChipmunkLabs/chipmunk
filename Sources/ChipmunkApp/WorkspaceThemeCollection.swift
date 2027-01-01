import Foundation
import SwiftUI

/// Curated surfaces keep the established readable light/dark contrast
/// envelope. Arbitrary CSS, images, scripts or system appearance changes
/// are deliberately not a theme capability.
enum WorkspaceSurfaceStyle: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case studio = "Studio", paper = "Paper", slate = "Slate"
    static let storageKey = "workspaceSurfaceStyle.v1"
    var id: Self { self }
    var detail: String {
        switch self {
        case .studio: return "Balanced neutral"
        case .paper: return "Warm reading surface"
        case .slate: return "Cool, quiet workspace"
        }
    }
    func surface(dark: Bool) -> WorkspaceCustomAccent {
        switch (self, dark) {
        case (.studio, true): return .init(red: 29, green: 29, blue: 30)
        case (.studio, false): return .init(red: 252, green: 251, blue: 249)
        case (.paper, true): return .init(red: 37, green: 32, blue: 27)
        case (.paper, false): return .init(red: 253, green: 244, blue: 230)
        case (.slate, true): return .init(red: 24, green: 30, blue: 40)
        case (.slate, false): return .init(red: 240, green: 246, blue: 252)
        }
    }
}

struct WorkspaceThemeCollection: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let name: String
        let accent: String
        let surface: WorkspaceSurfaceStyle
        var palette: ThemePassport? {
            guard let color = WorkspaceCustomAccent(rawValue: accent) else { return nil }
            return try? ThemePassport(name: name, accent: color, surface: surface)
        }
    }
    static let storageKey = "workspaceThemeCollection.v1"
    static let capacity = 24
    static let maximumBytes = 48 * 1024
    private var version = 1
    private(set) var entries: [Entry] = []
    enum Issue: String, LocalizedError {
        case malformed = "Saved themes could not be opened safely. The existing data was left unchanged."
        case max = "Save up to 24 named palettes."
        case duplicate = "Choose a valid, unique palette name."
        case changed = "Saved themes or appearance changed. Review again."
        var errorDescription: String? { rawValue }
    }

    static func nameKey(_ name: String) -> String {
        ThemePassport.normalizedName(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    var valid: Bool {
        version == 1 && entries.count <= Self.capacity &&
        Set(entries.map(\.id)).count == entries.count &&
        Set(entries.map { Self.nameKey($0.name) }).count == entries.count &&
        entries.allSatisfy { entry in
            guard let palette = entry.palette else { return false }
            return palette.name == entry.name && palette.accent.rawValue == entry.accent
        }
    }
    static func decode(_ data: Data) throws -> Self {
        if data.isEmpty { return .init() }
        guard data.count <= maximumBytes, let value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.valid else { throw Issue.malformed }
        return value
    }
    func encoded() throws -> Data {
        guard valid else { throw Issue.malformed }
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let value = try encoder.encode(self)
        guard value.count <= Self.maximumBytes else { throw Issue.max }
        return value
    }
    func adding(name: String, accent: WorkspaceCustomAccent, surface: WorkspaceSurfaceStyle) throws -> Self {
        guard valid else { throw Issue.malformed }
        guard entries.count < Self.capacity else { throw Issue.max }
        let normalized = ThemePassport.normalizedName(name)
        guard ThemePassport.validName(normalized), !entries.contains(where: { Self.nameKey($0.name) == Self.nameKey(normalized) }) else {
            throw Issue.duplicate
        }
        var result = self
        result.entries.append(.init(id: UUID(), name: normalized, accent: accent.rawValue, surface: surface))
        return result
    }
    func removing(_ entry: Entry) throws -> Self {
        guard valid, entries.contains(entry) else { throw Issue.changed }
        var result = self
        result.entries.removeAll { $0.id == entry.id }
        return result
    }
}

struct ThemeCollectionSettings: View {
    let accent: WorkspaceCustomAccent
    let baseline: ThemeExchangeBaseline
    let apply: (ThemeImportReview) throws -> Void
    @AppStorage(WorkspaceThemeCollection.storageKey) private var data = Data()
    @State private var expanded = false
    @State private var name = ""
    @State private var issue: String?
    @State private var reviewing: ThemeImportReview?
    @State private var reviewBaseline: Data?
    @State private var deleteTarget: WorkspaceThemeCollection.Entry?
    @State private var deleteBaseline: Data?
    @State private var resetTarget: Data?
    private var collection: WorkspaceThemeCollection? { try? WorkspaceThemeCollection.decode(data) }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Save reusable colors and curated surfaces locally. Theme files and presets contain no code, credentials, chat history or tool permissions.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                if let collection {
                    HStack {
                        TextField("Palette name", text: $name).workspaceField().accessibilityLabel("Name new saved palette")
                        Button("Save custom palette") {
                            do {
                                let current = try WorkspaceThemeCollection.decode(data)
                                let next = try current.adding(name: name, accent: accent, surface: baseline.surface)
                                data = try next.encoded(); name = ""; issue = nil
                            } catch { issue = error.localizedDescription }
                        }.buttonStyle(ActionStyle(.secondary, compact: true))
                        .disabled(!ThemePassport.validName(name) || collection.entries.count >= WorkspaceThemeCollection.capacity)
                    }
                    Text("\(collection.entries.count) of \(WorkspaceThemeCollection.capacity) palettes")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    if collection.entries.isEmpty {
                        Text("No saved palettes yet. Save this custom accent and the current workspace surface to switch back easily.")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    ForEach(collection.entries) { item in
                        if let palette = item.palette {
                            HStack(spacing: 8) {
                                Circle().fill(palette.accent.color).frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: item.name).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(item.accent + " · " + item.surface.rawValue).font(.caption).foregroundStyle(Color.readableSecondary)
                                }
                                Spacer()
                                Button("Review & use") {
                                    reviewBaseline = data
                                    reviewing = ThemeImportReview(passport: palette, baseline: baseline)
                                }.buttonStyle(ActionStyle(.secondary, compact: true))
                                Button { deleteTarget = item; deleteBaseline = data } label: { Image(systemName: "trash") }
                                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Remove saved palette " + item.name)
                            }.padding(6)
                        }
                    }
                } else {
                    Label(WorkspaceThemeCollection.Issue.malformed.localizedDescription, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Color.warmAccent)
                    Button("Reset unreadable palette collection…", role: .destructive) { resetTarget = data }
                        .buttonStyle(ActionStyle(.danger, compact: true))
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(Color.warmAccent) }
            }.padding(.top, 7)
        } label: { Text("Saved theme palettes").font(.callout.weight(.medium)) }
        .sheet(item: $reviewing) { review in
            ThemeImportSheet(review: review) { current in
                guard reviewBaseline == data else { throw WorkspaceThemeCollection.Issue.changed }
                try apply(current)
            }
        }
        .confirmationDialog("Remove the selected saved palette?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil; deleteBaseline = nil } })) {
            Button("Remove palette", role: .destructive) {
                guard let target = deleteTarget, let collection, deleteBaseline == data else { issue = WorkspaceThemeCollection.Issue.changed.localizedDescription; return }
                do { data = try collection.removing(target).encoded(); issue = nil }
                catch { issue = error.localizedDescription }
                deleteTarget = nil; deleteBaseline = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil; deleteBaseline = nil }
        } message: { Text("The active accent and surface stay unchanged.") }
        .confirmationDialog("Reset unreadable saved palettes?", isPresented: Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } })) {
            Button("Remove unreadable palette data", role: .destructive) {
                guard resetTarget == data, collection == nil else { issue = WorkspaceThemeCollection.Issue.changed.localizedDescription; return }
                data = Data(); resetTarget = nil; issue = nil
            }
            Button("Cancel", role: .cancel) { resetTarget = nil }
        } message: { Text("Only this local palette collection is removed. No other appearance setting or library data changes.") }
    }
}
