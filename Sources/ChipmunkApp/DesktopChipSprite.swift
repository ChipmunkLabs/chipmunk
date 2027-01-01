import CoreGraphics
import Foundation
import ImageIO

/// Render the existing original plush mascot as a new full-body companion.
/// Only a public activity pose and bounded frame number reach the artwork.
/// The transparent bitmap is also the hit mask (no invisible window clicks).
struct DesktopChipSprite {
    static let side = 256
    let image: CGImage?
    let pixelSide: Int
    let prefersNearestNeighbor: Bool
    private let alpha: [UInt8]

    func opaque(x: Int, y: Int) -> Bool {
        guard (0..<pixelSide).contains(x), (0..<pixelSide).contains(y) else { return false }
        // A soft fur fringe is visible but does not grab mouse input.
        return alpha[y * pixelSide + x] >= 52
    }

    init(_ pose: PetStatus, frame: Int, appearance: DesktopChipAppearance = .plush,
         personal: CGImage? = nil) {
        if appearance == .pixel {
            let pixel = DesktopChipPixel(pose, frame: frame)
            image = pixel.image; alpha = pixel.alpha; pixelSide = DesktopChipPixel.side
            prefersNearestNeighbor = true
            return
        }
        let side = Self.side
        pixelSide = side
        prefersNearestNeighbor = false
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
            image = nil; alpha = [UInt8](repeating: 0, count: side * side); return
        }
        canvas.setAllowsAntialiasing(true)
        canvas.setShouldAntialias(true)
        canvas.interpolationQuality = .high
        canvas.translateBy(x: 0, y: CGFloat(side))
        canvas.scaleBy(x: CGFloat(side) / 100, y: -CGFloat(side) / 100)
        let art = Art(context: canvas)
        if appearance == .personal, let personal { art.drawPersonal(personal, pose: pose, frame: frame) }
        else { art.draw(pose, frame: frame) }
        if let data = canvas.data?.assumingMemoryBound(to: UInt8.self) {
            alpha = (0..<(side * side)).map { data[$0 * 4 + 3] }
        } else { alpha = [UInt8](repeating: 0, count: side * side) }
        image = canvas.makeImage()
    }

    // These are original bundled project assets, not a downloaded image.
    private static func load(_ name: String) -> CGImage? {
        guard let path = Bundle.module.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(path as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    private static let head = load("Chip")
    private static let bodyTexture = load("ChipFur")?.cropping(to: CGRect(x: 136, y: 174, width: 200, height: 180))
    private static let creamTexture = head?.cropping(to: CGRect(x: 83, y: 216, width: 75, height: 70))

    private struct Art {
        let context: CGContext
        private let space = CGColorSpaceCreateDeviceRGB()
        private func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(red: CGFloat((rgb >> 16) & 255) / 255,
                    green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }

        private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            .init(x: x, y: y, width: w, height: h)
        }
        private func ellipse(_ bounds: CGRect) -> CGPath { CGPath(ellipseIn: bounds, transform: nil) }
        private func round(_ bounds: CGRect, _ radius: CGFloat) -> CGPath {
            CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }

        private func fill(_ path: CGPath, _ tint: UInt32, alpha: CGFloat = 1) {
            context.setFillColor(color(tint, alpha))
            context.addPath(path)
            context.fillPath()
        }
        private func line(_ points: [CGPoint], tint: UInt32, width: CGFloat, alpha: CGFloat = 1) {
            guard let first = points.first else { return }
            context.beginPath()
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
            context.setStrokeColor(color(tint, alpha)); context.setLineWidth(width)
            context.setLineCap(.round); context.setLineJoin(.round); context.strokePath()
        }
        private func stroke(_ path: CGPath, tint: UInt32, width: CGFloat, alpha: CGFloat = 1) {
            context.addPath(path); context.setStrokeColor(color(tint, alpha)); context.setLineWidth(width)
            context.setLineCap(.round); context.setLineJoin(.round); context.strokePath()
        }

        /// All geometry uses a top-left design coordinate system; CGImage
        /// is flipped locally to retain the original PNG orientation.
        private func bitmap(_ image: CGImage, in bounds: CGRect, opacity: CGFloat = 1) {
            context.saveGState()
            context.setAlpha(opacity)
            context.translateBy(x: bounds.minX, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: bounds.size))
            context.restoreGState()
        }

        private func shade(_ path: CGPath, bounds: CGRect, colors: [CGColor],
                           center: CGPoint? = nil, radius: CGFloat? = nil) {
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return }
            context.saveGState()
            context.addPath(path); context.clip()
            let light = center ?? CGPoint(x: bounds.minX + bounds.width * 0.30, y: bounds.minY + bounds.height * 0.24)
            context.drawRadialGradient(gradient, startCenter: light, startRadius: 0,
                                       endCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                                       endRadius: radius ?? max(bounds.width, bounds.height) * 0.72,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.restoreGState()
        }

        /// Sculpt a pillow-like shape using the same warm fur from the
        /// shipped portrait, radial light and subtle edge occlusion.
        private func plush(_ bounds: CGRect, cream: Bool = false, angle: CGFloat = 0) {
            context.saveGState()
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.rotate(by: angle)
            let shapeBounds = rect(-bounds.width/2, -bounds.height/2, bounds.width, bounds.height)
            furVolume(ellipse(shapeBounds), bounds: shapeBounds, cream: cream)
            context.restoreGState()
        }

        private func furVolume(_ shape: CGPath, bounds shapeBounds: CGRect, cream: Bool = false) {
            shade(shape, bounds: shapeBounds,
                  colors: cream ? [color(0xfff5df), color(0xffdfae), color(0xce9a60)]
                                : [color(0xffcf84), color(0xeea247), color(0xbb632b), color(0x86451d)])
            // Sample the portrait at a consistent fur scale instead of
            // squeezing the same large crop into tiny paws and feet.
            if let source = cream ? DesktopChipSprite.creamTexture : DesktopChipSprite.bodyTexture {
                let width = min(source.width, max(8, Int((shapeBounds.width * 3.4).rounded(.up))))
                let height = min(source.height, max(8, Int((shapeBounds.height * 3.4).rounded(.up))))
                let sample = source.cropping(to: CGRect(x: (source.width-width)/2,
                                                        y: (source.height-height)/2,
                                                        width: width, height: height)) ?? source
                context.saveGState()
                context.addPath(shape); context.clip()
                bitmap(sample, in: shapeBounds, opacity: cream ? 0.83 : 0.90)
                // Multiply dimensional shadows over the fur, retaining hair
                // detail instead of flattening it with an opaque color wash.
                context.setBlendMode(.multiply)
                shade(shape, bounds: shapeBounds,
                      colors: [color(0xffffff, 0), color(0xca935c, 0.09),
                               color(0x854725, cream ? 0.34 : 0.56)],
                      radius: max(shapeBounds.width, shapeBounds.height)*0.57)
                context.setBlendMode(.screen)
                shade(shape, bounds: shapeBounds,
                      colors: [color(0xffedc6, 0.20), color(0xffdb91, 0.04),
                               color(0xfff4df, 0)],
                      radius: max(shapeBounds.width, shapeBounds.height)*0.48)
                context.restoreGState()
            }
        }

        /// A single continuous forelimb: softly curved shoulder, broad elbow,
        /// tapered wrist and a small rounded mitten. No separate ball-shaped
        /// hand or hard wrist seam. Mirroring keeps the same anatomy both sides.
        private func forepaw(right: Bool, tipX: CGFloat, tipY: CGFloat, shoulderY: CGFloat, relaxed: Bool) {
            context.saveGState()
            if right {
                context.translateBy(x: 108, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
            let paw = CGMutablePath()
            paw.move(to: CGPoint(x: 35, y: shoulderY))
            if relaxed {
                // At rest, let the little paw hang in a soft taper, rather than
                // curling a thick mitten horizontally against the stomach.
                paw.addCurve(to: CGPoint(x: 29, y: shoulderY+9),
                             control1: CGPoint(x: 31, y: shoulderY-0.5),
                             control2: CGPoint(x: 28, y: shoulderY+4))
                paw.addCurve(to: CGPoint(x: 33, y: tipY+1.5),
                             control1: CGPoint(x: 29, y: tipY-5),
                             control2: CGPoint(x: 30, y: tipY+0.5))
                paw.addCurve(to: CGPoint(x: 40.5, y: tipY-1),
                             control1: CGPoint(x: 35.5, y: tipY+4),
                             control2: CGPoint(x: 40, y: tipY+2))
                paw.addCurve(to: CGPoint(x: 39.5, y: shoulderY+8),
                             control1: CGPoint(x: 41.5, y: tipY-4.5),
                             control2: CGPoint(x: 39, y: shoulderY+12))
                paw.addQuadCurve(to: CGPoint(x: 35, y: shoulderY),
                                 control: CGPoint(x: 40, y: shoulderY+0.5))
                paw.closeSubpath()
                furVolume(paw, bounds: paw.boundingBoxOfPath)
                context.restoreGState()
                return
            }
            paw.addCurve(to: CGPoint(x: 27, y: shoulderY+10),
                         control1: CGPoint(x: 29, y: shoulderY-1),
                         control2: CGPoint(x: 25, y: shoulderY+5))
            paw.addCurve(to: CGPoint(x: tipX-6, y: tipY+5),
                         control1: CGPoint(x: 27, y: tipY+2),
                         control2: CGPoint(x: tipX-12, y: tipY+7))
            paw.addCurve(to: CGPoint(x: tipX, y: tipY),
                         control1: CGPoint(x: tipX-1, y: tipY+6),
                         control2: CGPoint(x: tipX+2, y: tipY+3))
            paw.addCurve(to: CGPoint(x: tipX-5, y: tipY-4.5),
                         control1: CGPoint(x: tipX-0.5, y: tipY-3),
                         control2: CGPoint(x: tipX-2.5, y: tipY-4.5))
            paw.addCurve(to: CGPoint(x: 35, y: shoulderY+7),
                         control1: CGPoint(x: tipX-9, y: tipY-4.5),
                         control2: CGPoint(x: 35.5, y: shoulderY+10))
            paw.addQuadCurve(to: CGPoint(x: 35, y: shoulderY),
                             control: CGPoint(x: 38, y: shoulderY+2))
            paw.closeSubpath()
            furVolume(paw, bounds: paw.boundingBoxOfPath)
            context.restoreGState()
        }

        private func acorn(_ x: CGFloat, _ y: CGFloat, scale: CGFloat = 1, angle: CGFloat = -0.12) {
            context.saveGState()
            context.translateBy(x: x, y: y); context.rotate(by: angle)
            context.scaleBy(x: scale, y: scale)
            let nut = rect(-5, -2, 10, 13)
            shade(ellipse(nut), bounds: nut, colors: [color(0xffc477), color(0xc27a3d), color(0x7b3d19)])
            let cap = rect(-6, -4, 12, 7)
            shade(ellipse(cap), bounds: cap, colors: [color(0xaa6836), color(0x794823), color(0x482916)])
            line([CGPoint(x: 0, y: -3), CGPoint(x: 1, y: -6)], tint: 0x6e4023, width: 1.8)
            for i in [-3, 0, 3] { fill(ellipse(rect(CGFloat(i)-0.7, -2.5, 1.4, 1.1)), 0xd5a06a, alpha: 0.5) }
            context.restoreGState()
        }

        private func badge(_ kind: PetStatus, x: CGFloat, y: CGFloat, phase: CGFloat) {
            let palette: (UInt32, UInt32)
            switch kind {
            case .error: palette = (0xf58b78, 0xbb4d46)
            case .paused, .disconnected: palette = (0x91b8dc, 0x5379ae)
            case .waiting: palette = (0xffd396, 0xe39a4c)
            default: palette = (0xf8d591, 0xc57c38)
            }
            context.saveGState()
            context.translateBy(x: x, y: y)
            let disk = rect(-9.4, -9.4, 18.8, 18.8)
            shade(ellipse(disk), bounds: disk, colors: [color(0xfff5e5, 0.96), color(palette.0), color(palette.1)])
            stroke(ellipse(disk.insetBy(dx: 0.7, dy: 0.7)), tint: 0xfff1d3, width: 0.85, alpha: 0.8)
            let white: UInt32 = kind == .waiting ? 0x70401d : 0xfff9ed
            switch kind {
            case .error:
                line([CGPoint(x: 0, y: -4.5), CGPoint(x: 0, y: 1.3)], tint: white, width: 2.5)
                fill(ellipse(rect(-1.25, 3, 2.5, 2.5)), white)
            case .paused:
                for x: CGFloat in [-3.3, 1] { fill(round(rect(x, -4.8, 2.3, 9.6), 1.1), white) }
            case .waiting:
                let path = CGMutablePath()
                path.move(to: CGPoint(x: -3.5, y: -2.6))
                path.addCurve(to: CGPoint(x: 0.2, y: 0.8), control1: CGPoint(x: -4, y: -7.5), control2: CGPoint(x: 6, y: -5.7))
                path.addQuadCurve(to: CGPoint(x: 0.2, y: 2), control: CGPoint(x: 0.1, y: 1.3))
                stroke(path, tint: white, width: 2)
                fill(ellipse(rect(-0.95, 4, 2.2, 2.2)), white)
            case .disconnected:
                line([CGPoint(x: -5, y: 0), CGPoint(x: -2, y: -3), CGPoint(x: 0, y: -3)], tint: white, width: 1.8)
                line([CGPoint(x: 5, y: 0), CGPoint(x: 2, y: 3), CGPoint(x: 0, y: 3)], tint: white, width: 1.8)
                line([CGPoint(x: -4, y: -5), CGPoint(x: 4, y: 5)], tint: white, width: 1.5)
            default: break
            }
            context.restoreGState()
        }

        private func sparkle(_ x: CGFloat, _ y: CGFloat, size: CGFloat) {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x, y: y - size))
            p.addQuadCurve(to: CGPoint(x: x + size, y: y), control: CGPoint(x: x + size*0.16, y: y - size*0.16))
            p.addQuadCurve(to: CGPoint(x: x, y: y + size), control: CGPoint(x: x + size*0.16, y: y + size*0.16))
            p.addQuadCurve(to: CGPoint(x: x - size, y: y), control: CGPoint(x: x - size*0.16, y: y + size*0.16))
            p.addQuadCurve(to: CGPoint(x: x, y: y - size), control: CGPoint(x: x - size*0.16, y: y - size*0.16))
            p.closeSubpath()
            shade(p, bounds: rect(x-size, y-size, size*2, size*2),
                  colors: [color(0xffffdb), color(0xffca72), color(0xd88438)])
        }

        private func sleepMark(_ x: CGFloat, _ y: CGFloat, size: CGFloat) {
            line([CGPoint(x: x, y: y), CGPoint(x: x+size, y: y),
                  CGPoint(x: x, y: y+size), CGPoint(x: x+size, y: y+size)],
                 tint: 0x8f9bb7, width: 1.35, alpha: 0.9)
        }

        private func drawPaper(_ x: CGFloat, _ y: CGFloat, tilt: CGFloat, phase: CGFloat) {
            context.saveGState(); context.translateBy(x: x, y: y); context.rotate(by: tilt)
            let paper = rect(-10, -6, 20, 13)
            shade(round(paper, 3), bounds: paper, colors: [color(0xfff6e2), color(0xf4d6a6)])
            for n: CGFloat in [0, 3.1, 6.2] {
                line([CGPoint(x: -6, y: -2+n), CGPoint(x: 3+n*0.3, y: -2+n)], tint: 0xa5896b, width: 0.85)
            }
            line([CGPoint(x: 4+phase, y: 3), CGPoint(x: 13+phase, y: -8)], tint: 0x8d5128, width: 3)
            line([CGPoint(x: 5+phase, y: 1.6), CGPoint(x: 13+phase, y: -8)], tint: 0xe9ab54, width: 1.6)
            context.restoreGState()
        }

        private func magnifier(_ x: CGFloat, _ y: CGFloat, phase: CGFloat, angle: CGFloat = 0.2) {
            context.saveGState(); context.translateBy(x: x, y: y); context.rotate(by: angle + phase*0.02)
            line([CGPoint(x: 4.5, y: 4.5), CGPoint(x: 10.5, y: 12)], tint: 0x754726, width: 4)
            line([CGPoint(x: 4.7, y: 4.6), CGPoint(x: 9.7, y: 11)], tint: 0xd9934c, width: 1.4)
            let glass = rect(-7.2, -7.2, 14.4, 14.4)
            fill(ellipse(glass), 0x729aaf, alpha: 0.28)
            stroke(ellipse(glass), tint: 0x6e4d32, width: 2.3)
            stroke(ellipse(glass.insetBy(dx: 0.8, dy: 0.8)), tint: 0xf6d39c, width: 0.9)
            let shine = CGMutablePath(); shine.move(to: CGPoint(x: -4, y: -1))
            shine.addQuadCurve(to: CGPoint(x: 0, y: -4.6), control: CGPoint(x: -3.8, y: -4.4))
            stroke(shine, tint: 0xffffff, width: 1.2, alpha: 0.83)
            context.restoreGState()
        }

        private func listening(_ x: CGFloat, _ y: CGFloat, phase: CGFloat) {
            for index in 0..<3 {
                let height: CGFloat = 5 + CGFloat(index == 1 ? 4 : 0) + phase
                let bar = rect(x + CGFloat(index)*3.7, y-height/2, 2.3, height)
                shade(round(bar, 1.1), bounds: bar, colors: [color(0xbbe0c2), color(0x559d83)])
            }
        }

        /// User art stays unchanged; only small dimensional bob/tilt and
        /// an activity marker are composited around it on the transparent panel.
        func drawPersonal(_ image: CGImage, pose: PetStatus, frame: Int) {
            let t = CGFloat(((frame % 8) + 8) % 8) / 8
            let wave = sin(t * .pi * 2)
            context.saveGState()
            context.translateBy(x: 50, y: 50 - (pose == .complete ? 2.5 : 1.1)*wave)
            context.rotate(by: pose == .resting ? -0.07 : wave*0.012)
            bitmap(image, in: rect(-42, -42, 84, 84))
            context.restoreGState()
            switch pose {
            case .idle: break
            case .resting: sleepMark(80, 7-wave, size: 6)
            case .listening: listening(80, 12, phase: wave)
            case .thinking: acorn(86, 13-wave, scale: 0.8)
            case .writing: drawPaper(80, 12, tilt: -0.05, phase: wave)
            case .checking: magnifier(84, 12, phase: wave)
            case .delegating: acorn(81, 13, scale: 0.7); acorn(91, 15, scale: 0.65)
            case .waiting, .error, .paused, .disconnected: badge(pose, x: 87, y: 12, phase: wave)
            case .complete: sparkle(86, 10, size: 6); sparkle(11, 17, size: 4)
            }
        }

        func draw(_ pose: PetStatus, frame: Int) {
            let t = CGFloat(((frame % 8) + 8) % 8) / 8
            let wave = sin(t * .pi * 2)
            let bounce = max(0, sin(t * .pi))
            let resting = pose == .resting
            let jump: CGFloat = pose == .complete ? -3.2*bounce : -0.9*wave
            let tilt: CGFloat
            switch pose {
            case .resting: tilt = -0.17
            case .error: tilt = -0.10
            case .thinking: tilt = 0.10 + 0.025*wave
            case .checking: tilt = 0.045
            case .writing: tilt = 0.05
            default: tilt = 0.018*wave
            }
            context.saveGState()
            context.translateBy(x: 0, y: jump)

            // All major shapes are fuzzy shaded volumes. Body is behind
            // the existing Chip head (which already includes one tail).
            plush(rect(27, resting ? 60 : 53, 52, resting ? 31 : 41))
            plush(rect(41, resting ? 68 : 64, 25, resting ? 22 : 26), cream: true)
            plush(rect(29, 86, 19, 10), angle: -0.09)
            plush(rect(62, 86, 19, 10), angle: 0.09)
            // Both front limbs are continuous soft shapes; tuck the shoulder
            // under the portrait so only the relaxed forearm and mitten show.
            let shoulderY: CGFloat = resting ? 69 : 63
            let left: (CGFloat, CGFloat)
            let right: (CGFloat, CGFloat)
            switch pose {
            case .idle, .complete:
                left = (49, 78); right = (49, 78)
            case .writing:
                left = (46, 79); right = (46, 77 + 0.7*wave)
            case .checking:
                left = (43, 81); right = (39, 74)
            case .delegating:
                left = (45, 75-wave); right = (45, 75+wave)
            case .resting:
                left = (45, 83); right = (45, 83)
            case .listening:
                left = (43, 79); right = (43, 82)
            default:
                left = (43, 82); right = (43, 82)
            }
            let relaxed = ![.idle, .complete, .writing, .checking, .delegating, .resting].contains(pose)
            forepaw(right: false, tipX: left.0, tipY: left.1, shoulderY: shoulderY, relaxed: relaxed || pose == .checking)
            forepaw(right: true, tipX: right.0, tipY: right.1, shoulderY: shoulderY, relaxed: relaxed)

            context.saveGState()
            context.translateBy(x: 50, y: resting ? 37 : 34)
            context.rotate(by: tilt)
            if resting { context.scaleBy(x: 1.015, y: 0.93) }
            if let head = DesktopChipSprite.head {
                bitmap(head, in: rect(-43, -38, 86, 86))
            } else {
                // Packaging validation catches missing art; keep a gentle
                // original geometric fallback rather than a blank target.
                plush(rect(-31, -24, 67, 65))
                plush(rect(-32, -31, 19, 21))
                plush(rect(19, -31, 19, 21))
                plush(rect(-24, 1, 28, 23), cream: true)
                plush(rect(7, 1, 28, 23), cream: true)
                for x: CGFloat in [-11, 19] {
                    let eye = rect(x, -8, 8, 11)
                    shade(ellipse(eye), bounds: eye, colors: [color(0x604126), color(0x160e07)])
                    fill(ellipse(rect(x+2, -7, 2.5, 2.5)), 0xffffff)
                }
                fill(ellipse(rect(6, 3, 6, 4)), 0x5b2b14)
            }
            if resting || (pose == .idle && frame % 8 == 7) {
                // Warm textured eyelids preserve the actual portrait's
                // visual identity, then a soft closed-eye seam.
                for eye in [CGPoint(x: -1.4, y: 5.1), CGPoint(x: 20.9, y: 3.9)] {
                    let lid = rect(eye.x - 4, eye.y - 5.8, 8.6, 12.5)
                    plush(lid)
                    let seam = CGMutablePath()
                    seam.move(to: CGPoint(x: eye.x-2.5, y: eye.y+0.7))
                    seam.addQuadCurve(to: CGPoint(x: eye.x+3.7, y: eye.y+0.7), control: CGPoint(x: eye.x+0.5, y: eye.y+3))
                    stroke(seam, tint: 0x70441c, width: 1.05, alpha: 0.88)
                }
            }
            context.restoreGState()

            // Props sit over the continuous paws, not over extra hand balls.
            switch pose {
            case .idle: acorn(54, 76, scale: 0.94)
            case .resting:
                sleepMark(75, 9-wave, size: 5); sleepMark(85, 5-wave, size: 7)
            case .listening: listening(83, 18, phase: 1.4*wave)
            case .thinking: acorn(86, 18-bounce*2, scale: 0.89, angle: 0.16*wave)
            case .writing: drawPaper(55, 78, tilt: -0.10, phase: 0.7*wave)
            case .checking: magnifier(76, 58, phase: wave, angle: 0.65)
            case .delegating:
                acorn(39, 76-wave, scale: 0.88, angle: -0.16)
                acorn(68, 74+wave, scale: 0.88, angle: 0.16)
            case .waiting, .error, .paused, .disconnected:
                badge(pose, x: 86, y: 17, phase: wave)
            case .complete:
                acorn(54, 76-bounce, scale: 0.96)
                sparkle(86, 13+bounce, size: 6); sparkle(10, 22-bounce, size: 4.7)
            }
            context.restoreGState()
        }
    }
}
