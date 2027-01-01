import Testing
@testable import ChipmunkApp

struct CodingDiffNavigationTests {
    @Test func previousNextWrapWithinExactVisibleDiffRows() {
        let a = DiffLine.ID(file: 1, offset: 2), b = DiffLine.ID(file: 1, offset: 9), c = DiffLine.ID(file: 2, offset: 1)
        let rows = [a,b,c]
        #expect(CodingDiffNavigation.next(current: nil, stops: [], forward: true) == nil)
        #expect(CodingDiffNavigation.next(current: nil, stops: rows, forward: true) == a)
        #expect(CodingDiffNavigation.next(current: nil, stops: rows, forward: false) == c)
        #expect(CodingDiffNavigation.next(current: a, stops: rows, forward: true) == b)
        #expect(CodingDiffNavigation.next(current: a, stops: rows, forward: false) == c)
        #expect(CodingDiffNavigation.next(current: c, stops: rows, forward: true) == a)
        #expect(CodingDiffNavigation.next(current: b, stops: [a,c], forward: true) == a)
    }
}

struct WorkspaceFindSurfaceTests {
    @Test func activeDiffAndSourceNeverRouteFindToHiddenConversation() {
        #expect(WorkspaceFindSurface.resolve(hasDiff: true, hasSource: true, conversationReady: true) == .diff)
        #expect(WorkspaceFindSurface.resolve(hasDiff: false, hasSource: true, conversationReady: true) == .source)
        #expect(WorkspaceFindSurface.resolve(hasDiff: false, hasSource: false, conversationReady: true) == .conversation)
        #expect(WorkspaceFindSurface.resolve(hasDiff: false, hasSource: false, conversationReady: false) == .none)
    }
}
