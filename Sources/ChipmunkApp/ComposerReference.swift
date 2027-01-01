import SwiftUI
import AppKit
import Darwin
import PDFKit
import Vision
import ImageIO
import UniformTypeIdentifiers

/// A preview captures its exact destination and draft. A document opened in a
/// second window must never receive a selection from a previous conversation.
struct ComposerReference: Identifiable {
    enum Issue: String, LocalizedError {
        case unsupported = "Choose a regular UTF-8 text file, PDF, PNG or JPEG."
        case documentSize = "Choose a PDF or image no larger than 16 MB. PDFs are limited to 30 pages; images to 16 megapixels."
        case locked = "This PDF is password-protected. Unlock a copy before selecting it."
        case unreadablePDF = "No selectable text was found in this PDF. For scanned pages, select a PNG or JPEG screenshot instead."
        case unreadableImage = "No readable text was found in the image."
        case sensitive = "Choose a file without credentials or private keys."
        case size = "Select a smaller excerpt. References can contain up to 64 KB of text."
        case empty = "There’s no text to insert."
        case changed = "Your draft or conversation changed. Choose the reference again."
        var errorDescription: String? { rawValue }
    }

    enum Source: Sendable, Equatable {
        case text, pdf, image

        var detail: String {
            switch self {
            case .text: return "The text below is included as a quote when you send the message."
            case .pdf: return "Text extracted locally from the PDF. Only this text, not the PDF itself, will be inserted."
            case .image: return "Text recognized on this Mac. Review for recognition errors; only this text will be inserted, not the image."
            }
        }
    }

    struct Extracted: Sendable {
        let text: String
        let source: Source
    }

    let id = UUID()
    let name: String
    let content: String
    let target: PluginTarget
    let original: String
    let token: ShortcutToken?
    let source: Source

    init(name: String, content: String, target: PluginTarget, original: String, token: ShortcutToken? = nil, source: Source = .text) throws {
        guard content.utf8.count <= Self.limit else { throw Issue.size }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.empty }
        guard !content.utf8.contains(0) else { throw Issue.unsupported }
        self.name = name
        self.content = content
        self.target = target
        self.original = original
        self.token = token
        self.source = source
    }

    private static let limit = 64 * 1024

    private static let documentLimit = 16 * 1024 * 1024
    private static let pageLimit = 30
    private static let pixelLimit = 16_000_000

    static func read(_ url: URL) throws -> String { try extract(url).text }

    /// All parsing happens away from the main actor. Cancellation discards the
    /// result and is propagated to checks between bounded extraction operations.
    static func load(_ url: URL) async throws -> Extracted {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try extract(url) }
        return try await withTaskCancellationHandler(operation: {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        }, onCancel: { worker.cancel() })
    }

    private static func validatePath(_ path: RawExternalPath) throws {
        let name = path.leaf.lowercased()
        let blocked = Set([".ssh", ".aws", ".gnupg", ".kube", ".azure", ".git", ".config", "keychains"])
        guard !path.containsBlocked(blocked),
              !name.hasPrefix(".env"), !name.hasPrefix("id_rsa"), !name.hasPrefix("id_ed25519"),
              ![".netrc", ".npmrc", ".pypirc", ".git-credentials", "credentials", "credentials.json", "auth.json"].contains(name),
              !["key", "pem", "p12", "pfx", "keychain", "kdbx"].contains(path.pathExtension)
        else { throw Issue.sensitive }
    }

    private static func extract(_ url: URL) throws -> Extracted {
        try Task.checkCancellation()
        guard let path = RawExternalPath(url) else { throw Issue.unsupported }
        try validatePath(path)
        let ext = path.pathExtension
        let source: Source = ext == "pdf" ? .pdf : (["png", "jpeg", "jpg"].contains(ext) ? .image : .text)
        let byteLimit = source == .text ? limit : documentLimit
        let oversize: Issue = source == .text ? .size : .documentSize
        // Open each path component by descriptor without following links.
        let parts = path.parts, leaf = path.leaf
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Issue.unsupported }
        defer { close(parent) }
        for component in parts.dropLast() {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard next >= 0 else { throw Issue.unsupported }
            close(parent)
            parent = next
        }
        let fd = openat(parent, leaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Issue.unsupported }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Issue.unsupported }
        guard info.st_size <= byteLimit else { throw oversize }
        let data = try file.read(upToCount: byteLimit + 1) ?? Data()
        guard data.count <= byteLimit else { throw oversize }
        try Task.checkCancellation()
        let text: String
        switch source {
        case .text:
            guard !data.contains(0), let decoded = String(data: data, encoding: .utf8) else { throw Issue.unsupported }
            text = decoded
        case .pdf: text = try extractPDF(data)
        case .image: text = try extractImage(data)
        }
        try Task.checkCancellation()
        try validateText(text)
        return Extracted(text: text, source: source)
    }

    private static func validateText(_ text: String) throws {
        guard text.utf8.count <= limit else { throw Issue.size }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.empty }
        guard !text.utf8.contains(0) else { throw Issue.unsupported }
        guard !text.contains("PRIVATE KEY-----") else { throw Issue.sensitive }
    }

    private static func extractPDF(_ data: Data) throws -> String {
        guard let document = PDFDocument(data: data) else { throw Issue.unsupported }
        guard !document.isLocked else { throw Issue.locked }
        guard document.pageCount <= pageLimit else { throw Issue.documentSize }
        var text = ""
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index), let pageText = page.string,
                  !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if !text.isEmpty { text += "\n\n" }
            text += pageText
            guard text.utf8.count <= limit else { throw Issue.size }
        }
        guard !text.isEmpty else { throw Issue.unreadablePDF }
        return text
    }

    private static func extractImage(_ data: Data) throws -> String {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source),
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type as String),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { throw Issue.unsupported }
        guard width > 0, height > 0, width <= 8192, height <= 8192, width <= pixelLimit / height else {
            throw Issue.documentSize
        }
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(data: data)
        try handler.perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { throw Issue.unreadableImage }
        return text
    }

    /// Prefix every logical line, including the title, so a quoted @handle
    /// can never route a task to a different MiniChip.
    static func quoted(name: String, content: String) -> String {
        (name + "\n" + content)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { "> " + $0 }.joined(separator: "\n")
    }

    func insertion(draft: String, into destination: PluginTarget) throws -> (String, Int) {
        guard target == destination, draft == original else { throw Issue.changed }
        guard let token else {
            let result = draft + (draft.isEmpty ? "" : "\n\n") + Self.quoted(name: name, content: content) + "\n\n"
            return (result, result.utf16.count)
        }
        let prefix = token.range.location > 0 ? "\n\n" : ""
        let text = prefix + Self.quoted(name: name, content: content) + "\n\n"
        guard let replacement = token.replacing(in: draft, with: text) else { throw Issue.changed }
        return replacement
    }
}

struct ReferencePreview: View {
    let reference: ComposerReference
    let insert: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(icon: "text.quote", title: "Add to draft",
                         detail: reference.source.detail)
            VStack(spacing: 0) {
                HStack {
                    Text(verbatim: reference.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: Int64(reference.content.utf8.count), countStyle: .file))
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }.padding(12)
                Divider()
                ScrollView {
                    Text(verbatim: reference.content).font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(height: 210)
            }
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Insert quote") { dismiss(); insert() }.keyboardShortcut(.defaultAction).buttonStyle(ActionStyle(.primary))
            }
        }.padding(24).frame(width: 500)
    }
}
