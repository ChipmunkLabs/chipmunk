import Testing
import Foundation
import AppKit
import SwiftMath
@testable import ChipmunkCore

struct MathTypesettingTests {
    /// Every `$...$` / `$$...$$` span in the saved Green's theorem
    /// reply, in order. All must parse and typeset with SwiftMath (no
    /// fallback to source in the saved reply).
    private static let greenTheoremReplySpans = [
        "P\\,dx+Q\\,dy",
        "\\frac{\\partial Q}{\\partial x}-\\frac{\\partial P}{\\partial y}",
        "\\oint_C P(x,y)\\,dx + Q(x,y)\\,dy",
        "P",
        "dx",
        "Q",
        "dy",
        "D",
        "C",
        "C",
        "C",
        "P,Q",
        "\\oint_C P\\,dx + Q\\,dy = \\iint_D \\left( \\frac{\\partial Q}{\\partial x} - \\frac{\\partial P}{\\partial y} \\right) dA",
        "D",
        "Q_x - P_y",
        "Q",
        "x",
        "P",
        "y",
        "C",
        "P",
        "Q",
        "\\to",
        "+",
        "\\to",
        "-",
        "\\displaystyle \\frac{\\partial Q}{\\partial x} - \\frac{\\partial P}{\\partial y}",
        "\\iint_D \\left( Q_x - P_y \\right) dA",
        "C",
        "\\oint_C -y\\,dx + x\\,dy",
        "C",
        "x^2+y^2=1",
        "P = -y",
        "Q = x",
        "\\frac{\\partial Q}{\\partial x} = 1, \\qquad \\frac{\\partial P}{\\partial y} = -1",
        "Q_x - P_y = 1 - (-1) = 2",
        "\\oint_C -y\\,dx + x\\,dy = \\iint_D 2\\,dA = 2 \\times (\\text{area of disk}) = 2\\pi(1)^2 = 2\\pi.",
        "\\oint_C (x^2+y^2)\\,dx + (x^2+y^2)\\,dy",
        "C",
        "[0,2]\\times[0,1]",
        "P = x^2+y^2",
        "Q = x^2+y^2",
        "Q_x = 2x, \\qquad P_y = 2y \\implies Q_x - P_y = 2x - 2y",
        "\\begin{aligned}\n\\oint_C &= \\int_{x=0}^{2}\\int_{y=0}^{1} 2(x-y)\\,dy\\,dx \\\\\n&= \\int_0^2 \\left[2xy - y^2\\right]_{y=0}^{1} dx\n= \\int_0^2 (2x-1)\\,dx = 2.\n\\end{aligned}",
        "P = -\\frac{y}{2}",
        "Q = \\frac{x}{2}",
        "Q_x - P_y = \\frac12 - (-\\frac12) = 1",
        "\\text{Area}(D) = \\iint_D 1\\,dA = \\oint_C -\\frac{y}{2}dx + \\frac{x}{2}dy = \\frac12 \\oint_C x\\,dy - y\\,dx.",
        "\\text{Area} = \\oint_C x\\,dy = -\\oint_C y\\,dx",
        "x=a\\cos t,\\; y=b\\sin t",
        "\\pi ab",
        "Q_x - P_y = 0",
        "0",
        "P",
        "Q",
        "D",
        "\\frac{1}{x^2+y^2}",
        "\\to",
        "P,Q",
        "\\to",
        "\\to",
        "Q_x-P_y",
    ]

    @Test func greenTheoremReplyMathAllParses() {
        #expect(Self.greenTheoremReplySpans.count == 62)
        for span in Self.greenTheoremReplySpans {
            var error: NSError?
            let mathList = MTMathListBuilder.build(fromString: span, error: &error)
            #expect(error == nil && mathList != nil, "failed to parse: \(span)")
        }
    }

    @Test func greenTheoremReplyMathTypesetsWithBundledFont() {
        // Verifies SwiftMath's bundled math fonts load and every span in
        // the saved reply produces a display image (no blank fallback).
        MTLayoutConventions.current = .tex
        let font = MTFontManager().latinModernFont(withSize: 13)
        font?.fallbackFont = NSFont.systemFont(ofSize: 13)
        #expect(font != nil, "SwiftMath's bundled math font did not load")
        for span in Self.greenTheoremReplySpans {
            let image = MTMathImage(latex: span, fontSize: 13, textColor: .black,
                                    labelMode: .display)
            let (error, rendered) = image.asImage()
            #expect(error == nil && rendered != nil, "failed to typeset: \(span)")
        }
    }

    @Test func referenceFixtureConstructsParse() {
        // `\boxed`, scalable delimiters, adjacent integrals, evaluation
        // bounds at the closing bracket, compact inline fractions, and
        // aligned rows.
        let expressions = [
            #"\boxed{\oint_C P\,dx + Q\,dy = \iint_D \left( \frac{\partial Q}{\partial x} - \frac{\partial P}{\partial y} \right) dA}"#,
            #"\left( \frac{a}{b} \right) \quad \left[ \frac{x}{2} \right]_{0}^{1} \quad \left\{ \frac{1}{x^2+y^2} \right\}"#,
            #"\int_{x=0}^{2}\int_{y=0}^{1} 2(x-y)\,dy\,dx"#,
            #"\int_0^2 \left[2xy - y^2\right]_{y=0}^{1} dx"#,
            #"P = -\frac{y}{2}"#,
            #"Q = \frac{x}{2}"#,
            #"Q_x - P_y = \frac12 - (-\frac12) = 1"#,
            #"\begin{aligned} a &= b \\ c &= d \end{aligned}"#,
        ]
        for expression in expressions {
            var error: NSError?
            let mathList = MTMathListBuilder.build(fromString: expression, error: &error)
            #expect(error == nil && mathList != nil, "failed to parse: \(expression)")
        }
    }

    @Test func unsupportedOrMalformedMathReportsError() {
        // Unknown commands, unbalanced braces, and an unclosed
        // delimiter must error so the view falls back to readable
        // source instead of rendering broken math.
        let badExpressions = [
            #"\nosuchcommand{x}"#,
            #"\frac{x}{y"#,
            #"\left( x"#,
        ]
        for expression in badExpressions {
            var error: NSError?
            let mathList = MTMathListBuilder.build(fromString: expression, error: &error)
            #expect(mathList == nil || error != nil, "expected a parse error: \(expression)")
        }
    }
}
