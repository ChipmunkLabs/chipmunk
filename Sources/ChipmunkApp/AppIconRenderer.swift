import SwiftUI
import ImageIO

/// Shared by the running app and Tools/make-app.sh so the Dock tile keeps
/// the same silhouette before launch, after launch and on a logo change.
enum AppIconRenderer {
    // Center the visible artwork, accounting for the extra navy margins
    // around the fireworks and the lunar border. Core Graphics uses y-up.
    static func artworkRect(for url: URL, in face: CGRect) -> CGRect {
        let scale: CGFloat
        let center: CGPoint
        switch url.deletingPathExtension().lastPathComponent {
        case "new-year":
            scale = 1.27
            center = CGPoint(x: 0.48, y: 0.52)
        case "lunar-new-year":
            scale = 1.21
            center = CGPoint(x: 0.496, y: 0.525)
        default: return face
        }
        let side = face.width * scale
        return CGRect(x: face.midX - center.x * side, y: face.midY - center.y * side,
                      width: side, height: side)
    }

    static func render(_ url: URL, pixels: Int) -> CGImage? {
        guard pixels > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        let side = CGFloat(pixels)
        let inset = (side * 100 / 1024).rounded()
        let rect = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset)
        let outline = RoundedRectangle(cornerRadius: rect.width * 0.235, style: .continuous)
            .path(in: rect).cgPath

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.012),
                          blur: side * 0.028, color: CGColor(gray: 0, alpha: 0.24))
        context.addPath(outline)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()

        context.addPath(outline)
        context.clip()
        context.interpolationQuality = .high
        context.draw(artwork, in: artworkRect(for: url, in: rect))
        context.addPath(outline)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.14))
        context.setLineWidth(max(0.8, side / 240))
        context.strokePath()
        return context.makeImage()
    }
}
