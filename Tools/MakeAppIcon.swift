import Foundation
import ImageIO

@main
struct MakeAppIcon {
    static func main() throws {
        let artwork = URL(fileURLWithPath: CommandLine.arguments[1])
        let iconset = URL(fileURLWithPath: CommandLine.arguments[2])
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                let file = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
                guard let image = AppIconRenderer.render(artwork, pixels: size * scale),
                      let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}
