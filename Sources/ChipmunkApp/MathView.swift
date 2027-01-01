import SwiftUI
import AppKit
import SwiftMath

/// Renders a TeX expression (the inside of `$...$` or `$$...$$`) with
/// SwiftMath's native AppKit label: real TeX spacing, scalable
/// delimiters, `\boxed`, stacked fractions, integral limits, and
/// `\begin{aligned}` rows. When the TeX is malformed or uses a
/// construct SwiftMath does not support, the view shows the readable
/// source instead of failing.
struct MathView: View {
    let source: String
    /// Display style: display math centers and wraps long equations;
    /// inline math stays at text/script style and flows with prose.
    let display: Bool
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard

    var body: some View {
        if MathTypesetting.canRender(source) {
            SwiftMathLabel(source: source, display: display, scale: reading.scale)
        } else if display {
            Text(source)
        } else {
            Text("$\(source)$")
        }
    }
}

/// Shared SwiftMath setup: TeX layout conventions, the math font with
/// a system-font fallback (offline, from the bundled fonts), and a
/// parse check so malformed or unsupported math falls back to source.
private enum MathTypesetting {
    /// Configure once before any typesetting. `.tex` gives compact
    /// inline fractions and side limits in text style, matching
    /// standard TeX/KaTeX (the default `.readable` makes inline math
    /// much taller).
    static let configureLayout: Void = {
        MTLayoutConventions.current = .tex
    }()

    static var bodyFontSize: CGFloat {
        NSFont.preferredFont(forTextStyle: .body).pointSize
    }

    static func font(size: CGFloat) -> MTFont? {
        let font = MTFontManager().latinModernFont(withSize: size)
        font?.fallbackFont = NSFont.systemFont(ofSize: size)
        return font
    }

    /// True only when the math font bundle loads and SwiftMath parses
    /// the expression. An unknown command, unbalanced braces, or a
    /// missing `\right` returns an error and hides the math, so the
    /// caller falls back to readable source.
    static let hasMathFont: Bool = {
        _ = configureLayout
        return font(size: bodyFontSize) != nil
    }()

    private static let renderableCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 256
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    static func canRender(_ source: String) -> Bool {
        _ = configureLayout
        guard hasMathFont,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let key = source as NSString
        if let cached = renderableCache.object(forKey: key) {
            return cached.boolValue
        }
        var error: NSError?
        let mathList = MTMathListBuilder.build(fromString: source, error: &error)
        let renderable = error == nil && mathList != nil
        renderableCache.setObject(NSNumber(value: renderable), forKey: key,
                                  cost: source.utf8.count + 64)
        return renderable
    }
}

/// Raw Markdown text copied when a rendered equation is selected.
enum MathLatexCopy {
    static func text(source: String, display: Bool) -> String {
        display ? "$$\(source)$$" : "$\(source)$"
    }
}

/// SwiftMath's `MTMathUILabel` wrapped for SwiftUI. Display math gets
/// the proposed width as its wrapping width so long equations wrap
/// instead of clipping; inline math keeps its intrinsic single-line
/// size so the surrounding `FlowLayout` can break between segments.
private struct SwiftMathLabel: NSViewRepresentable {
    let source: String
    let display: Bool
    let scale: CGFloat

    func makeNSView(context: Context) -> SelectableMathView {
        _ = MathTypesetting.configureLayout
        let view = SelectableMathView()
        view.labelMode = display ? .display : .text
        view.font = MathTypesetting.font(size: MathTypesetting.bodyFontSize * scale)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.refreshAppearance()
        return view
    }

    func updateNSView(_ view: SelectableMathView, context: Context) {
        _ = MathTypesetting.configureLayout
        if view.latex != source {
            view.latex = source
        }
        let mode: MTMathUILabelMode = display ? .display : .text
        if view.labelMode != mode {
            view.labelMode = mode
        }
        let fontSize = MathTypesetting.bodyFontSize * scale
        if view.font?.fontSize != fontSize {
            view.font = MathTypesetting.font(size: fontSize)
        }
        view.copyText = MathLatexCopy.text(source: source, display: display)
        view.refreshAppearance()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelectableMathView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? .infinity
        let wrapWidth: CGFloat = display && proposedWidth.isFinite && proposedWidth > 0
            ? proposedWidth
            : 0
        if abs(nsView.preferredMaxLayoutWidth - wrapWidth) > 0.01 {
            nsView.preferredMaxLayoutWidth = wrapWidth
        }
        let measured = nsView.sizeThatFits(
            CGSize(width: wrapWidth,
                   height: proposal.height ?? .greatestFiniteMagnitude)
        )
        guard measured.width.isFinite, measured.height.isFinite,
              measured.width >= 0, measured.height >= 0 else {
            return nil
        }
        return CGSize(width: ceil(measured.width), height: ceil(measured.height))
    }
}

