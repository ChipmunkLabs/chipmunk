import Foundation
import Darwin

final class IsolatedCancellation: @unchecked Sendable {
    private let lock=NSLock()
    private var value=false
    func cancel() { lock.lock();value=true;lock.unlock() }
    var cancelled: Bool { lock.lock();defer{lock.unlock()};return value }
}

struct BoundedChild {
    struct Result {
        let outcome: IsolatedPythonObservation.Outcome
        let exitCode: Int32?
        let output: Data
    }

    static func run(launcher: URL, arguments: [String], cancellation: IsolatedCancellation) throws -> Result {
        guard !cancellation.cancelled else { return Result(outcome:.cancelled,exitCode:nil,output:Data()) }
        var pipeFD: [Int32]=[-1,-1]
        guard pipe(&pipeFD)==0 else { throw WorkerFailure.io }
        defer { for entry in pipeFD where entry>=0 { close(entry) } }
        for i in pipeFD.indices where pipeFD[i]<3 {
            let duplicate=fcntl(pipeFD[i],F_DUPFD_CLOEXEC,3)
            close(pipeFD[i]);pipeFD[i]=duplicate
            guard duplicate>=3 else { throw WorkerFailure.io }
        }
        let inFD=open("/dev/null",O_RDONLY | O_CLOEXEC)
        guard inFD>=0 else { throw WorkerFailure.io };defer{close(inFD)}
        guard fcntl(pipeFD[0],F_SETFD,FD_CLOEXEC)==0,
              fcntl(pipeFD[1],F_SETFD,FD_CLOEXEC)==0,
              fcntl(pipeFD[0],F_SETFL,O_NONBLOCK)==0 else { throw WorkerFailure.io }
        var actions: posix_spawn_file_actions_t?
        var attrs: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions)==0 else { throw WorkerFailure.io }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attrs)==0 else { throw WorkerFailure.io }
        defer { posix_spawnattr_destroy(&attrs) }
        guard posix_spawn_file_actions_adddup2(&actions,inFD,STDIN_FILENO)==0,
              posix_spawn_file_actions_adddup2(&actions,pipeFD[1],STDOUT_FILENO)==0,
              posix_spawn_file_actions_adddup2(&actions,pipeFD[1],STDERR_FILENO)==0,
              posix_spawn_file_actions_addclose(&actions,pipeFD[0])==0,
              posix_spawnattr_setpgroup(&attrs,0)==0,
              posix_spawnattr_setflags(&attrs,Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))==0 else { throw WorkerFailure.io }
        let argvValues: [String] = [launcher.path]+arguments
        let envValues: [String] = ["PATH=/usr/bin:/bin","LANG=en_US.UTF-8"]
        var argv = argvValues.map { $0.withCString { strdup($0) } } + [nil]
        var envp = envValues.map { $0.withCString { strdup($0) } } + [nil]
        defer { argv.forEach{free($0)};envp.forEach{free($0)} }
        guard argv.dropLast().allSatisfy({$0 != nil}),envp.dropLast().allSatisfy({$0 != nil}) else { throw WorkerFailure.io }
        var child: pid_t=0
        let status=posix_spawn(&child,launcher.path,&actions,&attrs,&argv,&envp)
        guard status==0,child>1 else { throw WorkerFailure.io }
        // We own this exact unreaped child and its new group.
        var reaped=false, waitStatus:Int32=0
        defer {
            if !reaped {
                _=kill(-child,SIGKILL);_ = kill(child,SIGKILL)
                while waitpid(child,&waitStatus,0)<0 && errno==EINTR {}
            }
        }
        close(pipeFD[1]);pipeFD[1] = -1
        let deadline=ContinuousClock.now + .seconds(IsolatedPythonLimits.maximumSeconds)
        var output=Data(), outcome=IsolatedPythonObservation.Outcome.exited
        var eof=false, buffer=[UInt8](repeating:0,count:8192)
        while !reaped || !eof {
            if !reaped {
                if cancellation.cancelled { outcome = .cancelled;break }
                if ContinuousClock.now>=deadline { outcome = .timeout;break }
            }
            let count=Darwin.read(pipeFD[0],&buffer,buffer.count)
            if count>0 {
                let room=IsolatedPythonLimits.maximumOutputBytes-output.count
                if count>room {
                    if room>0 { output.append(contentsOf:buffer.prefix(room)) }
                    outcome = .outputLimit;break
                }
                output.append(contentsOf:buffer.prefix(count))
            } else if count==0 { eof=true }
            else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { throw WorkerFailure.io }
            if !reaped {
                let waited=waitpid(child,&waitStatus,WNOHANG)
                if waited==child { reaped=true }
                else if waited<0 && errno != EINTR { throw WorkerFailure.io }
            }
            // After the child is reaped there are no authorized descendants
            // (launcher hard RLIMIT_NPROC=0). Never wait indefinitely on a pipe.
            if reaped && !eof && count<=0 { break }
            if !reaped && count<=0 {
                if eof { usleep(10_000) }
                else {
                    var poller=pollfd(fd:pipeFD[0],events:Int16(POLLIN|POLLHUP),revents:0)
                    _=poll(&poller,1,25)
                }
            }
        }
        if outcome != .exited {
            if !reaped { _=kill(-child,SIGKILL);_ = kill(child,SIGKILL);while waitpid(child,&waitStatus,0)<0 && errno==EINTR {};reaped=true }
            return Result(outcome:outcome,exitCode:nil,output:output)
        }
        guard reaped else { throw WorkerFailure.io }
        // Darwin wait status: low seven bits are the terminating signal;
        // high eight bits are the normal exit status.
        let signal=waitStatus&0x7f
        if signal==SIGXCPU || signal==SIGXFSZ {return Result(outcome:.resourceLimit,exitCode:nil,output:output)}
        let code=signal==0 ? (waitStatus>>8)&0xff : 128+signal
        return Result(outcome:.exited,exitCode:code,output:output)
    }
}
