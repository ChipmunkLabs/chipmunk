import Foundation
import Testing
@testable import ChipmunkApp

struct WorkspaceThemeCollectionTests {
    @Test func portablePaletteV2RoundTripsAndV1LeavesSurfaceUnchanged() throws {
        let color = WorkspaceCustomAccent(red: 12, green: 105, blue: 180)
        let palette = try ThemePassport(name: "Evening", accent: color, surface: .slate)
        let encoded = try palette.encoded()
        #expect(try ThemePassport.decode(encoded) == palette)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["surface"] as? String == "Slate")
        #expect(object["version"] as? Int == 2)
        let old = ThemeExchangeBaseline(theme: .chipmunk, remembered: "#112233", name: "Original", surface: .paper)
        let imported = try ThemeImportReview(passport: palette, baseline: old).applied(to: old)
        #expect(imported.surface == .slate && imported.theme == .custom(color))
        let legacy = try ThemePassport(name: "Legacy", accent: color)
        let legacyResult = try ThemeImportReview(passport: legacy, baseline: old).applied(to: old)
        #expect(legacyResult.surface == .paper)
        let newer = ThemeExchangeBaseline(theme: old.theme, remembered: old.remembered, name: old.name, surface: .slate)
        #expect(throws: ThemePassport.Issue.changed) {
            try ThemeImportReview(passport: palette, baseline: old).applied(to: newer)
        }
        for invalid in [
            ##"{"format":"chipmunk-accent-theme","version":2,"name":"X","accent":"#112233","surface":"Arbitrary CSS"}"##,
            ##"{"format":"chipmunk-accent-theme","version":2,"name":"X","accent":"#112233","surface":"Slate","surface":"Paper"}"##,
            ##"{"format":"chipmunk-accent-theme","version":1,"name":"X","accent":"#112233","\u0061ccent":"#445566"}"##
        ] {
            #expect(throws: ThemePassport.Issue.format) { try ThemePassport.decode(Data(invalid.utf8)) }
        }
    }
    @Test func namedPalettesAreBoundedDistinctAndMalformedArchiveIsNotSilentlyRepaired() throws {
        var collection = try WorkspaceThemeCollection.decode(Data())
        let original = collection
        collection = try collection.adding(name: "  Forest  ", accent: .initial, surface: .paper)
        #expect(original.entries.isEmpty && collection.entries.count == 1)
        #expect(collection.entries.first?.name == "Forest")
        #expect(try WorkspaceThemeCollection.decode(collection.encoded()) == collection)
        #expect(throws: WorkspaceThemeCollection.Issue.duplicate) {
            try collection.adding(name: "fórest", accent: .initial, surface: .slate)
        }
        let first = try #require(collection.entries.first)
        let removed = try collection.removing(first)
        #expect(removed.entries.isEmpty && collection.entries.count == 1)
        #expect(throws: WorkspaceThemeCollection.Issue.changed) { try removed.removing(first) }
        #expect(throws: WorkspaceThemeCollection.Issue.malformed) { try WorkspaceThemeCollection.decode(Data([1,2,3])) }
        for i in 2...24 { collection = try collection.adding(name: "Palette \(i)", accent: .initial, surface: .studio) }
        #expect(throws: WorkspaceThemeCollection.Issue.max) {
            try collection.adding(name: "Overflow", accent: .initial, surface: .studio)
        }
    }
    @Test func adaptiveAccentMaintainsContrastAgainstEveryCuratedSurface() {
        // Check a representative 6x6x6 RGB grid under both appearances.
        let samples: [UInt8] = [0, 51, 102, 153, 204, 255]
        for style in WorkspaceSurfaceStyle.allCases {
            for dark in [false, true] {
                let surface = style.surface(dark: dark)
                for r in samples { for g in samples { for b in samples {
                    let accent = WorkspaceCustomAccent(red: r, green: g, blue: b).readable(dark: dark)
                    #expect(accent.contrast(with: surface) >= 4.5)
                } } }
            }
        }
    }
}
