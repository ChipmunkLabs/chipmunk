import AppKit
import Foundation
import Testing
@testable import ChipmunkApp

struct DesktopPetTests {
    @Test func plushPosesHaveDistinctSpritesWithTransparentMarginsAndFullBody() throws {
        var silhouettes = Set<Data>()
        #expect(PetStatus.allCases.count == 12)
        #expect(DesktopChipSprite.hasRedesignedPlushArtwork)
        for status in PetStatus.allCases {
            for frame in 0..<8 {
                let sprite = DesktopChipSprite(status, frame: frame)
                let image = try #require(sprite.image)
                let side = DesktopChipSprite.side
                #expect(image.width == side && image.height == side && side >= 240)
                // Both the portrait and newly sculpted torso are opaque;
                // the panel's transparent corners remain click-through.
                #expect(sprite.opaque(x: side / 2, y: side * 45 / 100))
                #expect(sprite.opaque(x: side / 2, y: side * 80 / 100))
                #expect(!sprite.opaque(x: 0, y: 0) && !sprite.opaque(x: side-1, y: side-1))
                if frame == 0, let data = image.dataProvider?.data { silhouettes.insert(data as Data) }
            }
        }
        #expect(silhouettes.count == 12)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_PET_LAYOUT"] == "1"))
    func renderAllNativePlushPosesAtDeliveredSizes() throws {
        let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/out/workspace-review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for background in [false, true] {
            for size in [40, 80, 120] {
                let grid = 4, rows = 3, cell = size + 16
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                let sheet = try #require(CGContext(data: nil, width: grid*cell, height: rows*cell,
                    bitsPerComponent: 8, bytesPerRow: grid*cell*4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                sheet.setFillColor(background ? CGColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1)
                                              : CGColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1))
                sheet.fill(CGRect(x: 0, y: 0, width: grid*cell, height: rows*cell))
                sheet.interpolationQuality = .high
                for (index, pose) in PetStatus.allCases.enumerated() {
                    let sprite = DesktopChipSprite(pose, frame: 0)
                    let image = try #require(sprite.image)
                    sheet.draw(image, in: CGRect(x: index%grid*cell + 8, y: (rows-1-index/grid)*cell + 8, width: size, height: size))
                }
                let bitmap = NSBitmapImageRep(cgImage: try #require(sheet.makeImage()))
                let bytes = try #require(bitmap.representation(using: .png, properties: [:]))
                try bytes.write(to: destination.appendingPathComponent("desktop-plush-\(size)-\(background ? "dark" : "light").png"))
            }
        }
    }

    @Test func duplicateLateAndGapSnapshotsCannotInventCompletion() {
        var timeline = PetTimeline()
        let time = Date()
        let approval = UUID(), run = UUID()
        let pending = PetSignal(.waiting, .code, request: approval)
        let failed = PetSignal(.error, .schedule)
        timeline.accept([.init(.checking, .code), failed, pending], sequence: 1, complete: nil, at: time)
        #expect(timeline.current == pending)
        timeline.accept([], sequence: 1, complete: (run, .chat), at: time + 1)
        #expect(timeline.current == pending)
        timeline.accept([.init(.disconnected, .mac)], sequence: 19, complete: nil, at: time + 10)
        timeline.accept([.init(.writing, .team)], sequence: 15, complete: nil, at: time + 11)
        #expect(timeline.current.state == .disconnected)
        timeline.accept([], sequence: 20, complete: nil, at: time + 12)
        #expect(timeline.current.state == .idle)
        timeline.accept([], sequence: 21, complete: nil, at: time + 75)
        #expect(timeline.current.state == .resting)
        timeline.accept([], sequence: 22, complete: (run, .team), at: time + 80)
        #expect(timeline.current.state == .complete && timeline.current.page == .team)
        timeline.accept([], sequence: 23, complete: (run, .team), at: time + 86)
        #expect(timeline.current.state == .idle)
    }

    @Test func positionClampsOnDisplayRemovalAndSizeChange() {
        let screen = CGRect(x: -2400, y: 40, width: 2400, height: 1400)
        let new = CGRect(x: 0, y: 30, width: 1200, height: 880)
        for size in DesktopPet.Size.allCases {
            let place = PetPlacement(display: 3, origin: .init(x: 3000, y: -1500), in: screen, side: 80)
            let origin = place.origin(in: new, side: size.side)
            #expect(new.contains(CGRect(origin: origin, size: .init(width: size.side, height: size.side))))
        }
    }

    @MainActor @Test func redactedLiveSnapshotRoutesOnlyToOwningPage() async throws {
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        #expect(!model.pet.options.enabled && !model.pet.visible)
        model.scratch.document = "private example"
        model.scratch.selection = NSRange(location: 0, length: 7)
        model.scratch.instruction = "Uppercase"
        model.scratch.propose(window: 3, model: model)
        let grant = try #require(model.scratch.preview)
        let signals = PetSignal.read(model, now: Date())
        #expect(signals.contains(PetSignal(.waiting, .scratch, request: grant.id)))
        #expect(!String(describing: signals).contains("private"))
        #expect(model.scratch.document == "private example")
    }
}
