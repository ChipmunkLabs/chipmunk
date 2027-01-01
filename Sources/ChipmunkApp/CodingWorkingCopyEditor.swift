import AppKit
import SwiftUI

struct CodingDraftFindCommands {
    let find: () -> Void
    let next: () -> Void
    let previous: () -> Void
    let canFind: Bool
    let canNavigate: Bool
}
private struct CodingDraftFindKey: FocusedValueKey { typealias Value = CodingDraftFindCommands }
extension FocusedValues {
    var codingDraftFind: CodingDraftFindCommands? {
        get { self[CodingDraftFindKey.self] }
        set { self[CodingDraftFindKey.self] = newValue }
    }
}

/// A native plain-text editor for a *working copy*. The dedicated local
/// undo manager cannot undo a different workspace's edit. All mutations use
/// NSTextView's normal editing delegate and never open or write project files.
@MainActor
final class CodingDraftTextView: NSTextView {
    let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    var indentStyle = CodingDraftIndentStyle.four
    var preferredNewline = CodingDraftTextOperations.Newline.lf
    var reportIssue: (String?) -> Void = { _ in }
    private var didAcquireFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didAcquireFocus else { return }
        didAcquireFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func insertTab(_ sender: Any?) {
        guard isEditable else { return super.insertTab(sender) }
        guard selectedRanges.count == 1,
              let mutation = CodingDraftTextOperations.indent(text: string, selection: selectedRange(),
                                                              style: indentStyle, forward: true) else {
            reportIssue("Choose one valid working-copy selection to indent."); return
        }
        apply(mutation)
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable else { return super.insertBacktab(sender) }
        guard selectedRanges.count == 1 else { reportIssue("Choose one working-copy selection to unindent."); return }
        if let mutation = CodingDraftTextOperations.indent(text: string, selection: selectedRange(),
                                                           style: indentStyle, forward: false) { apply(mutation) }
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return super.insertNewline(sender) }
        guard selectedRanges.count == 1,
              let mutation = CodingDraftTextOperations.newline(text: string, selection: selectedRange(),
                                                               preferred: preferredNewline) else {
            reportIssue("Choose one valid working-copy insertion point."); return
        }
        apply(mutation)
    }

    private func apply(_ mutation: CodingDraftTextOperations.Mutation) {
        let before = string
        guard let expected = mutation.applying(to: before) else {
            reportIssue("The requested text range is not at a complete character boundary."); return
        }
        guard expected.utf8.count <= ProjectFolderScope.maxBytes else {
            reportIssue("Working copies must fit in 256 KB. Narrow the selection."); return
        }
        // Native insertText records this exact change in the local undo
        // manager and invokes delegate validation for normal edits/paste/IME.
        super.insertText(mutation.replacement, replacementRange: mutation.range)
        if string.utf8.elementsEqual(expected.utf8) {
            setSelectedRange(mutation.selection)
        } else if !string.utf8.elementsEqual(before.utf8) {
            // An unexpected native transformation must not silently become
            // a candidate. Restore the in-memory copy, never a disk file.
            string = before
            draftUndo.removeAllActions()
            didChangeText()
            reportIssue("The native editor transformed this insertion unexpectedly. The previous working copy was restored.")
        }
    }
}

@MainActor
final class CodingDraftEditorState: ObservableObject {
    @Published private(set) var cursor = CodingDraftCursor()
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var issue: String?
    @Published private(set) var currentNewline: CodingDraftTextOperations.Newline
    @Published private(set) var syntaxPartial = false
    let originalNewline: CodingDraftTextOperations.Newline
    weak var editor: CodingDraftTextView?
    private var lineMap: CodingDraftLineMap
    private var byteCount: Int

    init(original: String) {
        let map = CodingDraftLineMap(original)
        lineMap = map; byteCount = original.utf8.count
        originalNewline = map.newlineKind; currentNewline = map.newlineKind
    }

