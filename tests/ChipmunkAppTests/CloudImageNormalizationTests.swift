import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ChipmunkApp

struct CloudImageNormalizationTests {
    static func bitmap(width: Int = 80, height: Int = 48, type: UTType = .png,
                       addPrivateMetadata: Bool = false) throws -> Data {
        let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width * 4, space: color,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.04, green: 0.3, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 2))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = addPrivateMetadata ? [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 41.2, kCGImagePropertyGPSLongitude: 83.3],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private-fixture-comment"]
        ] : [:]
        CGImageDestinationAddImage(target, image, metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(target))
        return data as Data
    }

    @Test func normalizedJPEGDoesNotCopySourceMetadataAndIsActualPreviewData() throws {
        let original = try Self.bitmap(width: 2000, height: 1000, type: .jpeg, addPrivateMetadata: true)
        let input = try #require(CGImageSourceCreateWithData(original as CFData, nil))
        let inputMetadata = try #require(CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any])
        #expect(inputMetadata[kCGImagePropertyGPSDictionary] != nil || inputMetadata[kCGImagePropertyExifDictionary] != nil)
        let attachment = try CloudImageAttachment.normalize(original)
        #expect(attachment.width == 1600 && attachment.height == 800)
        #expect(attachment.jpeg != original)
        #expect(attachment.bytes <= CloudImageAttachment.maximumImageBytes)
        let output = try #require(CGImageSourceCreateWithData(attachment.jpeg as CFData, nil))
        #expect(CGImageSourceGetType(output) as String? == UTType.jpeg.identifier)
        let outputMetadata = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        #expect(outputMetadata[kCGImagePropertyGPSDictionary] == nil)
        let exif = outputMetadata[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        #expect(Data(base64Encoded: attachment.base64) == attachment.jpeg)
    }

    @Test func localFilePickerInputRejectsLinksNonImagesTinyAndCountOverflow() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("private-filename.png")
        let source = try Self.bitmap()
        try source.write(to: url)
        let snapshots = try await CloudImageAttachment.load([url])
        let attachment = try #require(snapshots.first)
        #expect(attachment.jpeg != source && attachment.width > 0)
        #expect(try Data(contentsOf: url) == source)
        let link = dir.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(throws: CloudImageAttachment.Issue.file) { _ = try CloudImageAttachment.open(link) }
        #expect(throws: CloudImageAttachment.Issue.format) { _ = try CloudImageAttachment.normalize(Data("not an image".utf8)) }
        #expect(throws: CloudImageAttachment.Issue.imageLimit) {
            _ = try CloudImageAttachment.normalize(Self.bitmap(width: 8, height: 8))
        }
        #expect(throws: CloudImageAttachment.Issue.combinedLimit) {
            try CloudImageAttachment.validate([attachment, attachment])
        }
        await #expect(throws: CloudImageAttachment.Issue.combinedLimit) {
            _ = try await CloudImageAttachment.load(Array(repeating: url, count: 4))
        }
    }

    @Test func exactCapabilityRejectsUnknownPlanAndUnrelatedModelNames() {
        #expect(CloudImageCapability.supports(.openAI, model: "gpt-6.3-astra"))
        #expect(CloudImageCapability.supports(.anthropic, model: "claude-opus-5-6"))
        #expect(CloudImageCapability.supports(.gemini, model: "gemini-helium"))
        #expect(CloudImageCapability.supports(.grok, model: "grok-4.7"))
        #expect(!CloudImageCapability.supports(.plan, model: "gpt-6.3-astra"))
        #expect(!CloudImageCapability.supports(.openAI, model: "custom-vision"))
        #expect(!CloudImageCapability.supports(.grok, model: "grok-imagine-image"))
        #expect(!CloudImageCapability.supports(.gemini, model: "gemini-image"))
        #expect(!CloudImageCapability.supports(.anthropic, model: "claude-opus-5-6-pretend"))
    }
}
