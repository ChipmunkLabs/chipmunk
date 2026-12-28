import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp
import ChipmunkCore

struct WorkspaceTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: utc,
                       year: year, month: month, day: day, hour: 12).date!
    }

    @Test func automaticLogoFollowsTheLocalCalendar() {
        let examples: [(Date, WorkspaceLogo)] = [
            (day(2026, 1, 1), .newYear), (day(2026, 1, 3), .original),
            (day(2026, 2, 17), .lunarNewYear), (day(2027, 2, 6), .lunarNewYear),
            (day(2026, 3, 20), .eid), (day(2026, 3, 25), .original),
            (day(2026, 4, 5), .easter), (day(2027, 3, 28), .easter),
            (day(2026, 10, 31), .halloween), (day(2026, 11, 8), .diwali),
            (day(2027, 10, 29), .diwali), (day(2027, 10, 31), .halloween),
            (day(2026, 12, 25), .christmas), (day(2026, 12, 27), .original),
            (day(2026, 12, 31), .newYear)
        ]
        for (date, expected) in examples {
            #expect(WorkspaceLogo.holiday(on: date, in: utc) == expected,
                    "Wrong logo for \(date)")
        }
        let midnight = day(2026, 12, 20).addingTimeInterval(-12 * 3600)
        let west = TimeZone(secondsFromGMT: -8 * 3600)!
        #expect(WorkspaceLogo.holiday(on: midnight, in: utc) == .christmas)
        #expect(WorkspaceLogo.holiday(on: midnight, in: west) == .original)
    }

    @Test func originalAndSevenHolidayLogosRenderAtBackingScale() throws {
        #expect(WorkspaceLogo.allCases.map(\.name) == [
            "Original", "Christmas", "New Year", "Easter", "Halloween", "Diwali", "Eid al-Fitr", "Lunar New Year"
        ])
        for logo in WorkspaceLogo.allCases {
            for pixels in [56, 112] {
                let image = try #require(LogoArtwork.image(logo, pixels: pixels))
                #expect(image.width == pixels && image.height == pixels)
            }
        }
        let mask = try #require(LogoArtwork.image(.original, pixels: 84, monochrome: true))
        let bitmap = NSBitmapImageRep(cgImage: mask)
        let outside = try #require(bitmap.colorAt(x: 0, y: 0))
        let tail = try #require(bitmap.colorAt(x: 21, y: 25))
        #expect(outside.alphaComponent == 0)
        #expect(tail.alphaComponent == 1)
    }

    @MainActor
    @Test func chipPortraitsLoadFromPackagedPNGs() throws {
        for artwork in [ChipPortrait.artwork, ChipFace.fur] {
            let portrait = try #require(artwork)
            let image = try #require(portrait.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: image)
            #expect(bitmap.pixelsWide >= 304)
            #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
            let center = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2))
            #expect(center.alphaComponent > 0.9)
        }
    }

    @Test func chipTurnsTowardThePointerAndFacesForwardOnExit() {
        let frame = CGRect(x: 220, y: 124, width: 160, height: 152)
        let front = ChipFacing(toward: nil, in: frame)
        #expect(front == ChipFacing(toward: CGPoint(x: 300, y: 200), in: frame))
        #expect(front.yaw == 0 && front.pitch == 0)
        let left = ChipFacing(toward: CGPoint(x: 100, y: 60), in: frame)
        let right = ChipFacing(toward: CGPoint(x: 500, y: 340), in: frame)
        #expect(left.yaw < 0 && left.pitch < 0)
        #expect(right.yaw == -left.yaw && right.pitch == -left.pitch)
        let center = front.project(x: 0, latitude: 0).point
        let turned = right.project(x: 0, latitude: 0).point
        #expect(turned.x > center.x && turned.y > center.y)
        #expect(right.project(x: 0.4, latitude: 0).depth < right.project(x: -0.4, latitude: 0).depth)
        let edge = ChipFacing(toward: CGPoint(x: 5000, y: 3000), in: frame)
        #expect(edge.yaw < .pi / 6 && edge.pitch < .pi / 8)
    }

    @MainActor
    @Test(arguments: [CGFloat(68), CGFloat(162)])
    func turningChipsFaceKeepsTheSilhouetteStill(size: CGFloat) throws {
        let frame = CGRect(x: 0, y: 0, width: size, height: size)
        func render(_ point: CGPoint) throws -> NSBitmapImageRep {
            let face = ChipFace(facing: ChipFacing(toward: point, in: frame))
            let renderer = ImageRenderer(content: face.frame(width: frame.width, height: frame.height))
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        let left = try render(CGPoint(x: -400, y: -300))
        let right = try render(CGPoint(x: 550, y: 460))
        var movedOutline = 0, changedInside = 0
        for y in 0..<left.pixelsHigh {
            for x in 0..<left.pixelsWide {
                guard let a = left.colorAt(x: x, y: y), let b = right.colorAt(x: x, y: y) else { continue }
                if (a.alphaComponent > 0.5) != (b.alphaComponent > 0.5) { movedOutline += 1 }
                if a.alphaComponent > 0.9 && a != b { changedInside += 1 }
            }
        }
        #expect(movedOutline == 0)
        #expect(changedInside > 100)
    }

    @Test func artifactsKeepCodeAndSkipIncompleteOrUserMessages() {
        let block = "```swift\n    let n = 3\n```\n```\nhello\n```"
        let messages = [
            ChatMessage(position: 1, role: .user, content: block, state: .complete),
            ChatMessage(position: 2, role: .assistant, content: block, state: .interrupted),
            ChatMessage(position: 3, role: .assistant, content: block, state: .complete)
        ]
        let items = ChatArtifact.extract(from: messages)
        #expect(items.map(\.language) == ["swift", "Code"])
        #expect(items.map(\.code) == ["    let n = 3", "hello"])
        #expect(Set(items.map(\.id)).count == 2)
        #expect(items.map(\.id) == ChatArtifact.extract(from: messages).map(\.id))
    }

    @Test func dockIconsHaveTransparentMarginsAndRoundedCorners() throws {
        for logo in WorkspaceLogo.allCases {
            let icon = try #require(LogoArtwork.appIcon(logo, pixels: 128))
            let bitmap = NSBitmapImageRep(cgImage: icon)
            let margin = try #require(bitmap.colorAt(x: 2, y: 64))
            let corner = try #require(bitmap.colorAt(x: 14, y: 14))
            let body = try #require(bitmap.colorAt(x: 64, y: 64))
            #expect(margin.alphaComponent < 0.05)
            #expect(corner.alphaComponent < 0.1)
            #expect(body.alphaComponent == 1)
        }
    }

    @Test func onlyNewYearDesignsUseExtraZoom() {
        let face = CGRect(x: 10, y: 10, width: 100, height: 100)
        for logo in WorkspaceLogo.allCases {
            let url = URL(fileURLWithPath: logo.rawValue + ".png")
            let rect = AppIconRenderer.artworkRect(for: url, in: face)
            if logo == .newYear || logo == .lunarNewYear {
                #expect(rect.contains(face))
                #expect(rect.width >= 120)
            } else {
                #expect(rect == face)
            }
        }
    }
}
