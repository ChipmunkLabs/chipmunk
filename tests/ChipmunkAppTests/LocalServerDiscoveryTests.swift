import Foundation
import Testing
@testable import ChipmunkApp

private actor DiscoveryProbeRecorder {
    var requests: [URLRequest] = []
    func reply(_ request: URLRequest) -> LocalServerDiscovery.Reply {
        requests.append(request)
        switch request.url?.port {
        case 8000: return .init(status: 401, data: Data("private detail".utf8), url: request.url)
        case 11434: return .init(status: 200, data: Data(#"{"data":[{"id":"fixture-a"},{"id":"fixture-a"},{"id":"fixture-b"}]}"#.utf8), url: request.url)
        default: return .init(status: 200, data: Data(#"{"data":[]}"#.utf8), url: request.url)
        }
    }
}

struct LocalServerDiscoveryTests {
    @Test func threeExactCredentialFreeLoopbackCatalogRequestsAndStablePresets() async throws {
        let fixture = DiscoveryProbeRecorder()
        let results = await LocalServerDiscovery.scan(probe: { await fixture.reply($0) })
        #expect(results.map(\.presetName) == ["oMLX", "Ollama", "LM Studio"])
        #expect(results.map(\.state) == [.authRequired, .catalog(2), .empty])
        let requests = await fixture.requests
        #expect(requests.count == 3)
        #expect(Set(requests.compactMap { $0.url?.port }) == [8000, 11434, 1234])
        #expect(requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.scheme == "http" && $0.url?.host == "127.0.0.1" &&
                $0.url?.path == "/v1/models" && $0.httpBody == nil && $0.httpBodyStream == nil &&
                $0.value(forHTTPHeaderField: "Authorization") == nil &&
                $0.value(forHTTPHeaderField: "Cookie") == nil && !$0.httpShouldHandleCookies
        })
    }

    @Test func catalogClassificationRejectsRedirectAndUnboundedOrMalformedResponse() throws {
        let url = try #require(LocalServerDiscovery.request(.ollama).url)
        let make: (Int, Data, URL?) -> LocalServerDiscovery.Reply = { .init(status: $0, data: $1, url: $2) }
        #expect(LocalServerDiscovery.evaluate(make(200, Data(#"{"data":[{"id":"a"}]}"#.utf8), URL(string: "https://example.invalid/models")), for: url) == .redirect)
        #expect(LocalServerDiscovery.evaluate(make(302, Data(), url), for: url) == .redirect)
        #expect(LocalServerDiscovery.evaluate(make(429, Data(), url), for: url) == .limited)
        #expect(LocalServerDiscovery.evaluate(make(403, Data(), url), for: url) == .denied)
        #expect(LocalServerDiscovery.evaluate(make(200, Data(#"{"data":[{"id":""}]}"#.utf8), url), for: url) == .unsupported)
        #expect(LocalServerDiscovery.evaluate(make(200, Data(repeating: 32, count: LocalServerDiscovery.limit + 1), url), for: url) == .unsupported)
        #expect(LocalServerDiscovery.evaluate(make(200, Data("html".utf8), url), for: url) == .unsupported)
    }
}
