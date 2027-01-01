import Foundation
import Security
#if canImport(ChipmunkCore)
import ChipmunkCore
#endif

/// Explicit local isolated check route. This is never selected automatically
/// and never substitutes the trusted normal-permissions project runner.
actor IsolatedPythonClient {
    enum Issue: LocalizedError, Sendable {
        case unavailable, signature, busy, invalid, timeout, interrupted
        var errorDescription: String? {
            switch self {
            case .unavailable: "This build does not include a verified isolated Python worker. Ordinary trusted checks are a separate option."
            case .signature: "The packaged isolated Python worker signature or runtime identity could not be verified."
            case .busy: "An isolated Python check is already active."
            case .invalid: "The selected isolated fixture or exact worker receipt was invalid."
            case .timeout: "The isolated worker did not return a confirmed receipt in time. The connection was closed; the check was not retried."
            case .interrupted: "The isolated worker connection ended without a confirmed receipt. No retry or fallback was performed."
            }
        }
    }

    private final class Link: @unchecked Sendable {
        let connection: NSXPCConnection
        let generation=UUID()
        let runtimeDigest: String
        init(connection:NSXPCConnection,runtimeDigest:String){self.connection=connection;self.runtimeDigest=runtimeDigest}
    }
    private final class DataReply: @unchecked Sendable {
        private let lock=NSLock()
        private var continuation:CheckedContinuation<Data,Error>?
        init(_ continuation:CheckedContinuation<Data,Error>){self.continuation=continuation}
        @discardableResult func finish(_ result:Result<Data,Error>)->Bool {
            lock.lock();let value=continuation;continuation=nil;lock.unlock()
            guard let value else{return false};value.resume(with:result);return true
        }
    }

    private final class Activity: @unchecked Sendable {
        private let lock=NSLock()
        private var active=false
        func set(_ value:Bool){lock.lock();active=value;lock.unlock()}
        var busy:Bool{lock.lock();defer{lock.unlock()};return active}
    }
    private nonisolated let activity=Activity()
    nonisolated var isBusy:Bool {activity.busy}

    private let application: URL
    private var link: Link?
    private var activeID: UUID?
    private var dispatched=false
    private var cancelRequested=false

    init(application: URL = Bundle.main.bundleURL) { self.application=application }

    nonisolated var included: Bool {
        let service=application.appendingPathComponent("Contents/XPCServices/ChipmunkIsolatedPython.xpc")
        return FileManager.default.fileExists(atPath:service.path)
    }

    private func connect() throws -> Link {
        if let link {return link}
        guard application.pathExtension=="app",included else{throw Issue.unavailable}
        let service=application.appendingPathComponent("Contents/XPCServices/ChipmunkIsolatedPython.xpc")
        let manifestURL=service.appendingPathComponent("Contents/Resources/IsolatedRuntimeManifest.json")
        guard let manifest=try? Data(contentsOf:manifestURL),manifest.count<=512*1024,
              let requirement=Self.exactRequirement(service) else{throw Issue.signature}
        let connection=NSXPCConnection(serviceName:IsolatedPythonLimits.serviceID)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface=NSXPCInterface(with:ChipmunkIsolatedPythonXPC.self)
        let new=Link(connection:connection,runtimeDigest:IsolatedPythonLimits.digest(manifest))
        connection.invalidationHandler={ [weak self,generation=new.generation] in
            Task{await self?.lost(generation)}
        }
        connection.interruptionHandler={ [weak self,generation=new.generation] in
            Task{await self?.lost(generation)}
        }
        link=new;connection.resume();return new
    }

    private func lost(_ generation:UUID) {
        guard link?.generation==generation else{return}
        link?.connection.invalidate();link=nil
    }

    private static func exactRequirement(_ url: URL)->String? {
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL,SecCSFlags(),&code)==errSecSuccess,let code,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),nil)==errSecSuccess else{return nil}
        var info:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let fields=info as? [String:Any],let hash=fields[kSecCodeInfoUnique as String] as? Data,
              hash.count==20 || hash.count==32,
              let entitlements=fields[kSecCodeInfoEntitlementsDict as String] as? [String:Any],
              entitlements["com.apple.security.app-sandbox"] as? Bool==true else{return nil}
        let allowed:Set<String>=["com.apple.security.app-sandbox","com.apple.developer.team-identifier","com.apple.application-identifier"]
        guard Set(entitlements.keys).isSubset(of:allowed) else{return nil}
        return "cdhash H\""+hash.map{String(format:"%02x",$0)}.joined()+"\""
    }

    private func ask(_ link:Link,timeout:TimeInterval,
                     send: (ChipmunkIsolatedPythonXPC,@escaping(Data)->Void)->Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let reply=DataReply(continuation)
            guard let proxy=link.connection.remoteObjectProxyWithErrorHandler({ _ in
                reply.finish(.failure(Issue.interrupted))
            }) as? ChipmunkIsolatedPythonXPC else {
                reply.finish(.failure(Issue.interrupted));return
            }
            DispatchQueue.global().asyncAfter(deadline:.now()+timeout) {
                if reply.finish(.failure(Issue.timeout)) { link.connection.invalidate() }
            }
            send(proxy){ bytes in reply.finish(.success(bytes)) }
        }
    }

    func status() async throws -> IsolatedPythonStatus {
        let connection=try connect()
        let raw=try await ask(connection,timeout:15){ remote,reply in remote.status(withReply:reply) }
        guard raw.count<=16*1024,let status=try? JSONDecoder().decode(IsolatedPythonStatus.self,from:raw),
              try IsolatedPythonLimits.encode(status)==raw,status.version==IsolatedPythonLimits.version,
              status.runtime==IsolatedPythonLimits.runtimeVersion else{throw Issue.invalid}
        if status.ready && status.runtimeDigest != connection.runtimeDigest {throw Issue.signature}
        return status
    }

    func run(_ request:IsolatedPythonRequest, expectedRuntimeDigest:String? = nil) async throws -> IsolatedPythonObservation {
        guard request.valid else{throw Issue.invalid}
        guard activeID==nil else{throw Issue.busy}
        activeID=request.id;dispatched=false;cancelRequested=false;activity.set(true)
        defer{if activeID==request.id{activeID=nil;dispatched=false;cancelRequested=false;activity.set(false)}}
        let connection=try connect()
        let readiness=try await status()
        guard readiness.ready,readiness.runtimeDigest==connection.runtimeDigest else{throw Issue.unavailable}
        guard expectedRuntimeDigest==nil || expectedRuntimeDigest==readiness.runtimeDigest else{throw Issue.signature}
        guard !cancelRequested,!Task.isCancelled,activeID==request.id,link?.generation==connection.generation else{throw CancellationError()}
        let data=try IsolatedPythonLimits.encode(request)
        guard data.count<=IsolatedPythonLimits.maximumWireBytes else{throw Issue.invalid}
        dispatched=true
        let raw=try await withTaskCancellationHandler(operation:{
            try await ask(connection,timeout:45){ remote,reply in remote.run(data,withReply:reply) }
        },onCancel:{ [weak self] in Task{_ = await self?.cancel(request.id)} })
        guard raw.count<=IsolatedPythonLimits.maximumResponseBytes,
              let result=try? JSONDecoder().decode(IsolatedPythonObservation.self,from:raw),
              try IsolatedPythonLimits.encode(result)==raw,
              result.id==request.id,result.version==IsolatedPythonLimits.version,
              result.runtime==readiness.runtime,result.runtimeDigest==readiness.runtimeDigest,
              result.output.utf8.count<=IsolatedPythonLimits.maximumOutputBytes,
              Set(result.changedPaths).count==result.changedPaths.count,
              Set(result.changedPaths).isSubset(of:Set(request.files.map(\.path))),
              result.receipt.map({$0.matches(request)}) ?? true else{throw Issue.invalid}
        // A cancellation that reached the exact worker can return a truthful
        // cancelled receipt. Never promote it to a pass if task was cancelled.
        if cancelRequested && result.outcome == .exited { throw CancellationError() }
        return result
    }

    /// Only disposable worker-owned copies, never original source files.
    func cleanupAbandoned() async throws -> Bool {
        guard activeID==nil else{throw Issue.busy}
        let link=try connect()
        let data=try await ask(link,timeout:15){remote,reply in remote.cleanupAbandoned{success in reply(Data([success ? 1:0]))}}
        return data==Data([1])
    }

    @discardableResult
    func cancel(_ id:UUID) async -> Bool {
        guard activeID==id else{return false}
        cancelRequested=true
        guard dispatched else{return true}
        guard let link else{return false}
        do {
            let data=try await ask(link,timeout:8){ remote,reply in remote.cancel(id.uuidString){ accepted in reply(Data([accepted ? 1:0])) } }
            return data==Data([1])
        } catch{return false}
    }
}
