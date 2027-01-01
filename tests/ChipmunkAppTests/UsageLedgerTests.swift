import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

@MainActor
struct UsageLedgerTests {
    @Test func countsAttemptsAndActualKnownTokensSeparately() throws {
        let ledger = UsageLedger()
        let t = Date()
        let apple = try ledger.begin(route: .apple, model: "unused-private-model-label", now: t)
        ledger.finish(apple, outcome: .completed, now: t.addingTimeInterval(2))
        let api = try ledger.begin(route: .openAI, now: t.addingTimeInterval(3))
        ledger.finish(api, outcome: .completed, inputTokens: 0, outputTokens: 20, now: t.addingTimeInterval(4))
        let failed = try ledger.begin(route: .anthropic, now: t.addingTimeInterval(5))
        ledger.finish(failed, outcome: .failed, inputTokens: -1, now: t.addingTimeInterval(6))
        ledger.finish(failed, outcome: .completed, inputTokens: 100, outputTokens: 100, now: t.addingTimeInterval(7))
        let snapshot = ledger.snapshot(now: t.addingTimeInterval(8))
        #expect(snapshot.day.requests == 3)
        #expect(snapshot.day.completed == 2 && snapshot.day.failed == 1)
        #expect(snapshot.day.knownInputTokens == 0 && snapshot.day.knownOutputTokens == 20)
        #expect(snapshot.day.unknownInputRequests == 2 && snapshot.day.unknownOutputRequests == 2)
        #expect(snapshot.day.elapsed == 4)
        #expect(snapshot.routes.first(where: { $0.route == .apple })?.day.knownInputTokens == nil)
        #expect(snapshot.providerLimit == nil && snapshot.providerReset == nil)
    }

    @Test func optionalRollingCapCountsFailedAndCancelledWithoutInventingProviderLimits() throws {
        let ledger = UsageLedger()
        let t = Date()
        try ledger.setDailyRequestCap(2)
        let first = try ledger.begin(route: .local, now: t)
        ledger.finish(first, outcome: .failed, now: t.addingTimeInterval(1))
        let second = try ledger.begin(route: .chatGPTPlan, now: t.addingTimeInterval(2))
        ledger.finish(second, outcome: .cancelled, now: t.addingTimeInterval(3))
        #expect(throws: UsageLedgerIssue.self) { try ledger.begin(route: .apple, now: t.addingTimeInterval(4)) }
        #expect(throws: UsageLedgerIssue.self) { try ledger.begin(route: .apple, now: t.addingTimeInterval(-100)) }
        let later = t.addingTimeInterval(UsageLedger.daySeconds)
        #expect(ledger.snapshot(now: later).localCapRemaining == 1)
        _ = try ledger.begin(route: .apple, now: later)
        #expect(ledger.snapshot(now: later).day.requests == 2)
        #expect(ledger.snapshot(now: later).week.requests == 3)
        #expect(throws: UsageLedgerIssue.self) { try ledger.setDailyRequestCap(0) }
        try ledger.setDailyRequestCap(nil)
        _ = try ledger.begin(route: .apple, now: later)
        #expect(ledger.snapshot(now: later).localCapRemaining == nil)
    }

    @Test func nextLocalSlotUsesNthActualExpiryWhenCapLowers() throws {
        let ledger = UsageLedger()
        let t = Date()
        _ = try ledger.begin(route: .apple, now: t)
        _ = try ledger.begin(route: .local, now: t.addingTimeInterval(10))
        _ = try ledger.begin(route: .openAI, now: t.addingTimeInterval(20))
        #expect(ledger.snapshot(now: t.addingTimeInterval(30)).nextLocalSlotAt == nil)
        try ledger.setDailyRequestCap(3)
        let firstExpiry = t.addingTimeInterval(UsageLedger.daySeconds)
        #expect(ledger.snapshot(now: t.addingTimeInterval(30)).nextLocalSlotAt == firstExpiry)
        try ledger.setDailyRequestCap(1)
        let thirdExpiry = firstExpiry.addingTimeInterval(20)
        #expect(ledger.snapshot(now: firstExpiry).nextLocalSlotAt == thirdExpiry)
        #expect(ledger.snapshot(now: thirdExpiry.addingTimeInterval(-1)).nextLocalSlotAt == thirdExpiry)
        #expect(ledger.snapshot(now: thirdExpiry).nextLocalSlotAt == nil)
        #expect(ledger.snapshot(now: thirdExpiry).localCapRemaining == 1)
        #expect(ledger.snapshot(now: thirdExpiry).providerReset == nil)
    }