    func refreshText() {
        guard let editor else { return }
        lineMap = CodingDraftLineMap(editor.string)
        byteCount = editor.string.utf8.count
        if currentNewline != lineMap.newlineKind { currentNewline = lineMap.newlineKind }
        refresh()
    }
    func refresh() {
        guard let editor else { return }
        let next = CodingDraftCursor.position(text: editor.string, selection: editor.selectedRange(), map: lineMap, byteCount: byteCount)
        if cursor != next { cursor = next }
        let undo = editor.isEditable && editor.draftUndo.canUndo, redo = editor.isEditable && editor.draftUndo.canRedo
        if canUndo != undo { canUndo = undo }
        if canRedo != redo { canRedo = redo }
    }
    func report(_ message: String?) { if issue != message { issue = message } }
    func reportSyntaxPartial(_ value: Bool) { if syntaxPartial != value { syntaxPartial = value } }
    func undo() {
        guard let editor, editor.isEditable, editor.draftUndo.canUndo else { return }
        editor.window?.makeFirstResponder(editor)
        editor.draftUndo.undo()
        refreshText()
    }
    func redo() {
        guard let editor, editor.isEditable, editor.draftUndo.canRedo else { return }
        editor.window?.makeFirstResponder(editor)
        editor.draftUndo.redo()
        refreshText()
    }
    func find(_ action: NSTextFinder.Action) {
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
        let sender = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        sender.tag = action.rawValue
        editor.performTextFinderAction(sender)
    }
}

/// Lightweight native line-number ruler for the plain text view. Draw only
/// visible glyph fragments, numbered from the exact current UTF-16 line map.
@MainActor
private final class CodingDraftLineRuler: NSRulerView {
    weak var editor: CodingDraftTextView?
    var lineMap = CodingDraftLineMap("")
    var fontPointSize: CGFloat = 11
    override var isFlipped: Bool { true }

    init(scrollView: NSScrollView, editor: CodingDraftTextView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        ruleThickness = 53
        clientView = editor
    }
    required init(coder: NSCoder) { super.init(coder: coder) }

    override func drawHashMarksAndLabels(in dirtyRect: NSRect) {
        // AppKit can pass a dirty rectangle larger than this ruler during
        // layer-backed SwiftUI caching. Never tint the adjacent source or
        // controls; limit all native drawing to the ruler's own bounds.
        let rect = dirtyRect.intersection(bounds)
        guard !rect.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor.controlBackgroundColor.withAlphaComponent(0.48).setFill()
        NSBezierPath(rect: rect).fill()
        NSColor.separatorColor.setStroke()
        let separator = NSBezierPath()
        separator.move(to: NSPoint(x: bounds.maxX - 0.5, y: rect.minY))
        separator.line(to: NSPoint(x: bounds.maxX - 0.5, y: rect.maxY))
        separator.lineWidth = 1; separator.stroke()
        guard let editor, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        let origin = editor.textContainerOrigin
        let visible = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        let maxGlyph = min(manager.numberOfGlyphs, NSMaxRange(glyphs))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontPointSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        func draw(line: Int, y: CGFloat) {
            let point = editor.convert(NSPoint(x: 0, y: y + origin.y), to: self)
            let label = String(line) as NSString, size = label.size(withAttributes: attributes)
            let row = NSRect(x: bounds.maxX - size.width - 8, y: point.y + 1, width: size.width, height: size.height)
            if row.intersects(rect) { label.draw(in: row, withAttributes: attributes) }
        }
        var glyph = min(glyphs.location, maxGlyph), previous = 0
        while glyph < maxGlyph {
            var fragmentRange = NSRange()
            let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragmentRange)
            let character = manager.characterIndexForGlyph(at: glyph)
            let line = lineMap.index(at: character) + 1
            if line != previous { draw(line: line, y: fragment.minY); previous = line }
            glyph = max(glyph + 1, NSMaxRange(fragmentRange))
        }
        if manager.numberOfGlyphs == 0 {
            draw(line: 1, y: 0)
        } else if lineMap.starts.last == lineMap.length && manager.extraLineFragmentTextContainer === container {
            draw(line: lineMap.count, y: manager.extraLineFragmentRect.minY)
        }
    }
}

