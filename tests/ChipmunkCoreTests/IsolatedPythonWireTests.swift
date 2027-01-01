import Foundation
import Testing
@testable import ChipmunkCore

struct IsolatedPythonWireTests {
    private func request(files: [IsolatedPythonFile]? = nil) -> IsolatedPythonRequest {
        let content = Data("import unittest\nclass TestExact(unittest.TestCase):\n def test_one(self): pass\n".utf8)
        return .init(files: files ?? [.init(path: "test_exact.py", content: content)],
                     selection: .init(path: "test_exact.py", suite: "TestExact", method: "test_one"))
    }

    @Test func canonicalBoundedWireContainsOnlyReviewedRelativeBytes() throws {
        let value = request(files: [.init(path: "test_exact.py", content: Data([0xef,0xbb,0xbf,0x61])),
                                    .init(path: "folder/fixture.txt", content: Data("a\r\nb\r".utf8))])
        #expect(value.valid)
        let data = try IsolatedPythonLimits.encode(value)
        #expect(try IsolatedPythonLimits.decodeRequest(data) == value)
        #expect(value.sourceDigest == IsolatedPythonLimits.digest(Data([0xef,0xbb,0xbf,0x61])))
        let raw = String(decoding: data, as: UTF8.self)
        let extra = Data(("{\"extra\":true," + raw.dropFirst()).utf8)
        let duplicate = Data(("{\"version\":1," + raw.dropFirst()).utf8)
        #expect(throws: (any Error).self) { try IsolatedPythonLimits.decodeRequest(extra) }
        #expect(throws: (any Error).self) { try IsolatedPythonLimits.decodeRequest(duplicate) }
    }

    @Test func pathCollisionsSecretsTraversalAndByteLimitsAreRejected() throws {
        let valid = request()
        let test = try #require(valid.files.first)
        for path in ["../other.py", "/Users/example/file.txt", "a/../b.py", "a//b.py", ".git/config.txt",
                     "venv/site-packages/x.py", "a\\b.py", "a/\u{0000}b.py", "a/b.exe"] {
            #expect(!request(files: [test,.init(path: path,content:Data("x".utf8))]).valid)
        }
        #expect(!request(files:[test,.init(path:"TEST_EXACT.py",content:Data("other".utf8))]).valid)
        #expect(!request(files:[test,.init(path:"a.py",content:Data()),.init(path:"a.py/b.py",content:Data())]).valid)
        #expect(!request(files:[test,.init(path:"secret.txt",content:Data("-----BEGIN PRIVATE KEY-----".utf8))]).valid)
        #expect(!request(files:[test,.init(path:"data.txt",content:Data(repeating:65,count:IsolatedPythonLimits.maximumFileBytes+1))]).valid)
        #expect(!request(files:[test,.init(path:"one.txt",content:Data(repeating:65,count:IsolatedPythonLimits.maximumFileBytes)),.init(path:"two.txt",content:Data(repeating:65,count:IsolatedPythonLimits.maximumFileBytes))]).valid)
    }

    @Test func pathTraversalUsesRawPOSIXSeparatorsAndExactComponents() throws {
        for path in ["/\u{0301}absolute.py", ".\u{0301}hidden.py", "safe/.\u{0301}hidden.py",
                     "safe/\u{0301}/../outside.py", "safe\\\u{0301}/file.py",
                     "safe/./file.py", "safe//file.py", "VENV/file.py", "NODE_MODULES/file.py"] {
            #expect(!IsolatedPythonLimits.safePath(path), "Rejected raw path: \(path)")
        }
        let valid = "dir/\u{0301}inner/fi\u{0301}le.py"
        let raw = try #require(IsolatedPythonLimits.safePathComponents(valid))
        #expect(raw.map { Data($0.utf8) } == ["dir", "\u{0301}inner", "fi\u{0301}le.py"].map { Data($0.utf8) })
        let base = request()
        let test = try #require(base.files.first)
        #expect(request(files: [test, .init(path: valid, content: Data())]).valid)
        #expect(!request(files: [test, .init(path: "a.py", content: Data()),
                                 .init(path: "a.py/\u{0301}nested.py", content: Data())]).valid)
    }

    @Test func onlyExactSuccessfulOrFailedNamedObservationCanQualify() throws {
        let value = request()
        let digest = try #require(value.sourceDigest), runtime = String(repeating:"a",count:64)
        let receipt = IsolatedPythonTestReceipt(id:value.id.uuidString.lowercased(),path:value.selection.path,
            suite:value.selection.suite,method:value.selection.method,sourceDigest:digest,testsRun:1,
            failures:0,errors:0,skipped:0,expectedFailures:0,unexpectedSuccesses:0)
        func observation(outcome:IsolatedPythonObservation.Outcome = .exited, exit:Int32?=0, changed:[String]=[], cleanup:Bool=true,
                         evidence:IsolatedPythonTestReceipt?=receipt) -> IsolatedPythonObservation {
            .init(id:value.id,runtime:IsolatedPythonLimits.runtimeVersion,runtimeDigest:runtime,outcome:outcome,exitCode:exit,
                  output:"fixture",changedPaths:changed,receipt:evidence,cleanupConfirmed:cleanup,issue:nil)
        }
        #expect(observation().verifiedNamedExecution(value))
        #expect(!observation(exit:1).verifiedNamedExecution(value))
        #expect(!observation(changed:["test_exact.py"]).verifiedNamedExecution(value))
        #expect(!observation(cleanup:false).verifiedNamedExecution(value))
        #expect(!observation(outcome:.cancelled).verifiedNamedExecution(value))
        #expect(!observation(evidence:nil).verifiedNamedExecution(value))
        let skipped=IsolatedPythonTestReceipt(id:receipt.id,path:receipt.path,suite:receipt.suite,method:receipt.method,
            sourceDigest:digest,testsRun:1,failures:0,errors:0,skipped:1,expectedFailures:0,unexpectedSuccesses:0)
        #expect(!observation(evidence:skipped).verifiedNamedExecution(value))
    }
}
