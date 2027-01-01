import Foundation
import Darwin

private final class ReplyBox: @unchecked Sendable {
    let send: (Data) -> Void
    init(_ send: @escaping (Data)->Void){self.send=send}
}
private final class WorkerCoordinator: @unchecked Sendable {
    private let lock=NSLock()
    private var active: (owner:UUID,request:UUID,cancel:IsolatedCancellation)?
    private var cleanupFailed = !IsolatedJobFolder.cleanupAbandoned()

    func status() -> IsolatedPythonStatus {
        do {
            let runtime=try WorkerRuntime.inspect()
            lock.lock();let blocked=cleanupFailed;lock.unlock()
            return .init(version:IsolatedPythonLimits.version,runtime:IsolatedPythonLimits.runtimeVersion,
                runtimeDigest:runtime.digest,ready:!blocked,
                issue:blocked ? "A previous worker-owned disposable fixture could not be cleaned up. Retry isolated scratch cleanup before running another check.":nil)
        } catch {
            return .init(version:IsolatedPythonLimits.version,runtime:IsolatedPythonLimits.runtimeVersion,
                runtimeDigest:"",ready:false,issue:"The packaged restricted Python runtime could not be verified.")
        }
    }

    func start(_ data:Data, owner:UUID, reply:ReplyBox) {
        guard let request=try? IsolatedPythonLimits.decodeRequest(data) else {
            finish(.init(id:UUID(),runtime:IsolatedPythonLimits.runtimeVersion,runtimeDigest:"",outcome:.rejected,
                exitCode:nil,output:"",changedPaths:[],receipt:nil,cleanupConfirmed:true,issue:"Invalid bounded fixture request."),reply)
            return
        }
        lock.lock()
        guard active==nil,!cleanupFailed else {
            lock.unlock()
            finish(.init(id:request.id,runtime:IsolatedPythonLimits.runtimeVersion,runtimeDigest:"",outcome:.rejected,
                exitCode:nil,output:"",changedPaths:[],receipt:nil,cleanupConfirmed:true,issue:"Worker busy or previous cleanup uncertain; no test started."),reply)
            return
        }
        let cancellation=IsolatedCancellation()
        active=(owner,request.id,cancellation);lock.unlock()
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            let value=execute(request,cancellation:cancellation)
            lock.lock();active=nil;if !value.cleanupConfirmed {cleanupFailed=true};lock.unlock()
            finish(value,reply)
        }
    }

    func cleanupAbandoned()->Bool {
        lock.lock();defer{lock.unlock()}
        guard active==nil else{return false}
        cleanupFailed = !IsolatedJobFolder.cleanupAbandoned()
        return !cleanupFailed
    }

    func cancel(owner:UUID,id:UUID?=nil)->Bool {
        lock.lock();defer{lock.unlock()}
        guard let active,active.owner==owner,id==nil || active.request==id else{return false}
        active.cancel.cancel();return true
    }

    private func finish(_ value:IsolatedPythonObservation,_ reply:ReplyBox) {
        guard let data=try? IsolatedPythonLimits.encode(value),data.count<=IsolatedPythonLimits.maximumResponseBytes else {
            reply.send(Data());return
        }
        reply.send(data)
    }

    private func execute(_ request:IsolatedPythonRequest,cancellation:IsolatedCancellation)->IsolatedPythonObservation {
        var digest="", outcome=IsolatedPythonObservation.Outcome.launchFailed, code:Int32?, output="",
            changed:[String]=[], receipt:IsolatedPythonTestReceipt?, issue:String?, folder:IsolatedJobFolder?
        var cleaned=true
        do {
            if cancellation.cancelled { outcome = .cancelled;throw WorkerFailure.invalid }
            let runtime=try WorkerRuntime.inspect();digest=runtime.digest
            let job=try IsolatedJobFolder(id:request.id);folder=job
            for file in request.files { if cancellation.cancelled {outcome = .cancelled;throw WorkerFailure.invalid};try job.write(file) }
            guard job.stillReachable(), let expected=request.sourceDigest,
                  try IsolatedPythonLimits.digest(job.read(request.selection.path))==expected else {throw WorkerFailure.changed}
            let run=try BoundedChild.run(launcher:runtime.launcher,arguments:[
                runtime.python.path,runtime.harness.path,job.url.path,request.selection.path,
                request.selection.suite,request.selection.method,request.id.uuidString.lowercased(),expected
            ],cancellation:cancellation)
            outcome=run.outcome;code=run.exitCode
            let raw=String(decoding:run.output,as:UTF8.self)
            let prefix="CHIPMUNK_NAMED_UNITTEST_RECEIPT:"
            let lines=raw.split(separator:"\n",omittingEmptySubsequences:false)
            let matches=lines.filter{$0.hasPrefix(prefix)}
            if outcome == .exited,matches.count==1,
               let parsed=try? JSONDecoder().decode(IsolatedPythonTestReceipt.self,from:Data(matches[0].dropFirst(prefix.count).utf8)),
               parsed.matches(request),parsed.executedOne,parsed.passed ? code==0 : code==1 {
                receipt=parsed
            }
            // Output is untrusted test text. Replace the worker's temporary
            // absolute path; no original host project path was ever supplied.
            output=lines.filter{!$0.hasPrefix(prefix)}.joined(separator:"\n").replacingOccurrences(of:job.url.path,with:"<isolated fixture>")
            if output.utf8.count>IsolatedPythonLimits.maximumOutputBytes {
                output=String(decoding:output.utf8.prefix(IsolatedPythonLimits.maximumOutputBytes),as:UTF8.self)
                while output.utf8.count>IsolatedPythonLimits.maximumOutputBytes {output.removeLast()}
                outcome = .outputLimit;receipt=nil
            }
        } catch {
            if outcome != .cancelled { outcome = .launchFailed;issue="The bounded isolated fixture could not be prepared or launched." }
        }
        if let folder {
            for file in request.files {
                if (try? folder.read(file.path)) != file.content {changed.append(file.path)}
            }
            if !folder.stillReachable() {changed=request.files.map(\.path)}
            cleaned=folder.cleanup()
            if !cleaned {outcome = .cleanupUncertain;issue="The worker could not confirm cleanup of its disposable fixture."}
        }
        return .init(id:request.id,runtime:IsolatedPythonLimits.runtimeVersion,runtimeDigest:digest,outcome:outcome,
                     exitCode:code,output:output,changedPaths:changed,receipt:receipt,cleanupConfirmed:cleaned,issue:issue)
    }
}