struct CodingDraftNativeEditor: NSViewRepresentable {
    @Binding var text: String
    let state: CodingDraftEditorState
    let indentStyle: CodingDraftIndentStyle
    let preferredNewline: CodingDraftTextOperations.Newline
    let enabled: Bool
    let syntaxEnabled: Bool
    let sourcePath: String
    let dark: Bool
    let fontSize: CGFloat
    let showLineNumbers: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// Plain code stays high contrast even in an inactive native window.
    /// NSColor.labelColor may be dimmed by AppKit's inactive text appearance.
    /// Keep the exact bytes, undo history and selection independent of ink.
    @MainActor static func applyReadableInk(to editor: NSTextView, dark: Bool, fontSize: CGFloat = 13) {
        let component: CGFloat = dark ? 0.91 : 0.12
        let ink = NSColor(srgbRed: component, green: component, blue: component, alpha: 1)
        let manager = editor.undoManager
        let registration = manager?.isUndoRegistrationEnabled == true
        if registration { manager?.disableUndoRegistration() }
        defer { if registration { manager?.enableUndoRegistration() } }
        editor.textColor = ink; editor.insertionPointColor = ink
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        editor.font = font
        var typing = editor.typingAttributes
        typing[.font] = font
        typing[.foregroundColor] = ink
        editor.typingAttributes = typing
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 220))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder; scroll.autohidesScrollers = true
        let editor = CodingDraftTextView(frame: scroll.contentView.bounds)
        editor.isRichText = false; editor.importsGraphics = false; editor.allowsUndo = true
        editor.draftUndo.levelsOfUndo = 100
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        Self.applyReadableInk(to: editor, dark: dark, fontSize: fontSize)
        editor.drawsBackground = false
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = true
        editor.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = false
        editor.textContainerInset = NSSize(width: 7, height: 9)
        editor.string = text
        editor.isEditable = enabled
        editor.indentStyle = indentStyle; editor.preferredNewline = preferredNewline
        editor.delegate = context.coordinator
        editor.reportIssue = { [weak state] message in state?.report(message) }
        scroll.documentView = editor
        let ruler = CodingDraftLineRuler(scrollView: scroll, editor: editor)
        ruler.lineMap = CodingDraftLineMap(text)
        ruler.fontPointSize = max(10, fontSize - 2)
        ruler.ruleThickness = CodingEditorPreferences.numberWidth(Int(fontSize))
        scroll.verticalRulerView = ruler; scroll.hasVerticalRuler = showLineNumbers; scroll.rulersVisible = showLineNumbers
        context.coordinator.ruler = ruler
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak ruler] _ in
                MainActor.assumeIsolated { ruler?.needsDisplay = true }
            }
        state.editor = editor
        context.coordinator.refreshSyntax(editor)
        DispatchQueue.main.async { [weak state] in state?.refreshText() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let displayChanged = context.coordinator.parent.dark != dark || context.coordinator.parent.fontSize != fontSize
        let gutterChanged = context.coordinator.parent.showLineNumbers != showLineNumbers
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? CodingDraftTextView else { return }
        if displayChanged {
            Self.applyReadableInk(to: editor, dark: dark, fontSize: fontSize)
            context.coordinator.ruler?.fontPointSize = max(10, fontSize - 2)
            context.coordinator.ruler?.ruleThickness = CodingEditorPreferences.numberWidth(Int(fontSize))
            context.coordinator.ruler?.needsDisplay = true
        }
        if gutterChanged {
            scroll.hasVerticalRuler = showLineNumbers; scroll.rulersVisible = showLineNumbers
            context.coordinator.ruler?.needsDisplay = true
        }
        editor.isEditable = enabled
        editor.indentStyle = indentStyle; editor.preferredNewline = preferredNewline
        if !editor.string.utf8.elementsEqual(text.utf8) {
            let old = editor.selectedRange()
            context.coordinator.updating = true
            editor.string = text
            editor.draftUndo.removeAllActions()
            let length = (text as NSString).length
            let proposed = min(old.location == NSNotFound ? 0 : old.location, length)
            let selection = NSRange(location: CodingDraftTextOperations.editingBoundary(atOrBefore: proposed, in: text as NSString), length: 0)
            editor.setSelectedRange(selection)
            context.coordinator.updating = false
            context.coordinator.ruler?.lineMap = CodingDraftLineMap(text)
            context.coordinator.ruler?.needsDisplay = true
            DispatchQueue.main.async { [weak state] in state?.refreshText() }
        } else { DispatchQueue.main.async { [weak state] in state?.refresh() } }
        context.coordinator.refreshSyntax(editor)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelSyntax()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodingDraftNativeEditor
        fileprivate weak var ruler: CodingDraftLineRuler?
        var scrollObserver: NSObjectProtocol?
        var updating = false
        private var syntaxTask: Task<Void, Never>?
        private var syntaxID: UUID?
        private var syntaxInput: (text: String, path: String, enabled: Bool, dark: Bool, fontSize: CGFloat)?
        init(parent: CodingDraftNativeEditor) { self.parent = parent }
        deinit { if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) } }

        func cancelSyntax() {
            syntaxTask?.cancel(); syntaxTask = nil; syntaxID = nil; syntaxInput = nil
        }

        func refreshSyntax(_ editor: NSTextView) {
            let input = (text: editor.string, path: parent.sourcePath, enabled: parent.syntaxEnabled, dark: parent.dark, fontSize: parent.fontSize)
            if let prior = syntaxInput, prior.path.utf8.elementsEqual(input.path.utf8), prior.enabled == input.enabled, prior.dark == input.dark, prior.fontSize == input.fontSize,
               prior.text.utf8.elementsEqual(input.text.utf8) { return }
            cancelSyntax(); syntaxInput = input
            CodingDraftSyntax.clear(editor)
            // Avoid publishing observable SwiftUI state while updating the
            // native representable itself.
            DispatchQueue.main.async { [weak state = parent.state] in state?.reportSyntaxPartial(false) }
            guard input.enabled, CodingSyntaxColor.Language(path: input.path) != .plain else { return }
            let id = UUID(); syntaxID = id
            syntaxTask = Task { @MainActor [weak self, weak editor] in
                do {
                    // Avoid repeating full lexical scans on each keystroke.
                    try await Task.sleep(nanoseconds: 160_000_000)
                    let worker = Task.detached(priority: .utility) {
                        let lines = CodingSourceSearch.lines(input.text)
                        return (lines, try CodingSyntaxColor.tokenize(lines: lines, path: input.path))
                    }
                    let (lines, document) = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    guard let self, let editor, self.syntaxID == id, self.parent.syntaxEnabled,
                          self.parent.sourcePath.utf8.elementsEqual(input.path.utf8), self.parent.dark == input.dark, self.parent.fontSize == input.fontSize,
                          editor.string.utf8.elementsEqual(input.text.utf8) else { return }
                    self.parent.state.reportSyntaxPartial(CodingDraftSyntax.apply(document, text: input.text, lines: lines, dark: input.dark, editor: editor))
                } catch { }
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !updating, let replacementString else { return true }
            guard textView.isEditable else { return false }
            let before = textView.string, ns = before as NSString
            guard CodingDraftTextOperations.valid(affectedCharRange, length: ns.length),
                  CodingDraftTextOperations.scalarBoundary(atOrBefore: affectedCharRange.location, in: ns) == affectedCharRange.location,
                  CodingDraftTextOperations.scalarBoundary(atOrBefore: NSMaxRange(affectedCharRange), in: ns) == NSMaxRange(affectedCharRange) else {
                parent.state.report("Select a valid working-copy text range."); return false
            }
            let removed = ns.substring(with: affectedCharRange).utf8.count
            let bytes = before.utf8.count - min(before.utf8.count, removed) + replacementString.utf8.count
            guard bytes <= ProjectFolderScope.maxBytes, !replacementString.utf8.contains(0) else {
                parent.state.report("Working copies support up to 256 KB of UTF-8 text without NUL bytes."); return false
            }
            parent.state.report(nil)
            return true
        }
        func textDidChange(_ notification: Notification) {
            guard !updating, let editor = notification.object as? NSTextView else { return }
            let value = editor.string
            if !parent.text.utf8.elementsEqual(value.utf8) { parent.text = value }
            ruler?.lineMap = CodingDraftLineMap(value)
            ruler?.needsDisplay = true
            parent.state.refreshText()
            refreshSyntax(editor)
            DispatchQueue.main.async { [weak state = parent.state] in state?.refresh() }
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating else { return }
            parent.state.refresh()
        }
    }
}

