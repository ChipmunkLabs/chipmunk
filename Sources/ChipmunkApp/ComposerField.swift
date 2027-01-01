import AppKit
import SwiftUI

/// Editor-local key handling keeps arrows, Escape and Tab in the active
/// composer. Other windows, keyboard shortcuts and input methods stay native.
struct ComposerField: NSViewRepresentable {
    enum Key { case previous, next, accept, tab, dismiss }

    @Binding var text: String
    @Binding var selection: NSRange?
    @Binding var focused: Bool
    var fontSize: CGFloat
    var lines: ClosedRange<Int>
    var label: String
    var enabled = true
    var onKey: (Key) -> Bool
    var onCommandReturn: (() -> Bool)? = nil
    @Environment(\.isEnabled) private var interactive

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let editor = Editor(frame: .zero)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.font = .systemFont(ofSize: fontSize)
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = editor.maxSize
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        editor.handler = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        let state = context.coordinator
        state.parent = self
        state.updating = true
        defer { state.updating = false }
        editor.setAccessibilityLabel(label)
        editor.isEditable = enabled && interactive
        editor.isSelectable = enabled && interactive
        let changed = editor.string != text
        if changed, !editor.hasMarkedText() {
            editor.undoManager?.removeAllActions(withTarget: editor)
            editor.string = text
            let end = NSRange(location: text.utf16.count, length: 0)
            let range = selection.flatMap { Range($0, in: text) == nil ? nil : $0 } ?? end
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
            scroll.invalidateIntrinsicContentSize()
        }
        if focused && editor.isEditable && editor.window?.firstResponder !== editor {
            DispatchQueue.main.async { [weak editor, weak state] in
                guard let editor, let window = editor.window, state?.parent.focused == true,
                      editor.isEditable, window.attachedSheet == nil else { return }
                if window.firstResponder !== editor { window.makeFirstResponder(editor) }
            }
        } else if !editor.isEditable && editor.window?.firstResponder === editor {
            editor.window?.makeFirstResponder(nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let editor = scroll.documentView as? Editor,
              let manager = editor.layoutManager, let container = editor.textContainer else { return nil }
        let height = ceil(manager.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: fontSize)))
        if abs(editor.frame.width - width) > 0.5 {
            editor.setFrameSize(NSSize(width: width, height: max(editor.frame.height, height)))
        }
        manager.ensureLayout(for: container)
        let used = ceil(max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY))
        return CGSize(width: width, height: min(max(used, height * CGFloat(lines.lowerBound)), height * CGFloat(lines.upperBound)))
    }

    @MainActor final class Editor: NSTextView {
        weak var handler: Coordinator?

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted, handler?.updating == false { handler?.parent.focused = true }
            return accepted
        }

        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted, handler?.updating == false { handler?.parent.focused = false }
            return accepted
        }

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
            guard !hasMarkedText() else { super.keyDown(with: event); return }
            if (flags == .shift || flags == .option) && (event.keyCode == 36 || event.keyCode == 76) {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
            if flags == .command && (event.keyCode == 36 || event.keyCode == 76),
               handler?.parent.onCommandReturn?() == true { return }
            if flags.isEmpty {
                let key: Key?
                switch event.keyCode {
                case 125: key = .next
                case 126: key = .previous
                case 36, 76: key = .accept
                case 48: key = .tab
                case 53: key = .dismiss
                default: key = nil
                }
                if let key, handler?.parent.onKey(key) == true { return }
                if event.keyCode == 48 { window?.selectNextKeyView(nil); return }
            }
            super.keyDown(with: event)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        var updating = false
        init(_ parent: ComposerField) { self.parent = parent }

        func textDidBeginEditing(_ notification: Notification) {
            if !updating { parent.focused = true }
        }

        func textDidEndEditing(_ notification: Notification) {
            if !updating { parent.focused = false }
        }

        func textDidChange(_ notification: Notification) {
            guard !updating, let editor = notification.object as? Editor else { return }
            parent.text = editor.string
            parent.selection = editor.selectedRange()
            editor.enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let editor = notification.object as? Editor else { return }
            parent.selection = editor.hasMarkedText() ? NSRange(location: NSNotFound, length: 0) : editor.selectedRange()
        }
    }
}
