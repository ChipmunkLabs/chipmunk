import AppKit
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
