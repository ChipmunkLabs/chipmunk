import Foundation
import Testing
@testable import ChipmunkApp
@testable import ChipmunkCore

private final class CatalogCapacityStub: URLProtocol {
    override class func canInit(with request:URLRequest)->Bool{true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest{request}
    override func startLoading(){
        guard let url=request.url,request.httpMethod=="GET" else {
            client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse));return
        }
        let body:String
        if url.host=="api.anthropic.com",request.value(forHTTPHeaderField:"x-api-key")=="fixture-token" {
            let query=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            if query.contains(where:{$0.name=="after_id" && $0.value=="cursor-2"}) {
                body = #"{"data":[{"id":"claude-b","max_input_tokens":32768,"max_tokens":4096}],"has_more":false}"#
            } else {
                body = #"{"data":[{"id":"claude-a","max_input_tokens":16384,"max_tokens":512}],"has_more":true,"last_id":"cursor-2"}"#
            }
        } else if url.host=="generativelanguage.googleapis.com",request.value(forHTTPHeaderField:"x-goog-api-key")=="fixture-token" {
            body = #"{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"],"inputTokenLimit":32000,"outputTokenLimit":2048}]}"#
        } else {
            client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse));return
        }
        let response=HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(body.utf8));client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading(){}
}

@MainActor
struct CloudCapabilityTests {
    @Test func actualCatalogPaginationAndAdvertisedOutputPreflightNeverMeterOrSend() async throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[CatalogCapacityStub.self]
        let session=URLSession(configuration:config)
        defer{session.invalidateAndCancel();try? FileManager.default.removeItem(at:folder)}
        let model=ChatViewModel(store:SessionStore(directory:folder),cloudSession:session,autoLoad:false)
        await model.accounts.connect(.anthropic,key:"fixture-token")?.value
        let claude=try #require(model.accounts.connections[.anthropic])
        #expect(claude.models==["claude-a","claude-b"])
        #expect(claude.limits["claude-a"]?.input==16384 && claude.limits["claude-a"]?.output==512)
        #expect(claude.limits["claude-b"]?.output==4096)
        model.draftPrompt="Reviewed task"
        #expect(throws:CloudIssue.requestedOutputTooHigh){
            try model.previewCloud(.anthropic,modelID:"claude-a",include:[],budget:1024)
        }
        let allowed=try model.previewCloud(.anthropic,modelID:"claude-a",include:[],budget:512)
        #expect(allowed.catalogLimits?.output==512)
        let body=try #require(try JSONSerialization.jsonObject(with:allowed.body()) as? [String:Any])
        #expect(body["max_tokens"] as? Int==512)
        #expect(model.accounts.permits(allowed))
        await model.accounts.connect(.gemini,key:"fixture-token")?.value
        let gemini=try #require(model.accounts.connections[.gemini])
        #expect(gemini.limits["gemini-test"]?.input==32000)
        #expect(gemini.limits["gemini-test"]?.output==2048)
        #expect(throws:CloudIssue.requestedOutputTooHigh){
            try model.previewCloud(.gemini,modelID:"gemini-test",include:[],budget:4096)
        }
        #expect(model.usage.snapshot().day.requests==0 && model.current==nil)
    }
    @Test func opaquePageCursorRoundTripsWithoutQueryInjection() throws {
        let cursor="cursor+ x&="
        let request=try CloudTransport.request(.anthropic,token:"fixture-token",page:cursor)
        let url=try #require(request.url)
        #expect(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="after_id"})?.value==cursor)
        #expect(url.absoluteString.contains("cursor%2B%20x%26%3D"))
        #expect(!url.absoluteString.contains("fixture-token"))
    }

    @Test func invalidOrConflictingMetadataNeverBecomesAClaimedLimit() throws {
        let data = Data(#"{"models":[{"name":"models/gemini-a","supportedGenerationMethods":["generateContent"],"inputTokenLimit":true,"outputTokenLimit":2.5},{"name":"models/gemini-b","supportedGenerationMethods":["generateContent"],"outputTokenLimit":1000},{"name":"models/gemini-b","supportedGenerationMethods":["generateContent"],"outputTokenLimit":2000}]}"#.utf8)
        let result=try CloudTransport.detailedCatalog(.gemini,data:data)
        #expect(result.catalog.names==["gemini-a","gemini-b"] && result.catalog.limits.isEmpty)
        let unknown=try CloudTransport.detailedCatalog(.openAI,data:Data(#"{"data":[{"id":"unknown","max_input_tokens":1,"max_tokens":1}]}"#.utf8))
        #expect(unknown.catalog.limits.isEmpty)
    }
}
