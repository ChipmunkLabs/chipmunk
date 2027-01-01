import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CodingStrictJSONTests {
    @Test func scannerRejectsDuplicateEscapedKeysInvalidSyntaxAndExcessNesting() throws {
        for invalid in [#"{"a":1,"a":2}"#, #"{"a":1,"\u0061":2}"#, #"{"x":[{"title":"x","title":"y"}]}"#,
                        #"{"x":01}"#, #"{"x":1e}"#, #"{"x":1.}"#, #"{"x":+1}"#, #"{"x":1,}"#,
                        #"[1,]"#, #"[true] false"#, #"{"x":"\q"}"#, #"{"x":"\uD800"}"#] {
            #expect(throws: ProjectProblem.self) { try CodingStrictJSON.decode(Data(invalid.utf8)) }
        }
        let nested = String(repeating: "[", count: 14) + "0" + String(repeating: "]", count: 14)
        #expect(throws: ProjectProblem.self) { try CodingStrictJSON.decode(Data(nested.utf8)) }
        #expect(throws: ProjectProblem.self) { try CodingStrictJSON.decode(Data("[1,2,3]".utf8), maxValues: 3) }
        let parsed = try #require(CodingStrictJSON.decode(Data(#"[1,1.0,1e0,true,-2,0,"1"]"#.utf8)).array)
        #expect(parsed.map(\.integer) == [1,nil,nil,nil,-2,0,nil])
        #expect(try CodingStrictJSON.decode(Data(#"{"x":"\uD83E\uDD8A"}"#.utf8)).object?["x"]?.string == "🦊")
    }

    @Test func guidedAndBatchCompleteProposalsRejectAmbiguousNumbersUnknownKeysAndUnsafeText() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("a.py", "value = 1\n"); try disk.write("b.py", "OTHER = 2\n")
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "a.py"), ProjectEntry(id: "b.py")])
        let draft = try CodingWorkflowDraft(goal: "Change complete file", names: ["a.py","b.py"], index: index, runner: .python, filter: "test_value")
        let batch = try ProjectBatchSelection(names: ["a.py","b.py"], index: index)
        let invalidRows = [#"{"number":1,"number":1,"text":"x"}"#,
                           #"{"number":1,"\u006eumber":1,"text":"x"}"#,
                           #"{"number":1,"text":"x","text":"y"}"#,
                           #"{"number":1.0,"text":"x"}"#, #"{"number":1e0,"text":"x"}"#,
                           #"{"number":true,"text":"x"}"#, #"{"number":1,"text":"x","path":"other"}"#,
                           #"{"number":1,"text":"\u0000"}"#, #"{"number":1,"text":"PRIVATE KEY-----"}"#]
        for row in invalidRows {
            let payload = "[" + row + #",{"number":2,"text":"unchanged"}]"#
            #expect(throws: ProjectProblem.self) { try draft.decode(payload, format: .complete) }
            #expect(throws: ProjectProblem.self) { try batch.decode(payload) }
        }
        let valid = #"[{"text":"a","number":1},{"number":2,"text":"b"}]"#
        #expect(try draft.decode(valid, format: .complete) == ["a.py":"a","b.py":"b"])
        #expect(try batch.decode("```json\r\n" + valid + "\r\n```") == ["a.py":"a","b.py":"b"])
        #expect(try root.read("a.py").text == "value = 1\n")
    }

    @Test func planningRejectsAmbiguousNestedEvidenceAndNumericCoercionBeforeLocalAction() throws {
        let disk = ScratchProject(); defer { disk.cleanup() }
        try disk.write("a.py", "a\n"); try disk.write("b.py", "b\n")
        let root = try ProjectFolderScope(disk.url), index = ProjectIndex(root: root, entries: [ProjectEntry(id: "a.py"), ProjectEntry(id: "b.py")])
        let request = try ProjectCodePlanRequest(goal: "Review", candidates: ["a.py","b.py"], initial: ["a.py"], index: index)
        for invalid in [#"{"kind":"read","kind":"read","files":[2],"reason":"More"}"#,
                        #"{"kind":"read","files":[2.0],"reason":"More"}"#,
                        #"{"kind":"read","files":[2e0],"reason":"More"}"#,
                        #"{"kind":"read","files":[true],"reason":"More"}"#,
                        #"{"kind":"plan","summary":"Plan","steps":[{"title":"a","title":"b","description":"step","evidence":[1]}],"checks":["Test"],"risks":[]}"#,
                        #"{"kind":"plan","summary":"Plan","steps":[{"title":"a","description":"step","evidence":[1.0]}],"checks":["Test"],"risks":[]}"#] {
            #expect(throws: ProjectProblem.self) { try ProjectCodePlanReply.decode(invalid, request: request, supplied: [1], denied: [], allowRead: true) }
        }
        let valid = #"{"kind":"read","files":[2],"reason":"More"}"#
        guard case .read(let read) = try ProjectCodePlanReply.decode(valid, request: request, supplied: [1], denied: [], allowRead: true) else { Issue.record("Valid read rejected"); return }
        #expect(read.files == [2])
    }
}