private final class ConnectionObject:NSObject,ChipmunkIsolatedPythonXPC {
    let owner=UUID()
    let coordinator:WorkerCoordinator
    init(_ coordinator:WorkerCoordinator){self.coordinator=coordinator}
    func status(withReply:@escaping(Data)->Void) {
        withReply((try? IsolatedPythonLimits.encode(coordinator.status())) ?? Data())
    }
    func run(_ request:Data,withReply:@escaping(Data)->Void) {coordinator.start(request,owner:owner,reply:ReplyBox(withReply))}
    func cleanupAbandoned(withReply:@escaping(Bool)->Void){withReply(coordinator.cleanupAbandoned())}
    func cancel(_ id:String,withReply:@escaping(Bool)->Void) {
        guard let job=UUID(uuidString:id) else {withReply(false);return}
        withReply(coordinator.cancel(owner:owner,id:job))
    }
}

private final class WorkerListener:NSObject,NSXPCListenerDelegate {
    let coordinator=WorkerCoordinator()
    func listener(_ listener:NSXPCListener,shouldAcceptNewConnection connection:NSXPCConnection)->Bool {
        let parent=Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard parent.pathExtension=="app",ExactCodeSigning.isRestrictedWorker(),
              connection.effectiveUserIdentifier==geteuid(),
              let parentID=Bundle.main.object(forInfoDictionaryKey:"ChipmunkParentBundleIdentifier") as? String,
              let parentExecutable=Bundle.main.object(forInfoDictionaryKey:"ChipmunkParentExecutable") as? String,
              parentID.utf8.count<=120, parentID.utf8.allSatisfy({ (65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||$0==46||$0==45 }),
              IsolatedPythonLimits.validIdentifier(parentExecutable) else {return false}
        let expected=parent.appendingPathComponent("Contents/MacOS").appendingPathComponent(parentExecutable).path
        var raw=[CChar](repeating:0,count:4096)
        let length=proc_pidpath(connection.processIdentifier,&raw,UInt32(raw.count))
        let pathBytes=raw.prefix(while:{$0 != 0}).map{UInt8(bitPattern:$0)}
        let actual=length>0 ? String(decoding:pathBytes,as:UTF8.self):""
        guard actual.utf8.elementsEqual(pathBytes) else{return false}
        guard length>0,actual.utf8.elementsEqual(expected.utf8) else {return false}
        // App-owned launchd namespace + kernel-verified same user and app
        // executable path; XPC additionally verifies the signed identifier.
        // Ad-hoc signatures have no Team ID. Host independently pins exact
        // bundled worker code hash.
        connection.setCodeSigningRequirement("identifier \""+parentID+"\"")
        let object=ConnectionObject(coordinator)
        connection.exportedInterface=NSXPCInterface(with:ChipmunkIsolatedPythonXPC.self);connection.exportedObject=object
        connection.invalidationHandler={ [coordinator,owner=object.owner] in _=coordinator.cancel(owner:owner) }
        connection.interruptionHandler={ [coordinator,owner=object.owner] in _=coordinator.cancel(owner:owner) }
        connection.resume();return true
    }
}
@main struct IsolatedPythonWorkerMain {
    static func main() {
        let delegate=WorkerListener(),listener=NSXPCListener.service()
        listener.delegate=delegate;listener.resume()
        withExtendedLifetime(delegate){}
    }
}
