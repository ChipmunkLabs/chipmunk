import AppKit
import CoreFoundation
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A small, named, data-only portable accent theme. It deliberately contains
/// no scripts, paths, URLs, permissions, accounts or global appearance mode.
struct ThemePassport: Equatable, Sendable {
    static let identifier = "chipmunk-accent-theme"
    static let maximum = 4 * 1024
    static let defaultName = "Custom accent"
    static var contentType: UTType { UTType(filenameExtension: "chiptheme") ?? .data }

    enum Issue: String, LocalizedError {
        case format = "Choose a valid data-only .chiptheme file. Only a theme name, an opaque sRGB accent and an optional curated workspace surface are supported."
        case size = "Theme files are limited to 4 KB."
        case file = "Choose a regular .chiptheme file without symbolic links."
        case changed = "Appearance changed while the preview was open. Import the theme again to review it."
        var errorDescription: String? { rawValue }
    }

    let name: String
    let accent: WorkspaceCustomAccent
    let surface: WorkspaceSurfaceStyle?

    static func normalizedName(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func validName(_ value: String) -> Bool {
        let name = normalizedName(value)
        return !name.isEmpty && name.count <= 80 && name.utf8.count <= 256
            && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .format }
    }

    init(name: String, accent: WorkspaceCustomAccent, surface: WorkspaceSurfaceStyle? = nil) throws {
        guard Self.validName(name) else { throw Issue.format }
        self.name = Self.normalizedName(name)
        self.accent = accent
        self.surface = surface
    }

    func encoded() throws -> Data {
        var fields: [String: Any] = ["format": Self.identifier, "version": surface == nil ? 1 : 2, "name": name, "accent": accent.rawValue]
        if let surface { fields["surface"] = surface.rawValue }
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= Self.maximum else { throw Issue.size }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximum else { throw Issue.size }
        // The same bounded JSON syntax gate used for exact reviewed tool
        // metadata rejects duplicate/escaped-duplicate keys before parsing.
        do { try CustomMCPStrictJSON.validateObject(data, maxBytes: maximum, maxDepth: 3, maxNodes: 32) }
        catch { throw Issue.format }
        guard !data.isEmpty, !data.contains(0), String(data: data, encoding: .utf8) != nil,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              fields["format"] as? String == identifier,
              let version = fields["version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              let name = fields["name"] as? String, let raw = fields["accent"] as? String,
              let accent = WorkspaceCustomAccent(rawValue: raw)
        else { throw Issue.format }
        let surface: WorkspaceSurfaceStyle?
        switch version.doubleValue {
        case 1:
            guard Set(fields.keys) == ["format", "version", "name", "accent"] else { throw Issue.format }
            surface = nil
        case 2:
            guard Set(fields.keys) == ["format", "version", "name", "accent", "surface"],
                  let raw = fields["surface"] as? String, let value = WorkspaceSurfaceStyle(rawValue: raw) else { throw Issue.format }
            surface = value
        default: throw Issue.format
        }
        return try Self(name: name, accent: accent, surface: surface)
    }

    var exportName: String {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let stem = safe.isEmpty ? "Chipmunk theme" : String(safe.prefix(80))
        return stem.lowercased().hasSuffix(".chiptheme") ? stem : stem + ".chiptheme"
    }

    /// Descriptor-based traversal refuses both leaf and ancestor symlinks.
    /// macOS's standard /var and /tmp aliases are the only normalizations.
    static func read(_ url: URL) throws -> Self {
        try Task.checkCancellation()
        let blocked = Set([".ssh", ".aws", ".gnupg", ".kube", ".azure", ".git", ".config", "keychains"])
        guard let path = RawExternalPath(url), path.pathExtension == "chiptheme", !path.containsBlocked(blocked) else { throw Issue.file }
        let parts = path.parts, leaf = path.leaf
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Issue.file }
        defer { close(parent) }
        for component in parts.dropLast() {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard next >= 0 else { throw Issue.file }
            close(parent)
            parent = next
        }
        let fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.file }
        guard info.st_size > 0, info.st_size <= maximum else { throw Issue.size }
        let bytes = try file.read(upToCount: maximum + 1) ?? Data()
        try Task.checkCancellation()
        return try decode(bytes)
    }

    func write(to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "chiptheme" else { throw Issue.file }
        try PrivateFile.write(try encoded(), to: url)
    }
}

