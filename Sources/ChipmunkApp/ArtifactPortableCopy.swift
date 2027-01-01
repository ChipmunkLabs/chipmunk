import AppKit
import CryptoKit
import Darwin
import SwiftUI
import UniformTypeIdentifiers

/// A single shareable artifact, not a library backup or executable package.
/// The envelope deliberately omits project membership, local IDs, permissions,
/// provider settings and links. Revisions and copied evidence are opt-in.
struct ArtifactPortableCopy: Codable, Equatable {
    struct SavedVersion: Codable, Equatable {
        let title: String
        let body: String
        let label: String
        let created: Date
    }

    struct SourceCopy: Codable, Equatable {
        let title: String
        let text: String
        var origin: MemoSource.Origin? = nil
    }

    enum Issue: String, LocalizedError {
        case format = "This artifact copy is damaged, unsupported, or contains invalid fields."
        case size = "This portable copy exceeds 16 MB. Export the current text or omit saved versions."
        case busy = "Save pending artifact changes and finish any suggestion before importing."
        case storage = "Couldn’t save the imported copy. The existing library was left unchanged."
        var errorDescription: String? { rawValue }
    }

    static let maximum = 16 * 1024 * 1024
    private static let header = Data("ChipmunkArtifact1\n".utf8)
    static var contentType: UTType { UTType(filenameExtension: "chipartifact") ?? .data }

    let version: Int
    let title: String
    let body: String
    let kind: Artifact.Kind
    let language: String
    let revisions: [SavedVersion]
    let sources: [SourceCopy]

    init(_ item: Artifact, includeHistory: Bool, includeSources: Bool) {
        version = 1
        title = item.title
        body = item.body
        kind = item.kind
        language = item.language
        revisions = includeHistory ? item.revisions.map {
            SavedVersion(title: $0.title, body: $0.body, label: $0.label, created: $0.created)
        } : []
        sources = includeSources ? (item.sources ?? []).map { SourceCopy(title: $0.title, text: $0.text, origin: $0.origin) } : []
    }

    var displayTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled \(kind.rawValue.lowercased())" : name
    }

    var exportName: String {
        let clean = displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let stem = clean.isEmpty ? "Artifact" : String(clean.prefix(100))
        return stem.lowercased().hasSuffix(".chipartifact") ? stem : stem + ".chipartifact"
    }

    var summary: String {
        "\(kind.rawValue) · \(revisions.count) saved \(revisions.count == 1 ? "version" : "versions") · \(sources.count) source \(sources.count == 1 ? "copy" : "copies") · \(ByteCountFormatter.string(fromByteCount: Int64(body.utf8.count), countStyle: .file)) current text"
    }

    func validate() throws {
        let dates = Date.distantPast...Date.distantFuture
        func validTitle(_ text: String) -> Bool { text.count <= 160 && text.utf8.count <= 8192 }
        guard version == 1, validTitle(title), language.count <= 40, language.utf8.count <= 2048,
              body.utf8.count <= Artifact.textLimit, revisions.count <= 25,
              revisions.allSatisfy({ validTitle($0.title) && $0.body.utf8.count <= Artifact.textLimit &&
                  $0.label.utf8.count <= 2048 && dates.contains($0.created) }),
              sources.count <= 6, sources.allSatisfy({ !$0.text.isEmpty }),
              sources.reduce(0, { $0 + $1.title.utf8.count + $1.text.utf8.count }) <= 80_000 else {
            throw Issue.format
        }
    }

    func newArtifact() throws -> Artifact {
        try validate()
        var item = Artifact(id: UUID(), title: title, body: body, kind: kind, language: language, projectID: nil)
        item.revisions = revisions.map { Artifact.Revision(title: $0.title, body: $0.body, label: $0.label, created: $0.created) }
        item.sources = sources.isEmpty ? nil : sources.map { MemoSource(title: $0.title, text: $0.text, origin: $0.origin) }
        if item.revisions.isEmpty, !body.isEmpty { item.snapshot("Imported artifact") }
        guard item.validForStorage else { throw Issue.format }
        return item
    }

    // The digest detects accidental damage; it is not authentication. Imported
    // content remains untrusted text and does not grant access to anything.
    func write(to url: URL) throws {
        try validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = try encoder.encode(self)
        var bytes = Self.header
        bytes.append(contentsOf: SHA256.hash(data: payload))
        guard payload.count + bytes.count <= Self.maximum else { throw Issue.size }
        bytes.append(payload)
        try PrivateFile.write(bytes, to: url)
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Issue.format }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw Issue.format }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.format }
        guard info.st_size <= maximum else { throw Issue.size }
        let bytes = try file.read(upToCount: maximum + 1) ?? Data()
        let offset = header.count + SHA256.byteCount
        guard bytes.count <= maximum else { throw Issue.size }
        guard bytes.count > offset, bytes.starts(with: header) else { throw Issue.format }
        let payload = Data(bytes.dropFirst(offset))
        guard SHA256.hash(data: payload).elementsEqual(bytes[header.count..<offset]),
              let copy = try? PropertyListDecoder().decode(Self.self, from: payload) else { throw Issue.format }
        try copy.validate()
        return copy
    }
}

struct ArtifactPortableExportSheet: View {
    let item: Artifact
    let libraries: LibraryLocations?
    @Environment(\.dismiss) private var dismiss
    @State private var includeHistory = false
    @State private var includeSources = false
    @State private var issue: String?

    var body: some View {
        let copy = ArtifactPortableCopy(item, includeHistory: includeHistory, includeSources: includeSources)
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "square.and.arrow.up", title: "Export portable artifact",
                         detail: "Save a single document you can restore as a new artifact later.")
            Text(item.displayTitle).font(.headline).lineLimit(2)
            Text("Current text, title and document type are always included.").foregroundStyle(.secondary)
            if !item.revisions.isEmpty {
                Toggle("Include \(item.revisions.count) saved \(item.revisions.count == 1 ? "version" : "versions")", isOn: $includeHistory)
            }
            if let sources = item.sources, !sources.isEmpty {
                Toggle("Include \(sources.count) copied evidence notes", isOn: $includeSources)
            }
            Label(copy.summary, systemImage: "doc.text").font(.callout).foregroundStyle(.secondary)
            Label("The portable copy is not encrypted. It contains the selected text and can be read by anyone with the file. Project links, pins and local IDs are excluded.", systemImage: "lock.open")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose export location…") {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [ArtifactPortableCopy.contentType]
                    panel.nameFieldStringValue = copy.exportName
                    panel.prompt = "Export"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        try libraries?.checkDestination(url)
                        try copy.write(to: url)
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 490)
    }
}

struct ArtifactPortableImportSheet: View {
    let copy: ArtifactPortableCopy
    @ObservedObject var library: ArtifactLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "square.and.arrow.down", title: "Review portable artifact",
                         detail: "Import a new, unlinked copy. Existing artifacts will not be overwritten.")
            Text(copy.displayTitle).font(.headline).lineLimit(2)
            Text(copy.summary).foregroundStyle(.secondary).font(.callout)
            ScrollView {
                Text(verbatim: String(copy.body.prefix(1200)) + (copy.body.count > 1200 ? "\n[Preview excerpt]" : ""))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    .font(copy.kind == .code ? .system(.callout, design: .monospaced) : .callout)
            }.frame(height: 140).padding(10).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            Text("Saved versions and copied source text in the file will be included. No account, project access, or external actions are imported.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Import as new artifact") {
                    do { _ = try library.importPortable(copy); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 490)
    }
}
