import AppKit
import CoreText
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A bounded native print-style PDF. It renders stored text as text; no
/// JavaScript, remote images, hyperlink jobs, preview web process, model,
/// shell or network. The editable Markdown remains in the artifact.
enum ArtifactPDFExport {
    enum Issue: LocalizedError {
        case invalid, tooLarge, layout
        var errorDescription: String? {
            switch self {
            case .invalid: return "This artifact or its evidence cannot be exported."
            case .tooLarge: return "The PDF exceeds the local 512-page or 24 MB limit. Export a smaller artifact."
            case .layout: return "Couldn’t lay out every character in this PDF. Export the original text instead."
            }
        }
    }

    static let maximumPages = 512
    static let maximumBytes = 24 * 1024 * 1024

    static func filename(for item: Artifact) -> String {
        let stem = (item.exportName as NSString).deletingPathExtension
        return (stem.isEmpty ? "Artifact" : stem) + ".pdf"
    }

    @MainActor static func data(for item: Artifact, includeSources: Bool = false) throws -> Data {
        guard item.validForStorage else { throw Issue.invalid }
        let attributed = NSMutableAttributedString(string: "")
        let black = NSColor.black
        func add(_ text: String, font: NSFont, paragraphSpacing: CGFloat = 3) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byCharWrapping
            style.paragraphSpacing = paragraphSpacing
            attributed.append(NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: black, .paragraphStyle: style
            ]))
        }
        let prose = NSFont.systemFont(ofSize: 11)
        let monospace = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        add(item.displayTitle + "\n\n", font: .systemFont(ofSize: 22, weight: .semibold), paragraphSpacing: 7)
        // Keep every Markdown marker and all stored text. The typography
        // distinguishes headings, document text and code, not HTML styling.
        let headings = item.kind == .code ? [] : ArtifactOutline.headings(in: item.body)
        let offsets = Dictionary(uniqueKeysWithValues: headings.map { ($0.range.location, $0.level) })
        let source = item.body as NSString
        var offset = 0
        while offset < source.length {
            let span = source.lineRange(for: NSRange(location: offset, length: 0))
            guard span.length > 0 else { throw Issue.layout }
            let line = source.substring(with: span)
            if let level = offsets[offset] {
                add(line, font: .systemFont(ofSize: level == 1 ? 17 : 13, weight: .semibold), paragraphSpacing: 5)
            } else { add(line, font: item.kind == .code ? monospace : prose) }
            offset = NSMaxRange(span)
        }
        if includeSources, let sources = item.sources {
            add("\n\nCopied source notes\n", font: .systemFont(ofSize: 16, weight: .semibold))
            for (index, source) in sources.enumerated() {
                add("\n[\(index + 1)] " + source.title + "\n", font: .systemFont(ofSize: 12, weight: .semibold))
                add(source.text + "\n", font: prose)
            }
        }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { throw Issue.layout }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792) // US letter
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox,
                                      [kCGPDFContextTitle as String: item.displayTitle] as CFDictionary) else { throw Issue.layout }
        var closed = false
        defer { if !closed { context.closePDF() } }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: CGRect(x: 52, y: 60, width: 508, height: 680), transform: nil)
        var page = 0
        var cursor = 0
        while cursor < attributed.length {
            guard page < maximumPages, output.length <= maximumBytes else { throw Issue.tooLarge }
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: cursor, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.location == cursor, visible.length > 0,
                  visible.length <= attributed.length - cursor else { throw Issue.layout }
            page += 1
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            let footer = NSAttributedString(string: String(page), attributes: [
                .font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.darkGray
            ])
            let line = CTLineCreateWithAttributedString(footer as CFAttributedString)
            context.textPosition = CGPoint(x: 52, y: 30)
            CTLineDraw(line, context)
            context.endPDFPage()
            cursor += visible.length
        }
        // The final cross-reference table is written on close. Close before
        // inspecting or copying bytes; defer also covers early failures.
        context.closePDF()
        closed = true
        guard output.length <= maximumBytes else { throw Issue.tooLarge }
        let result = output as Data
        guard let pdf = PDFDocument(data: result), pdf.pageCount == page else { throw Issue.layout }
        return result
    }
}

struct ArtifactPDFExportSheet: View {
    let item: Artifact
    let libraries: LibraryLocations?
    @State private var includeSources = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SheetHeading(icon: "doc.richtext", title: "Export reading PDF", detail: item.displayTitle)
            Text("Create a paginated PDF of the current text with native typography. Markdown markers and code are printed as text; the editable artifact and its history stay unchanged.")
                .foregroundStyle(Color.readableSecondary)
            if let notes = item.sources {
                Toggle("Include \(notes.count) copied source note\(notes.count == 1 ? "" : "s")", isOn: $includeSources)
                    .toggleStyle(.checkbox)
            }
            Text("The PDF is an ordinary unencrypted file. Choose a location only you or your intended recipients can access.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Button("Choose location…") { export() }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(24).frame(width: 445)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ArtifactPDFExport.filename(for: item)
        panel.allowedContentTypes = [.pdf]
        panel.prompt = "Export PDF"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try libraries?.checkDestination(url)
            let bytes = try ArtifactPDFExport.data(for: item, includeSources: includeSources)
            try PrivateFile.write(bytes, to: url)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