struct CodingWorkingCopyEditor: View {
    @Binding var text: String
    let enabled: Bool
    let sourcePath: String
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(CodingSyntaxColor.storageKey) private var syntaxEnabled = true
    @StateObject private var state: CodingDraftEditorState
    @AppStorage(CodingEditorPreferences.indentKey) private var indentStyle = CodingDraftIndentStyle.four
    @AppStorage(CodingEditorPreferences.fontSizeKey) private var rawFontSize = CodingEditorPreferences.defaultSize
    @AppStorage(CodingEditorPreferences.lineNumbersKey) private var lineNumbers = true

    init(text: Binding<String>, original: ProjectFile, enabled: Bool) {
        _text = text; self.enabled = enabled; sourcePath = original.id
        _state = StateObject(wrappedValue: CodingDraftEditorState(original: original.text))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Button(action: state.undo) { Image(systemName: "arrow.uturn.backward").frame(width: 23, height: 26) }
                    .buttonStyle(WorkspaceButtonStyle()).disabled(!state.canUndo || !enabled)
                    .accessibilityLabel("Undo working-copy edit").help("Undo (⌘Z)")
                Button(action: state.redo) { Image(systemName: "arrow.uturn.forward").frame(width: 23, height: 26) }
                    .buttonStyle(WorkspaceButtonStyle()).disabled(!state.canRedo || !enabled)
                    .accessibilityLabel("Redo working-copy edit").help("Redo (⇧⌘Z)")
                Divider().frame(height: 16)
                Picker("Indent", selection: $indentStyle) {
                    ForEach(CodingDraftIndentStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(!enabled)
                Button { state.find(.showFindInterface) } label: { Image(systemName: "magnifyingglass").frame(width: 24, height: 26) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Find in working copy").help("Find in working copy (⌘F)")
                Button { syntaxEnabled.toggle() } label: { Image(systemName: syntaxEnabled ? "paintbrush.pointed.fill" : "paintbrush.pointed").frame(width: 24, height: 26) }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Show syntax colors").accessibilityValue(syntaxEnabled ? "On" : "Off")
                    .help("Optional lexical colors; source bytes and undo are unchanged")
                Spacer(minLength: 0)
                Text("Original: " + state.originalNewline.rawValue + (state.currentNewline == state.originalNewline ? "" : " · Draft: " + state.currentNewline.rawValue)).font(.caption.monospaced()).foregroundStyle(Color.readableSecondary)
            }.padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.primary.opacity(0.035))
            Divider()
            CodingDraftNativeEditor(text: $text, state: state, indentStyle: indentStyle,
                                    preferredNewline: state.originalNewline, enabled: enabled,
                                    syntaxEnabled: syntaxEnabled, sourcePath: sourcePath, dark: colorScheme == .dark,
                                    fontSize: CodingEditorPreferences.fontSize(rawFontSize), showLineNumbers: lineNumbers)
                .accessibilityIdentifier("coding-working-copy-editor")
                .frame(minHeight: 145, maxHeight: .infinity)
            Divider()
            HStack(spacing: 8) {
                Text("Ln \(state.cursor.line), Col \(state.cursor.column)").font(.caption.monospacedDigit())
                Text("\(state.cursor.lineCount) lines").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                if state.cursor.selectedCharacters > 0 {
                    Text("\(state.cursor.selectedCharacters) selected").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                }
                Spacer(minLength: 0)
                if state.syntaxPartial { Text("Syntax partial").font(.caption2).foregroundStyle(Color.readableSecondary).help("Bounded lexical preview; no source is omitted.") }
                Text("\(state.cursor.bytes.formatted()) bytes").font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
            }.padding(.horizontal, 9).padding(.vertical, 6)
            if state.originalNewline == .crlf, state.currentNewline != .crlf {
                Text("Preview preserves the original uniform CRLF style for LF line breaks.")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                    .padding(.horizontal, 9).padding(.bottom, 6)
            }
            if let issue = state.issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent)
                    .padding(.horizontal, 9).padding(.bottom, 6)
            }
        }.background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
            .focusedSceneValue(\.codingDraftFind, CodingDraftFindCommands(
                find: { state.find(.showFindInterface) }, next: { state.find(.nextMatch) },
                previous: { state.find(.previousMatch) }, canFind: !text.isEmpty, canNavigate: !text.isEmpty))
    }
}
