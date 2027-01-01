import AppKit
import SwiftUI

/// Capture the exact artifact, revision and selected UTF-16 span. No fuzzy
/// matching, occurrence replacement or normalization of untouched source.
struct ArtifactSelection: Equatable {
    let id: UUID
    let revisionNumber: Int
    let original: String
    let range: NSRange

    enum Issue: LocalizedError {
        case invalid, stale, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "Select a complete, nonempty span of text in the editor."
            case .stale: return "This selection changed. Select text again before requesting edits."
            case .tooLarge: return "The edited artifact would exceed 256 KB."
            }
        }
    }

    init(artifact: Artifact, range: NSRange) throws {
        let source = artifact.body as NSString
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= source.length, range.length <= source.length - range.location,
              source.rangeOfComposedCharacterSequences(for: range) == range,
              Range(range, in: artifact.body) != nil else { throw Issue.invalid }
        id = artifact.id
        revisionNumber = artifact.revisionNumber
        original = artifact.body
        self.range = range
    }

    var text: String { (original as NSString).substring(with: range) }

    func matches(_ item: Artifact) -> Bool {
        item.id == id && item.revisionNumber == revisionNumber && item.body.utf8.elementsEqual(original.utf8)
    }

    func replacing(in item: Artifact, with replacement: String) throws -> String {
        guard matches(item) else { throw Issue.stale }
        let result = (original as NSString).replacingCharacters(in: range, with: replacement)
        guard result.utf8.count <= Artifact.textLimit else { throw Issue.tooLarge }
        return result
    }
}

/// A bounded local outline of ATX Markdown headings. It avoids guessing at
/// arbitrary HTML, code fences or quoted headings, and returns source offsets.
struct ArtifactOutline {
    struct Heading: Identifiable, Equatable {
        var id: Int { range.location }
        let title: String
        let level: Int
        let range: NSRange
    }

    static func headings(in text: String) -> [Heading] {
        var result: [Heading] = []
        var fence: (Character, Int)?
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, range, _, stop in
            guard let line, result.count < 400 else { stop = true; return }
            let content = line.drop(while: { $0 == " " })
            let spaces = line.count - content.count
            guard spaces <= 3, let first = content.first else { return }
            let run = content.prefix(while: { $0 == first }).count
            let suffix = content.dropFirst(run)
            if let closing = fence {
                if first == closing.0, run >= closing.1, suffix.allSatisfy(\.isWhitespace) { fence = nil }
                return
            }
            if (first == "`" || first == "~"), run >= 3 {
                fence = (first, run)
                return
            }
            guard first == "#", (1...6).contains(run), suffix.first?.isWhitespace == true else { return }
            var title = suffix.trimmingCharacters(in: .whitespaces)
            // ATX optional closing markers only when separated by whitespace.
            if title.hasSuffix("#") {
                let trimmed = title.reversed().drop(while: { $0 == "#" }).reversed()
                if trimmed.last?.isWhitespace == true { title = String(trimmed).trimmingCharacters(in: .whitespaces) }
            }
            guard !title.isEmpty else { return }
            result.append(Heading(title: String(title.prefix(160)), level: run, range: NSRange(range, in: text)))
        }
        return result
    }

    // Literal local search, never regex or network. Return exact UTF-16
    // ranges so the editor can select the corresponding occurrence.
    static func matches(_ query: String, in text: String, caseSensitive: Bool = false) -> [NSRange] {
        guard !query.isEmpty, query.utf8.count <= 4096 else { return [] }
        let source = text as NSString
        let options: String.CompareOptions = caseSensitive ? [.literal] : [.literal, .caseInsensitive]
        var offset = 0
        var result: [NSRange] = []
        while offset < source.length, result.count < 1000 {
            let range = source.range(of: query, options: options, range: NSRange(location: offset, length: source.length - offset))
            guard range.location != NSNotFound, range.length > 0 else { break }
            // A match may intersect a composed character; only highlight
            // exact complete character ranges that can be safely edited.
            if source.rangeOfComposedCharacterSequences(for: range) == range { result.append(range) }
            offset = NSMaxRange(range)
        }
        return result
    }
}

struct ArtifactEditorJump: Equatable {
    let id = UUID()
    let original: String
    let range: NSRange
}

/// A full-height native editor rather than a web view. Native selection,
/// keyboard navigation, IME, undo and plain-text paste remain available.
struct ArtifactNativeEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange?
    var jump: ArtifactEditorJump?
    var editable: Bool
    var code: Bool
    var reportLimit: () -> Void
    @Environment(\.isEnabled) private var enabled

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ArtifactNativeEditor
        var updating = false
        var lastJump: UUID?
        init(_ parent: ArtifactNativeEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            parent.text = editor.string
            // A rejected binding write must not capture offsets from text
            // that never became the artifact's current body.
            guard editor.string.utf8.elementsEqual(parent.text.utf8) else {
                parent.selection = nil
                return
            }
            parent.selection = editor.selectedRange().length > 0 ? editor.selectedRange() : nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            guard editor.string.utf8.elementsEqual(parent.text.utf8) else { return }
            parent.selection = editor.selectedRange().length > 0 ? editor.selectedRange() : nil
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard let replacementString else { return true }
            let source = textView.string as NSString
            guard affectedCharRange.location != NSNotFound, affectedCharRange.location >= 0, affectedCharRange.length >= 0,
                  affectedCharRange.location <= source.length,
                  affectedCharRange.length <= source.length - affectedCharRange.location else { return false }
            guard source.replacingCharacters(in: affectedCharRange, with: replacementString).utf8.count <= Artifact.textLimit else {
                parent.selection = nil
                parent.reportLimit()
                return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let editor = NSTextView(frame: .zero)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.font = code ? .monospacedSystemFont(ofSize: 14, weight: .regular) : .systemFont(ofSize: 16)
        editor.textContainerInset = NSSize(width: 3, height: 8)
        editor.textContainer?.lineFragmentPadding = 3
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = editor.maxSize
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.setAccessibilityLabel("Artifact content")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        let state = context.coordinator
        state.parent = self
        state.updating = true
        defer { state.updating = false }
        editor.isEditable = editable && enabled
        editor.isSelectable = true
        guard !editor.hasMarkedText() else { return }
        if !editor.string.utf8.elementsEqual(text.utf8) {
            editor.undoManager?.removeAllActions(withTarget: editor)
            editor.string = text
            editor.setSelectedRange(NSRange(location: min(editor.selectedRange().location, text.utf16.count), length: 0))
        }
        if let jump, jump.id != state.lastJump, jump.original.utf8.elementsEqual(text.utf8),
           Range(jump.range, in: text) != nil {
            state.lastJump = jump.id
            editor.setSelectedRange(jump.range)
            editor.scrollRangeToVisible(jump.range)
            if editable && enabled, let window = editor.window, window.attachedSheet == nil {
                window.makeFirstResponder(editor)
            }
        }
    }
}
