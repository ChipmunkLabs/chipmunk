import Foundation
import Testing
@testable import ChipmunkCore

struct LocalModelCatalogTests {
    @Test func consistentNamesCapabilitiesAndExactDuplicatePolicy() throws {
        let raw = #"""
        {"models":[
          {"name":"name-only","max_model_len":8192},
          {"slug":"slug-only","context_length":4096},
          {"id":"id-only","name":"display alias","max_model_len":true},
          {"id":"id-only","name":"another display alias","max_model_len":false},
          {"id":"embedding-model","type":"embedding"},
          {"id":"not-chat","capabilities":{"chat":false}},
          {"id":"invalid-cap","max_model_len":3.5},
          {"id":"  ", "name":"must-not-fallback"}
        ]}
        """#
        let result = try LocalModelCatalog(data: Data(raw.utf8))
        #expect(result.kind == .usable)
        #expect(result.models.map(\.name) == ["name-only","slug-only","id-only","invalid-cap"])
        #expect(result.models.map(\.maxModelLen) == [8192,4096,nil,nil])
        #expect(result.excludedNonChat == 2 && result.excludedInvalid == 1)
    }

    @Test func emptyNonChatMalformedOversizedAndAmbiguousAreDistinct() throws {
        #expect(try LocalModelCatalog(data: Data(#"{"data":[]}"#.utf8)).kind == .empty)
        #expect(try LocalModelCatalog(data: Data(#"{"data":[{"id":"vector","model_type":"embedding"}]}"#.utf8)).kind == .nonChatOnly)
        for invalid in [
            #"{"data":[{"id":"","slug":"fallback"}]}"#,
            #"{"data":[{"id":"x","max_model_len":2},{"id":"x","max_model_len":3}]}"#,
            #"{"data":[{"id":"e\u0301"},{"id":"\u00e9"}]}"#,
            #"{"data":[{"id":"x"},{"id":"x","type":"embedding"}]}"#,
            #"{"data":[],"models":[]}"#,
            #"{"data":[{"id":"bad\u0000name"}]}"#
        ] { #expect(throws: LocalModelCatalog.Invalid.self) { try LocalModelCatalog(data: Data(invalid.utf8)) } }
        #expect(throws: LocalModelCatalog.Invalid.self) { try LocalModelCatalog(data: Data(repeating: 32, count: LocalModelCatalog.maxBytes + 1)) }
        let entries = Array(repeating: ["id":"duplicate"], count: LocalModelCatalog.maxEntries + 1)
        let excess = try JSONSerialization.data(withJSONObject: ["data": entries])
        #expect(throws: LocalModelCatalog.Invalid.self) { try LocalModelCatalog(data: excess) }
    }

    @Test func actualConnectorUsesSameCatalogAndEnforcesStreamingLimit() async throws {
        let id = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); StubURLProtocol.unregister(id: id) }
        let endpoint = try #require(LocalAPIEndpoint("http://localhost:1234/" + id))
        let client = OMLXClient(endpoint: endpoint, session: session)
        let body = #"{"models":[{"name":"named"},{"slug":"slugged"},{"id":"embed","type":"embedding"}]}"#
        StubURLProtocol.register(id: id, status: 200, body: body)
        #expect(try await client.listCatalog() == LocalModelCatalog(data: Data(body.utf8)))
        StubURLProtocol.register(id: id, status: 200, body: String(repeating: " ", count: LocalModelCatalog.maxBytes + 1))
        await #expect(throws: ModelServerError.self) { try await client.listCatalog() }
    }
}
