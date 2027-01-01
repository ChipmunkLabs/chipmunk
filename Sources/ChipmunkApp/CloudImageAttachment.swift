import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A memory-only, normalized image snapshot chosen by the owner. No file URL,
/// filename, EXIF/GPS, bookmark, original bytes or persistent upload reference.
/// Preview and wire encoding use the exact same normalized JPEG bytes.
struct CloudImageAttachment: Identifiable, Equatable, Sendable {
    static let maximumCount = 3
    static let maximumSourceBytes = 12 * 1024 * 1024
    static let maximumSourcePixels = 40_000_000
    static let maximumSourceDimension = 10_000
    static let maximumDimension = 1600
    static let maximumImageBytes = 2 * 1024 * 1024
    static let maximumCombinedBytes = 5 * 1024 * 1024
    static let mimeType = "image/jpeg"

    enum Issue: String, LocalizedError, Equatable {
        case file = "Choose a local regular PNG or JPEG, not a link or a protected credential file."
        case format = "Choose one static, readable PNG or JPEG. Animated images and other file types are not supported."
        case sourceLimit = "Each original image must be no larger than 12 MiB, 40 megapixels or 10,000 pixels on either edge."
        case imageLimit = "The normalized image is too small or exceeds the 2 MiB per-image limit."
        case combinedLimit = "Choose at most 3 images totaling no more than 5 MiB after normalization."
        case unsupported = "Native image input isn't enabled for this exact cloud model. Select a supported model or remove the images."
        var errorDescription: String? { rawValue }
    }

    let id: UUID
    let width: Int
    let height: Int
    let jpeg: Data
    var bytes: Int { jpeg.count }
    var base64: String { jpeg.base64EncodedString() }
    var dataURL: String { "data:" + Self.mimeType + ";base64," + base64 }

    private init(width: Int, height: Int, jpeg: Data) {
        id = UUID()
        self.width = width
        self.height = height
        self.jpeg = jpeg
    }

    /// The caller must pass only URLs explicitly selected in the native picker.
    /// Decode outside the main actor and abandon the entire result on cancel.
    static func load(_ urls: [URL]) async throws -> [Self] {
        guard (1...maximumCount).contains(urls.count) else { throw Issue.combinedLimit }
        let worker = Task.detached(priority: .userInitiated) {
            var images: [Self] = []
            for url in urls {
                try Task.checkCancellation()
                images.append(try Self.open(url))
                try Self.validate(images)
            }
            try Task.checkCancellation()
            return images
        }
        return try await withTaskCancellationHandler(operation: {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        }, onCancel: { worker.cancel() })
    }

    static func open(_ selected: URL) throws -> Self {
        let blocked = Set([".ssh", ".aws", ".gnupg", ".kube", ".azure", ".git", ".config", "keychains"])
        guard selected.isFileURL,
              !selected.pathComponents.contains(where: { blocked.contains($0.lowercased()) }) else { throw Issue.file }
        let securityScoped = selected.startAccessingSecurityScopedResource()
        defer { if securityScoped { selected.stopAccessingSecurityScopedResource() } }
        let descriptor = Darwin.open(selected.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Issue.file }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Issue.file }
        guard info.st_size > 0, info.st_size <= maximumSourceBytes else { throw Issue.sourceLimit }
        let data: Data
        do { data = try handle.read(upToCount: maximumSourceBytes + 1) ?? Data() }
        catch { throw Issue.file }
        guard data.count == info.st_size else { throw Issue.file }
        return try normalize(data)
    }

    static func normalize(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumSourceBytes else { throw Issue.sourceLimit }
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                        [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { throw Issue.format }
        guard width > 0, height > 0, width <= maximumSourceDimension, height <= maximumSourceDimension,
              width <= maximumSourcePixels / height else { throw Issue.sourceLimit }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              validDimensions(width: image.width, height: image.height),
              let color = CGColorSpace(name: CGColorSpace.sRGB) else { throw Issue.imageLimit }
        // Drawing onto a fresh opaque canvas also drops original ancillary
        // metadata and applies image orientation, with transparent pixels white.
        let bitmap = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let canvas = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                     bytesPerRow: image.width * 4, space: color, bitmapInfo: bitmap) else { throw Issue.format }
        let rectangle = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        canvas.fill(rectangle)
        canvas.interpolationQuality = .high
        canvas.draw(image, in: rectangle)
        guard let normalized = canvas.makeImage() else { throw Issue.format }
        // No metadata dictionaries from the original input are copied.
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { throw Issue.format }
        CGImageDestinationAddImage(destination, normalized,
                                   [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination), bytes.length <= maximumImageBytes, bytes.length > 0 else { throw Issue.imageLimit }
        return Self(width: image.width, height: image.height, jpeg: bytes as Data)
    }

    static func validate(_ images: [Self]) throws {
        guard images.count <= maximumCount, Set(images.map(\.id)).count == images.count,
              images.reduce(0, { $0 + $1.bytes }) <= maximumCombinedBytes else { throw Issue.combinedLimit }
        guard images.allSatisfy({ validDimensions(width: $0.width, height: $0.height)
            && $0.bytes > 0 && $0.bytes <= maximumImageBytes }) else { throw Issue.imageLimit }
    }

    private static func validDimensions(width: Int, height: Int) -> Bool {
        (8...maximumDimension).contains(width) && (8...maximumDimension).contains(height) && width * height >= 512
    }
}

/// Explicit model allowlist from provider vision and model documentation.
/// A live connected catalog must ALSO contain the exact model. Don't guess
/// from an arbitrary alias, future model name, or a "vision" substring.
enum CloudImageCapability {
    static func supports(_ provider: CloudProvider, model: String) -> Bool {
        let known: Set<String>
        switch provider {
        case .openAI:
            // https://developers.openai.com/api/docs/guides/images-vision
            known = ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol",
                     "gpt-6.1-terra", "gpt-6-astra", "gpt-6-sol", "gpt-6-luna",
                     "gpt-5.1", "gpt-4.1", "gpt-4.1-mini", "gpt-4o", "gpt-4o-mini"]
        case .anthropic:
            // https://platform.claude.com/docs/en/build-with-claude/vision
            known = ["claude-fable-5-2", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5",
                     "claude-opus-5-5", "claude-sonnet-5-5", "claude-opus-4-8", "claude-opus-4-7",
                     "claude-opus-4-6", "claude-sonnet-4-6", "claude-haiku-4-5", "claude-haiku-4-5-20251001"]
        case .gemini:
            // https://aistudio.google.com/docs/image-understanding
            known = ["gemini-helium", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"]
        case .grok:
            // https://docs.grok.com/developers/model-capabilities/images/understanding
            known = ["grok-4.7", "grok-4.20-non-reasoning"]
        case .plan:
            return false
        }
        return known.contains(model)
    }
}
