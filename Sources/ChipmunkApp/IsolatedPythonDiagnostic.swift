import SwiftUI
import AppKit
import Foundation
import Darwin
import ChipmunkCore

/// Documented developer self-check: fixed synthetic fixtures only, and only
/// with the explicit temporary-library launch argument. No project, account,
/// provider, or production library is opened by the diagnostic.
struct IsolatedPythonDiagnosticView: View {
    @State private var began=false
    @State private var message="Verifying the packaged isolated Python worker…"

    var body: some View {
        VStack(spacing:14) {
            Image(systemName:"lock.shield").font(.system(size:35))
            Text(message).font(.headline)
            Text("Synthetic exact test, sandbox and cancellation proof. No project or model is used.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            ProgressView()
        }.padding(30).frame(minWidth:390,minHeight:220)
        .task {
            guard !began else{return};began=true
            let report=await IsolatedPythonDiagnostic.run()
            message=report.passed ? "Isolated Python verification passed" : "Isolated Python verification did not pass"
            if let bytes=try? IsolatedPythonLimits.encode(report) {
                var line=Data("CHIPMUNK_ISOLATED_DIAGNOSTIC:".utf8);line.append(bytes);line.append(10)
                try? FileHandle.standardOutput.write(contentsOf:line)
            }
            NSApplication.shared.terminate(nil)
        }
    }
}

private enum IsolatedPythonDiagnostic {
    struct Report:Codable {
        var runtime:String?
        var runtimeDigest:String?
        var baseline=false,repair=false,sandbox=false,mutation=false,outputLimit=false,cancellation=false,
            asyncRefused=false,identityRefused=false,cleanup=false,candidateWorkflow=false,guidedWorkflow=false,unappliedProposal=false,unicodeFixture=false,matrixWorkflow=false
        var passed=false
        var issue:String?
    }

