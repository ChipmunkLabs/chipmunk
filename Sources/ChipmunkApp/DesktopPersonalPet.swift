import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum DesktopChipAppearance: String, Codable, CaseIterable {
    case pixel = "Pixel", plush = "Plush", personal = "Personal"
}

/// A private app-owned normalized PNG, never a retained source URL, EXIF
/// record, network image, executable, animation or file-system bookmark.
struct DesktopPersonalPet: Codable, Identifiable, Equatable {
    static let maxFileBytes = 8 * 1024 * 1024
    static let maxImageDimension = 4096
    static let outputSide = 256
    static let maxCount = 8
    let id: UUID
    let name: String
    let png: Data

    enum Issue: LocalizedError {
        case invalidFile, tooLarge, invalidImage, emptyImage, storage, full
        var errorDescription: String? {
            switch self {
            case .invalidFile: return "Choose a local regular PNG or JPEG file, not a symbolic link."
            case .tooLarge: return "Use a static PNG or JPEG up to 8 MB and 4096 × 4096 pixels."
            case .invalidImage: return "This file isn’t a supported static PNG or JPEG."
            case .emptyImage: return "The image has no visible character. Choose a visible PNG or JPEG."
            case .storage: return "Personal pet storage couldn’t be safely read or written. Your existing files remain unchanged."
            case .full: return "Keep up to eight personal pets. Remove one before adding another."
            }
        }
    }

    static func name(_ value: String) -> String {
        let clean = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let label = String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? "My pet" : String(label.prefix(40))
    }

    static func open(_ selected: URL) throws -> DesktopPersonalPet {
        guard selected.isFileURL else { throw Issue.invalidFile }
        let fd = Darwin.open(selected.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.invalidFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Issue.invalidFile }
        guard (1...maxFileBytes).contains(Int(info.st_size)) else { throw Issue.tooLarge }
        let bytes = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
        guard bytes.count == info.st_size else { throw Issue.invalidFile }
        return try importImage(bytes, name: selected.deletingPathExtension().lastPathComponent)
    }

    static func importImage(_ bytes: Data, name: String) throws -> DesktopPersonalPet {
        guard !bytes.isEmpty, bytes.count <= maxFileBytes else { throw Issue.tooLarge }
        guard let source = CGImageSourceCreateWithData(bytes as CFData,
                                                        [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { throw Issue.invalidImage }
        guard (1...maxImageDimension).contains(width), (1...maxImageDimension).contains(height) else { throw Issue.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: outputSide,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0, image.width <= outputSide, image.height <= outputSide else { throw Issue.invalidImage }
        let side = outputSide
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side*4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { throw Issue.invalidImage }
        let scale = min(CGFloat(side)/CGFloat(image.width), CGFloat(side)/CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width)*scale, height: CGFloat(image.height)*scale)
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: (CGFloat(side)-size.width)/2, y: (CGFloat(side)-size.height)/2,
                                      width: size.width, height: size.height))
        guard let raw = canvas.data?.assumingMemoryBound(to: UInt8.self),
              (0..<(side*side)).lazy.filter({ raw[$0*4+3] >= 52 }).prefix(16).count == 16,
              let normalized = canvas.makeImage() else { throw Issue.emptyImage }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw Issue.invalidImage }
        CGImageDestinationAddImage(target, normalized, nil)
        guard CGImageDestinationFinalize(target), data.length <= 1024*1024 else { throw Issue.invalidImage }
        return DesktopPersonalPet(id: UUID(), name: Self.name(name), png: data as Data)
    }

    var image: CGImage? {
        guard !name.isEmpty, name == Self.name(name), png.count <= 1024*1024,
              let source = CGImageSourceCreateWithData(png as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == Self.outputSide,
              (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == Self.outputSide else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
