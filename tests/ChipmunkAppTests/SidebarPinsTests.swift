import AppKit
import SwiftUI
import Testing
@testable import ChipmunkApp

@MainActor struct SidebarPinsTests {
    @Test func defaultsLeaveSettingsAtTheGearAndKeepTheFirstThreeFixed() {
        let pins = SidebarPins()
        #expect(SidebarPins.fixed == [.chat, .chip, .miniChips])
        #expect(pins.pinned == [.artifacts])
        #expect(pins.more.map(\.page) == [.plugins, .review, .schedule, .code, .scratch, .macLink, .stats, .activity])
        let movable = SidebarTool.allCases.map(\.page)
        #expect(!movable.contains(.settings))
        #expect(Set(movable).count == movable.count)
        #expect(Set(movable).isDisjoint(with: SidebarPins.fixed))
        #expect(Set(SidebarPins.fixed + movable + [.settings]) == Set(WorkspacePage.allCases))
    }

    @Test func pinOrderAndMoreRemainComplementaryAcrossEveryLayout() {
        let tools = SidebarTool.allCases
        for mask in 0..<(1 << tools.count) {
            let selected = tools.indices.reversed().filter { (mask & (1 << $0)) != 0 }.map { tools[$0] }
            var pins = SidebarPins(rawValue: "")
            for item in selected { pins.pin(item); pins.pin(item) }
            let reloaded = SidebarPins(rawValue: pins.rawValue)
            #expect(reloaded.pinned == tools.filter { selected.contains($0) })
            #expect(reloaded.more == tools.filter { !selected.contains($0) })
            #expect(reloaded.showsMore)
            for item in selected { pins.unpin(item); pins.unpin(item) }
            #expect(pins.pinned.isEmpty && pins.more == tools)
        }
    }

    @Test func savedInputCannotDuplicateRowsOrOfferSettingsAndFixedTools() {
        let pins = SidebarPins(rawValue: "chat,chip,settings,miniChips,review,notARealTool,review,code")
        #expect(pins.pinned == [.review, .code])
        #expect(pins.rawValue.hasPrefix("v2|"))
        #expect(SidebarPins(rawValue: pins.rawValue) == pins)
        #expect(pins.more.contains(.artifacts))
    }

    @Test func legacyOrderIsMigratedAndHiddenToolsKeepTheirCustomizedOrder() {
        var pins = SidebarPins(rawValue: "schedule,review,artifacts")
        #expect(pins.pinned == [.schedule, .review, .artifacts])
        #expect(Array(pins.order.prefix(3)) == [.schedule, .review, .artifacts])
        pins.move(.stats, to: .schedule)
        #expect(pins.order.first == .stats)
        #expect(pins.more.first == .stats)
        pins.setVisible(true, tool: .stats)
        #expect(pins.pinned.first == .stats)
        pins.move(.schedule, by: 1)
        #expect(pins.pinned == [.stats, .review, .schedule, .artifacts])
        pins.move(.stats, by: -1)
        #expect(pins.order.first == .stats)
        pins.unpin(.review)
        #expect(pins.more.first == .review)
        pins.pin(.review)
        #expect(pins.pinned == [.stats, .review, .schedule, .artifacts])
        #expect(SidebarPins(rawValue: pins.rawValue) == pins)
    }

    @Test func malformedVersionedOrderCannotAddOrLoseEligibleTools() {
        let pins = SidebarPins(rawValue: "v2|stats,stats,settings,missing,review|stats,chat,review,review")
        #expect(pins.pinned == [.stats, .review])
        #expect(Set(pins.order) == Set(SidebarTool.allCases))
        #expect(pins.order.count == SidebarTool.allCases.count)
        #expect(Array(pins.order.prefix(2)) == [.stats, .review])
        var all = pins
        for tool in SidebarTool.allCases { all.pin(tool) }
        #expect(all.more.isEmpty && all.showsMore)
    }

    @Test func moreNavigationAndCustomizationAreIndependentNativeControls() async throws {
        _ = NSApplication.shared
        let fixture = await WorkspaceModelFixture()
        defer { fixture.cleanup() }
        var visits: [WorkspacePage] = []
        var customizationCount = 0
        let view = SidebarMore(model: fixture.model, tools: [.review], page: .chip,
                               choose: { visits.append($0.page) }, customize: { customizationCount += 1 })
            .frame(width: 250, height: 140, alignment: .top)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 250, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 250_000_000)

        func click(_ x: CGFloat, top: CGFloat) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: kind, location: NSPoint(x: x, y: host.bounds.height - top), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
                window.sendEvent(event)
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        try await click(92, top: 24)
        #expect(visits == [.review])
        #expect(customizationCount == 0)
        try await click(92, top: 71)
        #expect(visits == [.review])
        #expect(customizationCount == 1)
    }

    @Test func preferencesPersistAnEmptySidebarAndOnlyAffectTheChosenStore() throws {
        let suite = "SidebarFixture-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        func read() -> SidebarPins {
            AppStorage(wrappedValue: SidebarPins(), SidebarPins.key, store: prefs).wrappedValue
        }
        let storage = AppStorage(wrappedValue: SidebarPins(), SidebarPins.key, store: prefs)
        #expect(read().pinned == [.artifacts])
        storage.wrappedValue.unpin(.artifacts)
        #expect(read().pinned.isEmpty && read().more.contains(.artifacts))
        storage.wrappedValue.pin(.schedule)
        storage.wrappedValue.pin(.code)
        #expect(read().pinned == [.schedule, .code])
        #expect(!read().more.contains(.schedule))
    }
}
