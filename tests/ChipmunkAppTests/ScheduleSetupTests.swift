import Foundation
import Testing
@testable import ChipmunkApp

struct ScheduleSetupTests {
    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        DateComponents(calendar: Calendar(identifier: .gregorian),
                       timeZone: TimeZone(identifier: "America/New_York"),
                       year: 2026, month: 3, day: day, hour: hour, minute: minute).date!
    }

    private func draft() -> ScheduledPrompt {
        ScheduledPrompt(title: "", prompt: "", modelID: "fixture-model",
                        endpoint: "http://localhost:1234/v1", start: time(6, 23, 15),
                        zoneID: "America/New_York")
    }

    @Test func starterDraftsNeverGrantSourcesOrClaimOccurrences() {
        for template in ScheduleSetup.Template.allCases {
            var task = draft()
            let id = task.id
            template.apply(to: &task)
            #expect(task.id == id)
            #expect(task.valid && ScheduleSetup.validGoal(task))
            #expect(task.scope?.sourceID == nil && task.baseline == nil && task.nextFire == nil)
            #expect(task.modelID == "fixture-model" && task.endpoint == "http://localhost:1234/v1")
        }
    }

    @Test func previewIsPureAndShowsQuietHourEligibility() {
        var task = draft()
        ScheduleSetup.Template.practice.apply(to: &task)
        task.scope = ScheduleScope(quiet: .init(start: 22, end: 8))
        let original = task
        let preview = ScheduleSetup.preview(task, at: time(6, 20))
        #expect(task == original && task.nextFire == nil)
        #expect(preview.nextFire == time(6, 23, 15))
        #expect(ScheduleSetup.earliestEligible(preview, nominal: preview.start) == time(7, 8))
        #expect(preview.scope?.sourceID == nil)
        task.paused = true
        #expect(ScheduleSetup.earliestEligible(task, nominal: task.start) == nil)
    }

    @Test func daytimeQuietAndSpringGapRemainBounded() {
        var task = draft()
        task.scope = ScheduleScope(quiet: .init(start: 1, end: 4))
        #expect(ScheduleSetup.earliestEligible(task, nominal: time(8, 1, 30)) == time(8, 4))
        #expect(ScheduleSetup.earliestEligible(task, nominal: time(8, 4)) == time(8, 4))
        task.scope = ScheduleScope(quiet: .init(start: 9, end: 17))
        #expect(ScheduleSetup.earliestEligible(task, nominal: time(6, 10, 30)) == time(6, 17))
    }

    @Test func goalValidationAndSourcePreviewDistinguishNoPermission() {
        var task = draft()
        #expect(!ScheduleSetup.validGoal(task))
        ScheduleSetup.Template.blockers.apply(to: &task)
        #expect(task.scope?.rule == .blockers)
        #expect(ScheduleSetup.sourceSummary(task, artifactTitle: nil) == "Prompt only · no source access")
        task.scope?.artifactID = UUID()
        #expect(ScheduleSetup.sourceSummary(task, artifactTitle: "Fixture").contains("Fixture"))
        task.prompt = String(repeating: "あ", count: 32 * 1024)
        #expect(!ScheduleSetup.validGoal(task))
    }
}
