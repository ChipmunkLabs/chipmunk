import Foundation
import Testing
@testable import ChipmunkApp

struct UsageActivityTests {
    @MainActor @Test func actualLedgerActivityReconcilesWithRollingTotalsAfterClockRollback() throws {
        let ledger=UsageLedger(), now=Date(timeIntervalSince1970:1_800_000_000)
        let before=now.addingTimeInterval(-6*3600), future=now.addingTimeInterval(30)
        let one=try ledger.begin(route:.local,now:before)
        ledger.finish(one,outcome:.completed,now:before.addingTimeInterval(1))
        let two=try ledger.begin(route:.apple,now:future)
        ledger.finish(two,outcome:.failed,now:future.addingTimeInterval(1))
        let snapshot=ledger.snapshot(now:now)
        #expect(snapshot.dayActivity.counted==snapshot.day.requests && snapshot.weekActivity.counted==snapshot.week.requests)
        #expect(snapshot.dayActivity.completed==snapshot.day.completed && snapshot.dayActivity.futureRequests==1)
        #expect(snapshot.localCapRemaining==nil)
    }

    @Test func rollingBucketsAndClockRollbackReconcileWithSummaryCounts() {
        let now=Date(timeIntervalSince1970:1_800_000_000)
        func row(_ age:TimeInterval,_ outcome:UsageOutcome)->UsageRecord {
            var value=UsageRecord(route:.apple,started:now.addingTimeInterval(-age))
            value.outcome=outcome;return value
        }
        let inputs=[row(0,.completed),row(4*3600-1,.cancelled),row(4*3600,.completed),
                    row(24*3600-1,.failed),row(24*3600,.completed),row(-12,.inFlight)]
        let day=UsageActivity(inputs,now:now,step:4*3600,count:6)
        #expect(day.buckets.map(\.requests)==[1,0,0,0,1,2])
        #expect(day.buckets.map(\.completed)==[0,0,0,0,1,1])
        #expect(day.futureRequests==1 && day.counted==5 && day.completed==2)
        let week=UsageActivity(inputs,now:now,step:24*3600,count:7)
        #expect(week.buckets.map(\.requests)==[0,0,0,0,0,1,4])
        #expect(week.counted==6 && week.completed==3)
    }
}
