import SwiftUI
import ImageIO

private struct LogoKey: EnvironmentKey {
    static let defaultValue = WorkspaceLogo.original
}

extension EnvironmentValues {
    var workspaceLogo: WorkspaceLogo {
        get { self[LogoKey.self] }
        set { self[LogoKey.self] = newValue }
    }
}

/// Rasterize once per backing size. Handing a 1,254px NSImage directly to
/// a tiny SwiftUI image lets AppKit pick a coarser representation on some Macs.
enum LogoArtwork {
    private static let thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func image(_ logo: WorkspaceLogo, pixels: Int, monochrome: Bool = false) -> CGImage? {
        guard pixels > 0 else { return nil }
        let key = "\(logo.rawValue)-\(pixels)-\(monochrome)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let url = Bundle.module.url(forResource: logo.rawValue, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        if monochrome {
            // Key out the original navy, including the eye and stripes. Trim
            // the outer margin to match the optical size of the SF Symbols.
            guard let mark = artwork.copy(maskingColorComponents: [0, 42, 0, 52, 0, 90]) else { return nil }
            let margin = CGFloat(pixels) * 0.125
            rect = rect.insetBy(dx: -margin, dy: -margin)
            context.draw(mark, in: rect)
        } else {
            context.draw(artwork, in: AppIconRenderer.artworkRect(for: url, in: rect))
        }
        guard let image = context.makeImage() else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    static func appIcon(_ logo: WorkspaceLogo, pixels: Int) -> CGImage? {
        guard let url = Bundle.module.url(forResource: logo.rawValue, withExtension: "png") else { return nil }
        return AppIconRenderer.render(url, pixels: pixels)
    }

    @MainActor static func applyAppIcon(_ logo: WorkspaceLogo, updateFinder: Bool = true) {
        guard let bitmap = appIcon(logo, pixels: 1024) else { return }
        let icon = NSImage(cgImage: bitmap, size: NSSize(width: 512, height: 512))
        NSApp.applicationIconImage = icon
        NSApp.dockTile.display()

        // Only set the Finder custom icon of this copy of Chipmunk. Command-line
        // builds and test hosts must never change an enclosing app's icon.
        guard updateFinder, Bundle.main.bundleIdentifier == "com.kdh462009.chipmunk" else { return }
        updateFinderIcon(logo == .original ? nil : icon, at: Bundle.main.bundleURL, defaults: .standard)
    }

    @MainActor static func updateFinderIcon(_ icon: NSImage?, at app: URL, defaults: UserDefaults) {
        let key = "chipmunkFinderLogoPath"
        guard app.pathExtension == "app", FileManager.default.isWritableFile(atPath: app.path) else { return }
        let ownsIcon = defaults.string(forKey: key) == app.path
        if !ownsIcon {
            // Leave an icon the user installed in Finder alone.
            // Finder also uses a hidden Icon<CR> file for bundles. The URL
            // customIcon key alone can report nil even when this file exists.
            guard icon != nil,
                  !FileManager.default.fileExists(atPath: app.appendingPathComponent("Icon\r").path),
                  (try? app.resourceValues(forKeys: [.customIconKey]))?.customIcon == nil else { return }
        }
        if NSWorkspace.shared.setIcon(icon, forFile: app.path, options: []) {
            defaults.set(icon == nil ? nil : app.path, forKey: key)
        }
    }
}

struct ChipmunkMark: View {
    let size: CGFloat
    var logo: WorkspaceLogo?
    var monochrome = false
    @Environment(\.workspaceLogo) private var current
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let artwork = monochrome ? .original : (logo ?? current)
        let pixels = Int((size * scale).rounded())
        Group {
            if let bitmap = LogoArtwork.image(artwork, pixels: pixels, monochrome: monochrome) {
                let image = Image(decorative: bitmap, scale: scale, orientation: .up)
                if monochrome {
                    image.renderingMode(.template).foregroundStyle(scheme == .dark ? Color.white : .black)
                } else {
                    image.renderingMode(.original)
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.235, style: .continuous))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