    @Test func persistsKnownCountsAndRestoresUnfinishedAsInterrupted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let t = Date()
        var ledger: UsageLedger? = UsageLedger(directory: directory)
        try #require(ledger).setDailyRequestCap(2)
        let first = try #require(ledger).begin(route: .anthropic, model: "sensitive-placeholder", now: t)
        try #require(ledger).finish(first, outcome: .completed, inputTokens: 7, outputTokens: nil, now: t.addingTimeInterval(2))
        _ = try #require(ledger).begin(route: .local, now: t.addingTimeInterval(3))
        ledger = nil // simulate loss of the actual writer, not a competing live instance
        let reopened = UsageLedger(directory: directory)
        let usage = reopened.snapshot(now: t.addingTimeInterval(8))
        #expect(usage.day.requests == 2 && usage.day.completed == 1 && usage.day.interrupted == 1)
        #expect(usage.day.knownInputTokens == 7 && usage.day.knownOutputTokens == nil)
        #expect(usage.day.unknownElapsedRequests == 1)
        #expect(usage.localCapRemaining == 0)
        #expect(throws: UsageLedgerIssue.self) { try reopened.begin(route: .apple, now: t.addingTimeInterval(9)) }
        let persisted = try Data(contentsOf: directory.appendingPathComponent("usage.json"))
        #expect(!String(decoding: persisted, as: UTF8.self).contains("sensitive-placeholder"))
        let again = UsageLedger(directory: directory)
        #expect(again.snapshot(now: t.addingTimeInterval(10)).day.interrupted == 1)
    }

    @Test func liveOwnerExcludesCompetingRecoveryAndReloadsExactRollingCap() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:dir)}
        let first=UsageLedger(directory:dir)
        try first.setDailyRequestCap(1)
        let second=UsageLedger(directory:dir)
        let id=try first.begin(route:.local)
        let archive=dir.appendingPathComponent("usage.json")
        let before=try Data(contentsOf:archive)
        let competing=UsageLedger(directory:dir)
        #expect(competing.waitingForOtherWriter && !competing.canRepairStorage)
        #expect(competing.snapshot().day.inFlight==1)
        #expect(throws:UsageLedgerIssue.self){try competing.begin(route:.local)}
        #expect(throws:UsageLedgerIssue.self){try competing.reset()}
        competing.finish(id,outcome:.completed,inputTokens:100)
        #expect(try Data(contentsOf:archive)==before)
        first.finish(id,outcome:.interrupted,inputTokens:8,outputTokens:3)
        try competing.refreshFromDisk()
        #expect(competing.issue==nil && competing.snapshot().day.interrupted==1)
        #expect(competing.snapshot().day.knownInputTokens==8)
        #expect(throws:UsageLedgerIssue.capReached){try second.begin(route:.local)}
        #expect(second.snapshot().day.requests==1 && second.snapshot().localCapRemaining==0)
    }

    @Test func staleCapAndExternalArchiveCannotSilentlyOverwriteNewerRecord() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:dir)}
        let a=UsageLedger(directory:dir),b=UsageLedger(directory:dir)
        try a.setDailyRequestCap(4)
        #expect(throws:UsageLedgerIssue.staleSettings){try b.setDailyRequestCap(6)}
        #expect(b.dailyRequestCap==4)
        try b.setDailyRequestCap(5)
        let id=try a.begin(route:.local)
        #expect(a.dailyRequestCap==5)
        let url=dir.appendingPathComponent("usage.json"), exact=try Data(contentsOf:url)
        let foreign=Data("external replacement".utf8)
        try foreign.write(to:url,options:.atomic)
        a.finish(id,outcome:.completed,inputTokens:2)
        #expect(a.issue != nil)
        #expect(try Data(contentsOf:url)==foreign)
        #expect(throws:UsageLedgerIssue.self){try a.resetAfterStorageFailure()}
        try exact.write(to:url,options:.atomic)
        // Even identical bytes on a new inode are not the old reviewed
        // archive. A fresh stable read preserves recovered usage instead.
        #expect(throws:UsageLedgerIssue.self){try a.resetAfterStorageFailure()}
        try a.refreshFromDisk()
        #expect(a.snapshot().day.requests==1 && a.snapshot().day.interrupted==1)
        try a.reset()
        #expect(a.snapshot().day.requests==0)
    }

    @Test func explicitResetCannotEraseAnActiveAttempt() throws {
        let ledger = UsageLedger()
        let request = try ledger.begin(route: .local)
        #expect(throws: UsageLedgerIssue.self) { try ledger.reset() }
        #expect(ledger.snapshot().day.inFlight == 1)
        #expect(throws: UsageLedgerIssue.self) { try ledger.resetAfterStorageFailure() }
        ledger.finish(request, outcome: .cancelled)
        try ledger.reset()
        #expect(ledger.snapshot().day.requests == 0)
    }

    @Test func corruptHistoryIsNeverOverwrittenUntilExplicitReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("usage.json")
        let bad = Data("damaged ledger".utf8)
        try bad.write(to: url)
        let unrelated = directory.appendingPathComponent("chats.json")
        let chatData = Data("untouched chat fixture".utf8)
        try chatData.write(to: unrelated)
        let ledger = UsageLedger(directory: directory)
        #expect(ledger.issue != nil)
        #expect(throws: UsageLedgerIssue.self) { try ledger.begin(route: .local) }
        #expect(throws: UsageLedgerIssue.self) { try ledger.setDailyRequestCap(nil) }
        #expect(try Data(contentsOf: url) == bad)
        try ledger.resetAfterStorageFailure()
        #expect(ledger.issue == nil && ledger.dailyRequestCap == nil)
        #expect(try Data(contentsOf: unrelated) == chatData)
        #expect(throws: UsageLedgerIssue.self) { try ledger.resetAfterStorageFailure() }
        _ = try ledger.begin(route: .local)
        #expect(ledger.snapshot().day.requests == 1)
    }

    @Test func repairCannotEraseInflightAfterStorageFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = UsageLedger(directory: directory)
        try ledger.setDailyRequestCap(5)
        let request = try ledger.begin(route: .local)
        let url = directory.appendingPathComponent("usage.json")
        let saved = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(throws: UsageLedgerIssue.self) { try ledger.setDailyRequestCap(10) }
        #expect(ledger.issue != nil && ledger.snapshot().day.inFlight == 1)
        #expect(throws: UsageLedgerIssue.self) { try ledger.resetAfterStorageFailure() }
        ledger.finish(request, outcome: .cancelled)
        #expect(ledger.snapshot().day.cancelled == 1)
        // Never recursively remove an unexpected directory pretending to be
        // the ledger. Recovery may be retried once storage is safe again.
        #expect(throws: UsageLedgerIssue.self) { try ledger.resetAfterStorageFailure() }
        try FileManager.default.removeItem(at: url)
        try saved.write(to: url)
        #expect(throws: UsageLedgerIssue.self) { try ledger.resetAfterStorageFailure() }
        try ledger.refreshFromDisk()
        #expect(ledger.issue == nil && ledger.dailyRequestCap == 5)
        #expect(ledger.snapshot().day.interrupted == 1)
        #expect(ledger.snapshot().day.requests == 1)
    }

    @Test func unreviewableArchiveCannotResetLaterValidRestoration() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("usage.json")
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        let unavailable=UsageLedger(directory:directory)
        #expect(unavailable.issue != nil && !unavailable.canRepairStorage)
        try FileManager.default.removeItem(at:url)
        let restored=UsageLedger(directory:directory)
        try restored.setDailyRequestCap(3)
        let id=try restored.begin(route:.local)
        restored.finish(id,outcome:.completed,inputTokens:1)
        let bytes=try Data(contentsOf:url)
        #expect(throws:UsageLedgerIssue.self){try unavailable.reset()}
        #expect(try Data(contentsOf:url)==bytes)
        try unavailable.refreshFromDisk()
        #expect(unavailable.issue==nil && unavailable.dailyRequestCap==3 && unavailable.snapshot().day.completed==1)
    }

    @Test func localResponseLimitsPersistSeparatelyFromRequestHistoryAndCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = UsageLedger(directory: dir)
        #expect(ledger.localBudget == .unrestricted)
        try ledger.setDailyRequestCap(3)
        let request = try ledger.begin(route: .local)
        ledger.finish(request, outcome: .interrupted)
        let selected = LocalInferenceBudget(time: .oneMinute, output: .sixteenKiB)
        try ledger.setLocalBudget(selected)
        let reopened = UsageLedger(directory: dir)
        #expect(reopened.localBudget == selected)
        #expect(reopened.snapshot().day.requests == 1 && reopened.snapshot().localCapRemaining == 2)
        try reopened.setLocalBudget(.unrestricted)
        let noLimit = UsageLedger(directory: dir)
        #expect(noLimit.localBudget == .unrestricted && noLimit.dailyRequestCap == 3)
        #expect(noLimit.snapshot().day.interrupted == 1)
        try noLimit.reset()
        #expect(UsageLedger(directory: dir).localBudget == .unrestricted)
    }

    @Test func firstVisibleTimeIsCapturedOnceAndPersistedOnlyForFinishedAttempt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = UsageLedger(directory: dir)
        let t = Date()
        let id = try ledger.begin(route: .local, now: t)
        ledger.noteFirstVisibleDelta(id, now: t.addingTimeInterval(0.25))
        ledger.noteFirstVisibleDelta(id, now: t.addingTimeInterval(0.75))
        #expect(ledger.snapshot(now: t).day.performance.firstVisibleSamples == 0)
        ledger.finish(id, outcome: .completed, outputTokens: 20, now: t.addingTimeInterval(2))
        let failed = try ledger.begin(route: .local, now: t.addingTimeInterval(3))
        ledger.noteFirstVisibleDelta(failed, now: t.addingTimeInterval(3.5))
        ledger.finish(failed, outcome: .failed, now: t.addingTimeInterval(100))
        let reopened = UsageLedger(directory: dir)
        let totals = reopened.snapshot(now: t.addingTimeInterval(101)).day
        #expect(totals.performance.completedCount == 1)
        #expect(totals.performance.elapsedSamples == 1 && totals.performance.medianElapsed == 2)
        #expect(totals.performance.firstVisibleSamples == 1 && totals.performance.medianFirstVisible == 0.25)
        #expect(totals.performance.reportedOutputPerSecond == 10)
        #expect(totals.failed == 1 && totals.requests == 2)
    }

    @Test func performancePercentilesUseOnlyMeasuredCompletedSamplesAndWeightedReportedRate() {
        let t = Date()
        var records: [UsageRecord] = []
        for index in 1...12 {
            var record = UsageRecord(route: .local, started: t)
            record.outcome = .completed
            record.elapsed = Double(index)
            if index <= 2 { record.outputTokens = index * 10 }
            if index <= 4 { record.firstVisibleElapsed = Double(index) / 10 }
            records.append(record)
        }
        var failed = UsageRecord(route: .local, started: t)
        failed.outcome = .failed; failed.elapsed = 10000; failed.outputTokens = 9999
        records.append(failed)
        var unmeasured = UsageRecord(route: .local, started: t)
        unmeasured.outcome = .completed
        records.append(unmeasured)
        let perf = UsageTotals(records).performance
        #expect(perf.completedCount == 13 && perf.elapsedSamples == 12)
        #expect(perf.medianElapsed == 6.5 && perf.p95Elapsed == 12)
        #expect(perf.firstVisibleSamples == 4 && perf.medianFirstVisible == 0.25)
        #expect(perf.outputRateSamples == 2 && perf.reportedOutputPerSecond == 10)
        #expect(UsageTotals(Array(records.prefix(9))).performance.p95Elapsed == nil)
    }

    @Test func aggregateReportNeverIncludesRawIDsOrModelNames() throws {
        let ledger = UsageLedger()
        let id = try ledger.begin(route: .apple, model: "fixture-secret-name")
        ledger.finish(id, outcome: .completed, outputTokens: 5)
        let report = UsageSummaryReport.make(snapshot: ledger.snapshot(), week: false)
        #expect(report.contains("rolling 24 hours"))
        #expect(report.contains("Apple on-device"))
        #expect(report.contains("Output") || report.contains("output"))
        #expect(!report.contains(id.uuidString) && !report.contains("fixture-secret-name"))
        #expect(report.contains("not decode rate"))
    }

    @Test func actualMonotonicClockMeasuresFirstVisibleAndCompletedDuration() async throws {
        let ledger = UsageLedger()
        let id = try ledger.begin(route: .local)
        try await Task.sleep(for: .milliseconds(12))
        ledger.noteFirstVisibleDelta(id)
        try await Task.sleep(for: .milliseconds(12))
        ledger.finish(id, outcome: .completed, outputTokens: 4)
        let observed = ledger.snapshot().day.performance
        let first = try #require(observed.medianFirstVisible)
        let total = try #require(observed.medianElapsed)
        #expect(first > 0 && total >= first && observed.outputRateSamples == 1)
    }

}
