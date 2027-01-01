import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ChipmunkApp

@MainActor
struct DesktopPersonalPetTests {
    private func sample(width: Int = 300, height: Int = 180, transparent: Bool = false,
                        jpeg: Bool = false) throws -> Data {
        let image = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !transparent {
            image.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
            image.fillEllipse(in: CGRect(x: CGFloat(width)/4, y: CGFloat(height)/4,
                                         width: CGFloat(width)/2, height: CGFloat(height)/2))
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data,
            (jpeg ? UTType.jpeg.identifier : UTType.png.identifier) as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(image.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func originalPixelAndNewPlushAreDistinctAndClickable() throws {
        let old = DesktopChipSprite(.idle, frame: 0, appearance: .pixel)
        let plush = DesktopChipSprite(.idle, frame: 0, appearance: .plush)
        #expect(old.pixelSide == 40 && old.prefersNearestNeighbor)
        #expect(plush.pixelSide == 256 && !plush.prefersNearestNeighbor)
        #expect(old.opaque(x: 15, y: 20) && !old.opaque(x: 0, y: 0))
        #expect(plush.opaque(x: 128, y: 180) && !plush.opaque(x: 0, y: 0))
        var distinct = Set<Data>()
        for state in PetStatus.allCases {
            let sprite = DesktopChipSprite(state, frame: 0, appearance: .pixel)
            distinct.insert(try #require(sprite.image?.dataProvider?.data) as Data)
        }
        #expect(distinct.count == 12)
    }

    @Test func legacySettingsKeepPixelAndNewSettingsUsePlush() throws {
        let suite = "Chipmunk-pet-migration-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        #expect(DesktopPet(preferences: preferences).options.appearance == .plush)
        preferences.set(Data(#"{"enabled":true,"size":"Mini","motion":"Still","sound":true}"#.utf8),
                        forKey: "desktopChipSettings.v1")
        let legacy = DesktopPet(preferences: preferences)
        #expect(legacy.options.appearance == .pixel && legacy.options.enabled)
        #expect(legacy.options.size == .small && legacy.options.motion == .still && legacy.options.sound)
        legacy.options.enabled = false
        legacy.select(.plush)
        #expect(DesktopPet(preferences: preferences).options.appearance == .plush)
    }

    @Test func acceptsStaticPNGJPEGAndPreservesClickThrough() throws {
        let png = try sample()
        let pet = try DesktopPersonalPet.importImage(png, name: "Custom")
        let image = try #require(pet.image)
        #expect(image.width == 256 && image.height == 256)
        let idle = DesktopChipSprite(.idle, frame: 0, appearance: .personal, personal: image)
        let waiting = DesktopChipSprite(.waiting, frame: 0, appearance: .personal, personal: image)
        #expect(!idle.opaque(x: 0, y: 0) && !idle.opaque(x: 255, y: 255))
        #expect(idle.opaque(x: 128, y: 128))
        #expect(!idle.opaque(x: 220, y: 30) && waiting.opaque(x: 220, y: 30))
        let jpeg = try DesktopPersonalPet.importImage(sample(jpeg: true), name: "JPEG")
        #expect(jpeg.image?.width == 256)
        #expect(throws: DesktopPersonalPet.Issue.self) { try DesktopPersonalPet.importImage(Data("not an image".utf8), name: "Bad") }
        #expect(throws: DesktopPersonalPet.Issue.self) { try DesktopPersonalPet.importImage(sample(transparent: true), name: "Invisible") }
        #expect(throws: DesktopPersonalPet.Issue.self) { try DesktopPersonalPet.importImage(sample(width: 4097, height: 8), name: "Too large") }
    }

    @Test func privateCopiesPersistAndRemovalDoesNotTouchOriginal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "Chipmunk-pet-store-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: directory); preferences.removePersistentDomain(forName: suite) }
        let source = directory.appendingPathComponent("My blue pet.png")
        let bytes = try sample()
        try bytes.write(to: source)
        let workspace = directory.appendingPathComponent("Workspace")
        let first = DesktopPet(preferences: preferences, directory: workspace)
        try first.importPersonal(source)
        let selected = try #require(first.selectedPersonal)
        #expect(selected.name == "My blue pet" && first.options.appearance == .personal)
        #expect(!first.visible)
        let second = DesktopPet(preferences: preferences, directory: workspace)
        #expect(second.selectedPersonal?.id == selected.id && second.options.appearance == .personal)
        try second.removePersonal(selected.id)
        #expect(second.options.appearance == .plush && second.personalPets.isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
        let reopened = DesktopPet(preferences: preferences, directory: workspace)
        #expect(reopened.personalPets.isEmpty && reopened.options.appearance == .plush)

        let link = directory.appendingPathComponent("alias.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: DesktopPersonalPet.Issue.self) { try reopened.importPersonal(link) }
        #expect(reopened.personalPets.isEmpty)
    }
    @Test func failedPersonalArchiveDeletionIsNeverReportedAsSuccessfulReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outside = directory.appendingPathComponent("untouched.json")
        try Data("unchanged".utf8).write(to: outside)
        let archive = directory.appendingPathComponent("personal-desktop-pets.json")
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: outside)
        let pet = DesktopPet(directory: directory)
        #expect(throws: DesktopPersonalPet.Issue.self) { try pet.reset() }
        #expect(try Data(contentsOf: outside) == Data("unchanged".utf8))
        #expect(pet.personalIssue != nil)
    }

}