/// Store only the reviewed named accent. Both the remembered RGB and active
/// selection are checked so a second window cannot silently overwrite a
/// more recent Appearance change.
struct ThemeExchangeBaseline: Equatable {
    let theme: WorkspaceTheme
    let remembered: String
    let name: String
    let surface: WorkspaceSurfaceStyle
    init(theme: WorkspaceTheme, remembered: String, name: String, surface: WorkspaceSurfaceStyle = .studio) {
        self.theme = theme; self.remembered = remembered; self.name = name; self.surface = surface
    }
}

struct ThemeImportReview: Identifiable {
    let id = UUID()
    let passport: ThemePassport
    let baseline: ThemeExchangeBaseline

    func applied(to current: ThemeExchangeBaseline) throws -> ThemeExchangeBaseline {
        guard current == baseline else { throw ThemePassport.Issue.changed }
        return .init(theme: .custom(passport.accent), remembered: passport.accent.rawValue, name: passport.name, surface: passport.surface ?? current.surface)
    }
}

private struct ThemeExportReview: Identifiable {
    let id = UUID()
    let passport: ThemePassport
}

struct ThemePalettePreview: View {
    let accent: WorkspaceCustomAccent
    var surface: WorkspaceSurfaceStyle? = nil

    var body: some View {
        HStack(spacing: 10) {
            sample(dark: false)
            sample(dark: true)
        }
    }

    private func sample(dark: Bool) -> some View {
        let color = accent.readable(dark: dark)
        let backdrop = surface?.surface(dark: dark) ?? WorkspaceCustomAccent.referenceSurface(dark: dark)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(dark ? "Dark" : "Light").font(.caption.weight(.semibold))
                Spacer()
                Circle().fill(color.color).frame(width: 13, height: 13)
            }
            Text(color.rawValue).font(.system(.caption, design: .monospaced))
            Text("Accent text").font(.callout.weight(.semibold)).foregroundStyle(color.color)
            Text("Primary action").font(.caption.weight(.medium))
                .foregroundStyle(color.prefersDarkInk ? Color.black : Color.white)
                .padding(8).frame(maxWidth: .infinity)
                .background(color.color, in: RoundedRectangle(cornerRadius: 8))
            Text("Focused field").font(.caption)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.color, lineWidth: 1.5))
            Text(String(format: "%.1f:1 contrast", color.contrast(with: backdrop)))
                .font(.caption2)
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(dark ? Color.white : Color.black)
            .background(backdrop.color, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(color.color.opacity(0.35)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(dark ? "Dark" : "Light") preview, \(color.rawValue), \(String(format: "%.1f", color.contrast(with: backdrop))) to 1 contrast, \(color.prefersDarkInk ? "dark" : "light") button text")
    }
}

struct ThemeImportSheet: View {
    let review: ThemeImportReview
    let apply: (ThemeImportReview) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "paintpalette", title: "Review imported theme",
                         detail: review.passport.surface == nil ? "Only Chipmunk’s custom accent changes. The current workspace surface and system appearance stay as they are." : "Review the custom accent and curated workspace surface. Your Mac’s system appearance and all other settings stay unchanged.")
            HStack(spacing: 9) {
                Circle().fill(review.passport.accent.color).frame(width: 27, height: 27)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.16))).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: review.passport.name).font(.headline)
                    Text(review.passport.accent.rawValue).font(.system(.callout, design: .monospaced))
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 0)
            }
            ThemePalettePreview(accent: review.passport.accent, surface: review.passport.surface)
            if let surface = review.passport.surface {
                Text("Workspace surface: " + surface.rawValue + " · " + surface.detail).font(.caption.weight(.medium))
            }
            Text("The original color is saved unchanged. The displayed accent adapts for legibility in light and dark mode.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Apply theme") {
                    do { try apply(review); dismiss() }
                    catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(24).frame(width: 470).background(WorkspaceBackground())
    }
}

