import Foundation
import Testing
@testable import ChipmunkApp

struct StorageLargeChatsTests {
    @Test func largestChatMetadataIsBoundedSortedAndNeverReadsContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        // Invalid JSON deliberately proves this scanner measures metadata,
        // not parsed chat text or title.
        for i in 1...60 { try Data(repeating: 0xff, count: i).write(to: sessions.appendingPathComponent("test_\(i).json")) }
        try Data(repeating: 0, count: 999).write(to: sessions.appendingPathComponent("not valid.json"))
        try FileManager.default.createDirectory(at: sessions.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data(repeating: 0, count: 888).write(to: sessions.appendingPathComponent("nested/hidden.json"))
        let outside = root.appendingPathComponent("unrelated.json")
        try Data(repeating: 1, count: 1000).write(to: outside)
        try FileManager.default.createSymbolicLink(at: sessions.appendingPathComponent("linked.json"), withDestinationURL: outside)
        let summary = StorageSummary.scan(root)
        #expect(summary.measuredChatFiles == 60)
        #expect(summary.largestChats.count == StorageSummary.largestChatLimit)
        #expect(summary.largestChats.first?.id == "test_60")
        #expect(summary.largestChats.last?.id == "test_11")
        #expect(summary.skipped >= 1)
        #expect(!summary.largestChats.contains { ["linked", "hidden", "unrelated", "not valid"].contains($0.id) })
    }
}
