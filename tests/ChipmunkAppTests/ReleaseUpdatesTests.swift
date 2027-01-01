import Foundation
import Testing
@testable import ChipmunkApp

struct ReleaseUpdatesTests {
    private func metadata(_ tag: String, draft: Bool = false, prerelease: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": prerelease,
            "html_url": "https://example.invalid/malicious", "assets": [["browser_download_url": "https://example.invalid/executable"]]])
    }

    @Test func stableVersionsCompareNumericallyAndIgnoreUntrustedLinks() throws {
        #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata("v1.10.0"), installed: "1.2.0") == .newer(ReleaseUpdates.Version("1.10.0")!))
        #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata("v1.2.0"), installed: "1.2.0") == .current(ReleaseUpdates.Version("1.2.0")!))
        #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata("1.2.0"), installed: "2.0.0") == .ahead(ReleaseUpdates.Version("1.2.0")!))
        #expect(ReleaseUpdates.releasePage.absoluteString == "https://github.com/ChipmunkLabs/chipmunk/releases")
    }

    @Test func malformedAndPrereleaseMetadataCannotClaimAnUpdate() throws {
        for tag in ["v1.2", "v01.2.3", "v1.2.3-beta", "v1.2.3/evil", "1..2", "1.2.999999999999999999999999999999999"] {
            #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata(tag), installed: "1.2.0") == .invalidResponse)
        }
        #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata("v2.0.0", draft: true), installed: "1.0.0") == .invalidResponse)
        #expect(ReleaseUpdates.evaluate(status: 200, data: try metadata("v2.0.0", prerelease: true), installed: "1.0.0") == .invalidResponse)
        #expect(ReleaseUpdates.evaluate(status: 200, data: Data(repeating: 32, count: ReleaseUpdates.responseLimit + 1), installed: "1.0.0") == .invalidResponse)
        #expect(ReleaseUpdates.evaluate(status: 200, data: Data(), installed: nil) == .developmentBuild)
    }

    @Test func requestIsFixedReadOnlyAndCredentialFree() {
        let request = ReleaseUpdates.request()
        #expect(request.url == ReleaseUpdates.endpoint)
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(!request.httpShouldHandleCookies)
        #expect(ReleaseUpdates.evaluate(status: 404, data: Data(), installed: "1.0.0") == .noPublicRelease)
        #expect(ReleaseUpdates.evaluate(status: 429, data: Data(), installed: "1.0.0") == .rateLimited)
        #expect(ReleaseUpdates.evaluate(status: 302, data: Data(), installed: "1.0.0") == .unavailable)
    }
}
