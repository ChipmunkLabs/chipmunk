import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct PluginSignInFramingTests {
    private func request(_ target:String="/?state=fixture&code=exact",version:String="HTTP/1.1",headers:String="Host: 127.0.0.1:53682",body:String="")->Data {
        Data(("GET "+target+" "+version+"\r\n"+headers+"\r\n\r\n"+body).utf8)
    }

    @Test func ordinaryCompleteBrowserGETPreservesExactOpaqueFields() throws {
        let bytes=request("/?state=fixture&code=a%2Bb%2Fc%3D&client_id=registration&scope=read%20only",
                          headers:"hOsT:127.0.0.1:53682\r\nAccept: text/html\r\nContent-Length: 0")
        let grant=try #require(PluginSignIn.parse(bytes,state:"fixture")).get()
        #expect(grant.code=="a+b/c=" && grant.clientID=="registration")
        let http10=try #require(PluginSignIn.parse(request(version:"HTTP/1.0"),state:"fixture")).get()
        #expect(http10.code=="exact" && http10.clientID==nil)
        #expect(PluginSignIn.parse(bytes,state:"different")==nil)
        let declined=try #require(PluginSignIn.parse(request("/?state=fixture&error=access_denied&error_description=no%20thanks"),state:"fixture"))
        if case .failure = declined {} else {Issue.record("Expected explicit declined result")}
    }

    @Test func malformedFramingAndAmbiguousDecodedOAuthFieldsNeverConsumeState() {
        let valid=request()
        let malformed:[Data]=[
            valid.dropLast(2),request(version:"NOTHTTP"),request(version:"HTTP/2"),
            Data("GET  /?state=fixture&code=exact  HTTP/1.1\r\nHost: 127.0.0.1:53682\r\n\r\n".utf8),
            Data("GET /?state=fixture&code=exact HTTP/1.1\nHost: 127.0.0.1:53682\n\n".utf8),
            request(headers:"Host: 127.0.0.1:53682\r\nHost: 127.0.0.1:53682"),
            request(headers:"Host: 127.0.0.1:53682\r\n host: evil.test"),
            request(headers:"Host : 127.0.0.1:53682"),request(headers:"Host: evil.test"),
            request(headers:"Host: 127.0.0.1:53682\r\nTransfer-Encoding: chunked",body:"0\r\n\r\n"),
            request(headers:"Host: 127.0.0.1:53682\r\nContent-Length: 1",body:"a"),request(body:"a"),
            request("/wrong?state=fixture&code=exact"),request("//127.0.0.1:53682/?state=fixture&code=exact"),
            request("/?state=fixture&code=exact#fragment"),request("/?state=fixture&code=exact&unknown=%ZZ"),
            request("/?state=fixture&code=exact&unknown=%FF"),request("/?state=fixture&code=exact&unknown"),
            request("/?state=fixture&code=exact&unknown=%00"),
            request("/?state=fixture&%73tate=fixture&code=exact"),request("/?state=fixture&code=exact&%63ode=other"),
            request("/?state=fixture&code=exact&error=denied"),request("/?state=fixture&error=denied&error=other"),
            request("/?state=fixture&code=exact&client_id="),request("/?state=fixture&code=exact&client_id=x&client_id=x"),
            request("/?state=fixture&code=raw\u{0301}"),request("/?state=fixture&code=%00"),request("/?state=fixture&code=%FF"),
            request("/?state=fixture"),request("/?state=fixture&code="),Data(repeating:65,count:16_385)
        ]
        for bytes in malformed {#expect(PluginSignIn.parse(bytes,state:"fixture")==nil)}
        // A malformed message never changes a pure parser's one-shot state
        // input; the same callback can still be recognized if valid.
        #expect(PluginSignIn.parse(valid,state:"fixture") != nil)
    }
}
