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

    var body: some View {
        if MathTypesetting.canRender(source) {
            SwiftMathLabel(source: source, display: display)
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

/// SwiftMath's `MTMathUILabel` wrapped for SwiftUI. Display math gets
/// the proposed width as its wrapping width so long equations wrap
/// instead of clipping; inline math keeps its intrinsic single-line
/// size so the surrounding `FlowLayout` can break between segments.
private struct SwiftMathLabel: NSViewRepresentable {
    let source: String
    let display: Bool

    func makeNSView(context: Context) -> MTMathUILabel {
        _ = MathTypesetting.configureLayout
        let view = MTMathUILabel()
        // MathView handles unsupported source itself; never paint the
        // library's red parser error inside a reply.
        view.displayErrorInline = false
        view.labelMode = display ? .display : .text
        view.textAlignment = .left
        view.textColor = .labelColor
        view.font = MathTypesetting.font(size: MathTypesetting.bodyFontSize)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        return view
    }

    func updateNSView(_ view: MTMathUILabel, context: Context) {
        _ = MathTypesetting.configureLayout
        if view.latex != source {
            view.latex = source
        }
        let mode: MTMathUILabelMode = display ? .display : .text
        if view.labelMode != mode {
            view.labelMode = mode
        }
        let fontSize = MathTypesetting.bodyFontSize
        if view.font?.fontSize != fontSize {
            view.font = MathTypesetting.font(size: fontSize)
        }
        view.textColor = .labelColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MTMathUILabel, context: Context) -> CGSize? {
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