/// Rendered math that behaves like selectable text: clicking an equation
/// highlights it as a whole, Command-C copies its Markdown LaTeX source,
/// and the context menu offers Copy LaTeX. SwiftMath draws glyphs rather
/// than text runs, so selection is handled by this container instead of
/// an NSTextView.
final class SelectableMathView: NSView {
    let mathLabel: MTMathUILabel
    var copyText: String = "" {
        didSet { updateAccessibility() }
    }
    /// Overridable so tests can use a private pasteboard.
    var pasteboard: NSPasteboard = .general
    private(set) var isFormulaSelected = false

    override init(frame frameRect: NSRect) {
        mathLabel = MTMathUILabel()
        super.init(frame: frameRect)
        configureInteraction()
    }

    required init?(coder: NSCoder) {
        mathLabel = MTMathUILabel()
        super.init(coder: coder)
        configureInteraction()
    }

    private func configureInteraction() {
        // MathView handles unsupported source itself; never paint the
        // library's red parser error inside a reply.
        mathLabel.displayErrorInline = false
        mathLabel.textAlignment = .left
        mathLabel.autoresizingMask = [.width, .height]
        mathLabel.setAccessibilityElement(false)
        addSubview(mathLabel)

        toolTip = "Click to select this equation. Press Command-C or right-click to copy its LaTeX source."
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityHelp("Click to select, then press Command-C to copy the LaTeX source.")
        updateAccessibility()
    }

    var latex: String {
        get { mathLabel.latex }
        set { mathLabel.latex = newValue }
    }

    var labelMode: MTMathUILabelMode {
        get { mathLabel.labelMode }
        set { mathLabel.labelMode = newValue }
    }

    var font: MTFont? {
        get { mathLabel.font }
        set { mathLabel.font = newValue }
    }

    var preferredMaxLayoutWidth: CGFloat {
        get { mathLabel.preferredMaxLayoutWidth }
        set { mathLabel.preferredMaxLayoutWidth = newValue }
    }

    override func layout() {
        super.layout()
        mathLabel.frame = bounds
    }

    func sizeThatFits(_ size: CGSize) -> CGSize {
        mathLabel.sizeThatFits(size)
    }

    override var intrinsicContentSize: CGSize {
        mathLabel.intrinsicContentSize
    }

    override var fittingSize: CGSize {
        mathLabel.fittingSize
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === self || hit === mathLabel ? self : nil
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            setFormulaSelected(false)
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        setFormulaSelected(true)
    }

    override func mouseDragged(with event: NSEvent) {
        // The whole equation stays selected while dragging, like a
        // single unbreakable text run.
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        setFormulaSelected(true)
        super.rightMouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // Control-click opens the context menu without a rightMouseDown.
        window?.makeFirstResponder(self)
        setFormulaSelected(true)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 8, modifiers == .command {
            copy(nil)
            return
        }
        if event.keyCode == 53, modifiers.isEmpty {
            window?.makeFirstResponder(nil)
            return
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        guard !copyText.isEmpty else { return }
        _ = MessageClipboard.copy(copyText, to: pasteboard)
    }

    override func selectAll(_ sender: Any?) {
        setFormulaSelected(true)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(
            title: "Copy LaTeX",
            action: #selector(copy(_:)),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        if isFormulaSelected {
            NSColor.selectedTextBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        }
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func refreshAppearance() {
        mathLabel.textColor = isFormulaSelected ? .selectedTextColor : .labelColor
        needsDisplay = true
    }

    private func setFormulaSelected(_ selected: Bool) {
        guard isFormulaSelected != selected else { return }
        isFormulaSelected = selected
        refreshAppearance()
    }

    private func updateAccessibility() {
        setAccessibilityLabel("LaTeX equation")
        setAccessibilityValue(copyText)
    }
}