private struct ThemeExportSheet: View {
    let review: ThemeExportReview
    let libraries: LibraryLocations?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "square.and.arrow.up", title: "Export custom theme",
                         detail: "Share a small .chiptheme palette file. It contains no chats, accounts, credentials, system appearance mode or code.")
            TextField("Theme name", text: $name).workspaceField()
            Text(review.passport.accent.rawValue).font(.system(.callout, design: .monospaced))
                .foregroundStyle(Color.readableSecondary)
            ThemePalettePreview(accent: review.passport.accent, surface: review.passport.surface)
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Choose export location…") {
                    do {
                        let passport = try ThemePassport(name: name, accent: review.passport.accent, surface: review.passport.surface)
                        let panel = NSSavePanel()
                        panel.title = "Export custom theme"
                        panel.prompt = "Export"
                        panel.allowedContentTypes = [ThemePassport.contentType]
                        panel.nameFieldStringValue = passport.exportName
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        try libraries?.checkDestination(url)
                        try passport.write(to: url)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
                    .disabled(!ThemePassport.validName(name))
            }
        }.padding(24).frame(width: 470).background(WorkspaceBackground())
            .onAppear { name = review.passport.name }
    }
}

/// Explicit import/export entry points. Import reads the one selected file
/// off the main actor; no settings are applied until the review's Apply.
struct ThemeExchangeControls: View {
    let accent: WorkspaceCustomAccent
    let baseline: ThemeExchangeBaseline
    var libraries: LibraryLocations?
    let apply: (ThemeImportReview) throws -> Void

    @State private var importing: ThemeImportReview?
    @State private var exporting: ThemeExportReview?
    @State private var loading: Task<Void, Never>?
    @State private var loadID: UUID?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Import theme…") { pickTheme() }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(loadID != nil)
                Button("Export theme…") {
                    do {
                        let name = ThemePassport.validName(baseline.name) ? baseline.name : ThemePassport.defaultName
                        exporting = ThemeExportReview(passport: try ThemePassport(name: name, accent: accent, surface: baseline.surface))
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(loadID != nil)
                if loadID != nil { ProgressView().controlSize(.small); Button("Cancel") { cancelRead() }.buttonStyle(ActionStyle(.quiet, compact: true)) }
                Spacer(minLength: 0)
            }
            Text("Share the current custom color and curated surface as a data-only .chiptheme file.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
        }
        .sheet(item: $importing) { review in ThemeImportSheet(review: review, apply: apply) }
        .sheet(item: $exporting) { review in ThemeExportSheet(review: review, libraries: libraries) }
        .onDisappear { cancelRead() }
    }

    private func cancelRead() {
        loadID = nil
        loading?.cancel()
        loading = nil
    }

    private func pickTheme() {
        issue = nil
        let panel = NSOpenPanel()
        panel.title = "Import custom theme"
        panel.prompt = "Review"
        panel.message = "Choose one .chiptheme file to preview its palette before applying."
        panel.allowedContentTypes = [ThemePassport.contentType]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let original = baseline
        let id = UUID()
        loadID = id
        loading = Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) { try ThemePassport.read(url) }
            do {
                let passport = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                     onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard loadID == id else { return }
                importing = ThemeImportReview(passport: passport, baseline: original)
            } catch {
                guard loadID == id, !Task.isCancelled else { return }
                issue = error.localizedDescription
            }
            if loadID == id { loadID = nil; loading = nil }
        }
    }
}