    static func run() async -> Report {
        var report=Report()
        let client=IsolatedPythonClient()
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("Chipmunk-isolation-diagnostic-"+UUID().uuidString)
        let sentinel=root.appendingPathComponent("outside.txt")
        let socketFD=socket(AF_INET,SOCK_STREAM,0)
        defer {
            if socketFD>=0{close(socketFD)}
            try? FileManager.default.removeItem(at:root)
        }
        do {
            guard socketFD>=0 else{throw IsolatedPythonClient.Issue.unavailable}
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            try Data("untouched".utf8).write(to:sentinel,options:.withoutOverwriting)
            var address=sockaddr_in()
            address.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);address.sin_family=sa_family_t(AF_INET)
            address.sin_addr=in_addr(s_addr:inet_addr("127.0.0.1"));address.sin_port=0
            guard withUnsafePointer(to:&address,{ ptr in ptr.withMemoryRebound(to:sockaddr.self,capacity:1) {
                bind(socketFD,$0,socklen_t(MemoryLayout<sockaddr_in>.size))
            }})==0,listen(socketFD,1)==0 else{throw IsolatedPythonClient.Issue.unavailable}
            var bound=sockaddr_in(),len=socklen_t(MemoryLayout<sockaddr_in>.size)
            guard withUnsafeMutablePointer(to:&bound,{ptr in ptr.withMemoryRebound(to:sockaddr.self,capacity:1){
                getsockname(socketFD,$0,&len)
            }})==0 else{throw IsolatedPythonClient.Issue.unavailable}
            let port=UInt16(bigEndian:bound.sin_port)
            let status=try await client.status()
            report.runtime=status.runtime;report.runtimeDigest=status.runtimeDigest
            guard status.ready else{throw IsolatedPythonClient.Issue.unavailable}
            let pathLiteral=String(decoding:try IsolatedPythonLimits.encode(sentinel.path),as:UTF8.self)
            let tests="""
                import pathlib, resource, socket, subprocess, time, unittest
                from subject import add
                class Exact(unittest.TestCase):
                    def test_expected(self):
                        self.assertEqual(add(2,3),5)
                    def test_unselected(self):
                        self.fail("unselected test ran")
                    def test_sandbox(self):
                        p=pathlib.Path(\(pathLiteral))
                        with self.assertRaises(PermissionError):
                            p.read_bytes()
                        with self.assertRaises(PermissionError):
                            p.write_text("changed")
                        with self.assertRaises(PermissionError):
                            socket.create_connection(("127.0.0.1",\(port)),1)
                        self.assertEqual(resource.getrlimit(resource.RLIMIT_NPROC),(0,0))
                        self.assertEqual(resource.getrlimit(resource.RLIMIT_CPU),(20,25))
                        self.assertEqual(resource.getrlimit(resource.RLIMIT_FSIZE),(8*1024*1024,8*1024*1024))
                        self.assertEqual(resource.getrlimit(resource.RLIMIT_CORE),(0,0))
                        with self.assertRaises(OSError):
                            subprocess.run(["/bin/echo","blocked"],check=True)
                    def test_mutation(self):
                        pathlib.Path("subject.py").write_text("changed")
                    def test_output(self):
                        print("X"*400000)
                    def test_sleep(self):
                        time.sleep(60)
                    async def test_unawaited(self):
                        self.fail("must not be certified without executing")
                """
            func request(_ subject:String,_ method:String)->IsolatedPythonRequest {
                .init(files:[.init(path:"subject.py",content:Data(subject.utf8)),
                             .init(path:"test_subject.py",content:Data(tests.utf8))],
                      selection:.init(path:"test_subject.py",suite:"Exact",method:method))
            }
            let baseline=request("def add(a,b): return 0\n","test_expected")
            do {
                _=try await client.run(baseline,expectedRuntimeDigest:String(repeating:"0",count:64))
            } catch IsolatedPythonClient.Issue.signature {report.identityRefused=true}
            let failed=try await client.run(baseline,expectedRuntimeDigest:status.runtimeDigest)
            report.baseline=failed.verifiedNamedExecution(baseline)&&failed.exitCode==1&&failed.receipt?.testsRun==1
            let goodSubject="def add(a,b): return a+b\n"
            let fix=request(goodSubject,"test_expected")
            let fixed=try await client.run(fix,expectedRuntimeDigest:status.runtimeDigest)
            report.repair=fixed.verifiedNamedExecution(fix)&&fixed.exitCode==0 && !fixed.output.contains("unselected test ran")
            let restriction=request(goodSubject,"test_sandbox")
            let sandbox=try await client.run(restriction,expectedRuntimeDigest:status.runtimeDigest)
            let originalSentinel=try Data(contentsOf:sentinel)
            report.sandbox=sandbox.verifiedNamedExecution(restriction)&&sandbox.exitCode==0 &&
                originalSentinel==Data("untouched".utf8)
            let altered=request(goodSubject,"test_mutation")
            let changed=try await client.run(altered,expectedRuntimeDigest:status.runtimeDigest)
            report.mutation=changed.exitCode==0 && !changed.verifiedNamedExecution(altered) && changed.changedPaths==["subject.py"] && changed.cleanupConfirmed
            let loud=request(goodSubject,"test_output")
            let capped=try await client.run(loud,expectedRuntimeDigest:status.runtimeDigest)
            report.outputLimit=capped.outcome == .outputLimit && capped.cleanupConfirmed
            let slow=request(goodSubject,"test_sleep")
            let task=Task{try await client.run(slow,expectedRuntimeDigest:status.runtimeDigest)}
            try await Task.sleep(for:.seconds(1))
            let cancel=await client.cancel(slow.id)
            let stopped=try await task.value
            report.cancellation=cancel && stopped.outcome == .cancelled && stopped.cleanupConfirmed
            let unawaited=request(goodSubject,"test_unawaited")
            let rejected=try await client.run(unawaited,expectedRuntimeDigest:status.runtimeDigest)
            report.asyncRefused=rejected.exitCode==2 && !rejected.verifiedNamedExecution(unawaited)
            report.candidateWorkflow = try await ProjectSubagentQualificationDiagnostic.run(in:root,client:client,status:status)
            report.matrixWorkflow = try await ProjectSubagentQualificationMatrixDiagnostic.run(in:root,client:client,status:status)
            report.guidedWorkflow = try await CodingGuidedIsolatedDiagnostic.run(in:root,client:client,status:status)
            report.unappliedProposal = try await CodingGuidedIsolatedDiagnostic.runUnapplied(in:root,client:client,status:status)
            // Actual named observation with legitimate Unicode fixture names,
            // independently verifying the worker's bytewise component walker.
            let unicodeTest = """
                import pathlib, unittest
                class Fixture(unittest.TestCase):
                    def test_exact(self):
                        self.assertEqual(pathlib.Path("folder/\\u0301fixture.txt").read_text(), "fixture")
                """
            let unicode = IsolatedPythonRequest(files:[
                .init(path:"test_unicode.py",content:Data(unicodeTest.utf8)),
                .init(path:"folder/\u{0301}fixture.txt",content:Data("fixture".utf8))],
                selection:.init(path:"test_unicode.py",suite:"Fixture",method:"test_exact"))
            let unicodeResult=try await client.run(unicode,expectedRuntimeDigest:status.runtimeDigest)
            report.unicodeFixture=unicodeResult.verifiedNamedExecution(unicode) && unicodeResult.exitCode==0
            report.cleanup=try await client.cleanupAbandoned()
            report.passed=report.baseline&&report.repair&&report.sandbox&&report.mutation&&report.outputLimit&&report.cancellation&&report.asyncRefused&&report.identityRefused&&report.cleanup&&report.candidateWorkflow&&report.guidedWorkflow&&report.unappliedProposal&&report.unicodeFixture&&report.matrixWorkflow
        } catch {report.issue=error.localizedDescription}
        return report
    }
}
