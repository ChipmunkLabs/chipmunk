import Foundation
import Darwin

struct ProjectProblem: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

/// Only built-in argument lists reach Process. No interactive stdin, inherited
/// API keys, shell command parsing, or ambient Git environment.
struct ProjectProcess: Sendable {
    struct Result: Sendable {
        let data: Data
        let status: Int32
        /// Nil for ordinary manually entered checks. False retains the real
        /// exit while refusing evidence of the reviewed declaration version.
        let reviewedSourceUnchanged: Bool?
        /// Exact matching cases from a fresh pinned Maven Surefire report.
        /// No report text or arbitrary path is retained.
        let reviewedMavenNamedCount: Int?
        init(data: Data, status: Int32, reviewedSourceUnchanged: Bool? = nil, reviewedMavenNamedCount: Int? = nil) {
            self.data = data; self.status = status; self.reviewedSourceUnchanged = reviewedSourceUnchanged
            self.reviewedMavenNamedCount = reviewedMavenNamedCount
        }
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    let executable: String
    let arguments: [String]
    let directory: URL
    var git = false
    var timeout: TimeInterval = 120
    var byteLimit = 256 * 1024
    var reviewedWrapper: ProjectFile? = nil
    var projectScope: ProjectFolderScope? = nil
    var javaHome: String? = nil
    var gitMetadataIdentity: ProjectGitMetadataIdentity? = nil
    var offlineGo = false
    // Optional precise owner-reviewed test declaration, never a model path.
    var reviewedCheckSource: ProjectFile? = nil
    var reviewedCheckName: String? = nil
    private func displayed(_ text: String) -> String {
        text.isEmpty || text.contains(where: { !$0.isASCII || !($0.isLetter || $0.isNumber || "/._-=:+".contains($0)) })
            ? "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" : text
    }
    var commandLine: String {
        if let source=reviewedCheckSource,let name=reviewedCheckName,
           let summary=CatalogPythonIdentity.display(arguments:arguments,source:source,name:name) {
            return displayed(executable) + " " + summary
        }
        let command = ([executable] + arguments).map(displayed).joined(separator: " ")
        let prepared = javaHome.map { "JAVA_HOME=" + displayed($0) + " " + command } ?? command
        return offlineGo ? "GOENV=off GONOPROXY=none GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local " + prepared : prepared
    }

    /// Supported standard wrapper launchers are shell scripts. Feed the
    /// exact reviewed bytes as a separate -c argument, with the original
    /// wrapper path as $0 and fixed test args following it. Do not parse a
    /// model-generated command or execute a mutable wrapper pathname.
    static func wrapperInterpreter(_ file: ProjectFile) -> String? {
        guard file.byteCount <= 64 * 1024, let first = file.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first else { return nil }
        switch first {
        case "#!/bin/sh", "#!/usr/bin/env sh": return "/bin/sh"
        case "#!/bin/bash", "#!/usr/bin/env bash": return "/bin/bash"
        default: return nil
        }
    }

    func sameWrapper(as other: Self) -> Bool {
        switch (reviewedWrapper, other.reviewedWrapper) {
        case (nil, nil): return true
        case let (left?, right?): return left.sameVersion(as: right)
        default: return false
        }
    }

    func run(progress: @escaping @Sendable (Data) -> Void = { _ in }) async throws -> Result {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0, byteLimit > 0,
              executable.hasPrefix("/"), !([executable, directory.path] + arguments).contains(where: { $0.utf8.contains(0) })
        else { throw ProjectProblem("Invalid command configuration.") }

        var actualExecutable = executable
        var actualArguments = arguments
        var rootFD: Int32 = -1
        defer { if rootFD >= 0 { close(rootFD) } }
        if let scope = projectScope {
            guard scope.url == directory else { throw ProjectProblem("Invalid project folder review.") }
            rootFD = try scope.openRoot()
            if rootFD < 3 {
                let duplicate = fcntl(rootFD, F_DUPFD_CLOEXEC, 3)
                close(rootFD); rootFD = duplicate
                guard rootFD >= 0 else { throw ProjectProblem("Couldn’t retain the project folder.") }
            }
        }
        var metadataFD: Int32 = -1
        defer { if metadataFD >= 0 { close(metadataFD) } }
        if let identity = gitMetadataIdentity {
            guard git, executable == "/usr/bin/git", rootFD >= 0, reviewedWrapper == nil,
                  arguments.contains("--git-dir=.") else {
                throw ProjectProblem("Invalid pinned Git metadata command.")
            }
            metadataFD = try identity.open(in: rootFD)
            if metadataFD < 3 {
                let duplicate = fcntl(metadataFD, F_DUPFD_CLOEXEC, 3)
                close(metadataFD); metadataFD = duplicate
                guard metadataFD >= 0 else { throw ProjectProblem("Could not retain Git metadata.") }
            }
        }
        if let wrapper = reviewedWrapper {
            guard let scope = projectScope,
                  let current = try? scope.read(wrapper.id), current.sameVersion(as: wrapper),
                  scope.url.appendingPathComponent(wrapper.id).path == executable,
                  let interpreter = Self.wrapperInterpreter(wrapper) else {
                throw ProjectProblem("The project wrapper changed or has an unsupported interpreter. Review the check again.")
            }
            actualExecutable = interpreter
            actualArguments = ["-c", wrapper.text, "./" + wrapper.id] + arguments
        }
        if let javaHome {
            guard javaHome.hasPrefix("/"), !javaHome.utf8.contains(0),
                  FileManager.default.isExecutableFile(atPath: javaHome + "/bin/java"),
                  FileManager.default.isExecutableFile(atPath: javaHome + "/bin/javac") else {
                throw ProjectProblem("The selected Java installation is no longer available.")
            }
        }

        // Spawn atomically into a unique process group. A later setpgid
        // would race exec and a fast-exiting parent.
        var child: pid_t = 0
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { throw ProjectProblem("Couldn’t open command output.") }
        defer {
            for fd in descriptors where fd >= 0 { close(fd) }
        }
        // Never assume the parent's standard descriptors are open.
        for index in descriptors.indices where descriptors[index] < 3 {
            let fd = fcntl(descriptors[index], F_DUPFD_CLOEXEC, 3)
            guard fd >= 0 else { throw ProjectProblem("Couldn’t open command output.") }
            close(descriptors[index])
            descriptors[index] = fd
        }
        let readFD = descriptors[0], writeFD = descriptors[1]
        guard fcntl(readFD, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(writeFD, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else { throw ProjectProblem("Couldn’t read command output.") }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ProjectProblem("Couldn’t prepare the command.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw ProjectProblem("Couldn’t prepare the command.") }
        defer { posix_spawnattr_destroy(&attributes) }

        // Only the fixed argv from the supported check/read adapter reaches
        // this runner. No shell interpolation, stdin or inherited secret
        // environment/extra descriptors. The project itself is executable
        // code and retains normal user permissions; this is not a sandbox.
        var environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "TERM": "dumb",
            "TMPDIR": FileManager.default.temporaryDirectory.path, "NO_COLOR": "1",
            "GIT_TERMINAL_PROMPT": "0"
        ]
        if let javaHome { environment["JAVA_HOME"] = javaHome }
        if offlineGo {
            environment["GOENV"] = "off"; environment["GONOPROXY"] = "none"
            environment["GOPROXY"] = "off"; environment["GOSUMDB"] = "off"; environment["GOTOOLCHAIN"] = "local"
        }
        if executable.hasSuffix("/dotnet") {
            environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"; environment["DOTNET_NOLOGO"] = "1"
            environment["DOTNET_GENERATE_ASPNET_CERTIFICATE"] = "false"
        }
        if executable.hasSuffix("/python3") {
            environment["PYTHONDONTWRITEBYTECODE"] = "1"
            environment["PYTHONPYCACHEPREFIX"] = FileManager.default.temporaryDirectory
                .appendingPathComponent("chipmunk-\(UUID().uuidString)").path
        }
        if git {
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            environment["GIT_NO_LAZY_FETCH"] = "1"
            environment["GIT_OPTIONAL_LOCKS"] = "0"
            environment["GIT_ALLOW_PROTOCOL"] = ""
            environment["GIT_NO_REPLACE_OBJECTS"] = "1"
            environment["PATH"] = "/usr/bin:/bin"
        }
        var mask = sigset_t()
        sigemptyset(&mask)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGQUIT] { sigaddset(&defaults, signal) }
        let flags = Int16(bitPattern: UInt16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                           POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        let workingFD = metadataFD >= 0 ? metadataFD : rootFD
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              (workingFD >= 0 ? posix_spawn_file_actions_addfchdir_np(&actions, workingFD)
                           : posix_spawn_file_actions_addchdir_np(&actions, directory.path)) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO) == 0,
              (git ? posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
                   : posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO)) == 0,
              posix_spawn_file_actions_addclose(&actions, readFD) == 0,
              posix_spawn_file_actions_addclose(&actions, writeFD) == 0 else {
            throw ProjectProblem("Couldn’t prepare the command.")
        }
        try Task.checkCancellation()
        var argv = ([actualExecutable] + actualArguments).map { strdup($0) }
        var envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") }
        defer { argv.compactMap { $0 }.forEach { free($0) }; envp.compactMap { $0 }.forEach { free($0) } }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else { throw ProjectProblem("Couldn’t prepare the command.") }
        argv.append(nil); envp.append(nil)
        if let source = reviewedCheckSource {
            guard !git, reviewedCheckName != nil, let scope = projectScope,
                  scope.url == directory, try scope.read(source.id).sameVersion(as: source) else {
                throw ProjectProblem("The reviewed test declaration changed. Discover and review the check again before running it.")
            }
        } else if reviewedCheckName != nil { throw ProjectProblem("The reviewed test source is missing.") }
        let reviewedReport = reviewedMavenReport
        let reportBefore: CatalogMavenReportPlan.Before? = if let reviewedReport, let scope = projectScope {
            reviewedReport.before(in: scope)
        } else { nil }
        guard posix_spawn(&child, actualExecutable, &actions, &attributes, &argv, &envp) == 0, child > 1 else {
            throw ProjectProblem("Couldn’t run \(executable). Check the tool installation and folder.")
        }
        close(writeFD)
        descriptors[1] = -1
        // WNOWAIT leaves the leader waitable, so its PID remains reserved.
        // This protects negative-PID signals against PID/group reuse even
        // if the leader exits before its descendants. A detached child that
        // deliberately changes groups cannot safely be killed by this runner.
        var ownChild = true
        defer {
            if ownChild { Self.stopAndReap(child) }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var output = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        var nextUpdate: TimeInterval = 0
        var leaderExit: (code: Int32, status: Int32)?
        var drainDeadline: TimeInterval?
        var eof = false
        while true {
            try Task.checkCancellation()
            let now = ProcessInfo.processInfo.systemUptime
            if now >= deadline { throw ProjectProblem("Command timed out; output may be incomplete.") }
            if leaderExit == nil {
                var info = siginfo_t()
                if waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) == 0 {
                    if info.si_pid == child {
                        leaderExit = (info.si_code, info.si_status)
                        drainDeadline = min(deadline, now + 0.5)
                    }
                } else if errno == ECHILD {
                    // An external reaper removed our PID anchor. Do not
                    // signal a group that might now belong to somebody else.
                    ownChild = false
                    throw ProjectProblem("Couldn’t verify command completion.")
                } else if errno != EINTR {
                    throw ProjectProblem("Couldn’t verify command completion.")
                }
            }
            if !eof {
                let n = Darwin.read(readFD, &buffer, buffer.count)
                if n > 0 {
                    guard n <= byteLimit - output.count else { throw ProjectProblem("Command stopped at the output limit; output is incomplete.") }
                    output.append(contentsOf: buffer.prefix(n))
                    if !git && now > nextUpdate { progress(output); nextUpdate = now + 0.1 }
                } else if n == 0 { eof = true }
                else if errno != EAGAIN && errno != EINTR { throw ProjectProblem("Unable to read the tool’s output.") }
            }
            if let leaderExit, eof {
                guard leaderExit.code == CLD_EXITED else {
                    throw ProjectProblem("Command terminated by signal \(leaderExit.status).")
                }
                try Task.checkCancellation()
                if !git { progress(output) }
                let sourceUnchanged = reviewedCheckSource.map { source in
                    guard let scope = projectScope, let after = try? scope.read(source.id) else { return false }
                    return after.sameVersion(as: source)
                }
                let reportCount: Int? = if sourceUnchanged == true, let reviewedReport, let reportBefore, let scope = projectScope {
                    reviewedReport.freshNamedCount(after: reportBefore, in: scope, actualExit: leaderExit.status)
                } else { nil }
                return Result(data: output, status: leaderExit.status, reviewedSourceUnchanged: sourceUnchanged, reviewedMavenNamedCount: reportCount)
            }
            if let drainDeadline, now >= drainDeadline {
                throw ProjectProblem("The command exited but subprocess output did not close. Remaining processes stopped where possible; output is incomplete.")
            }
            // Poll the child between reads too, so sustained output cannot
            // prevent observing leader exit or enforcing the deadline.
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func stopAndReap(_ child: pid_t) {
        // Check the PID anchor immediately before cleanup too. If another
        // reaper intervened, the identifier is unsafe and we do not signal.
        var info = siginfo_t()
        var status: Int32 = 0
        var valid: Int32
        repeat { valid = waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) }
        while valid == -1 && errno == EINTR
        guard valid == 0 else { return }
        // The group is ours by POSIX_SPAWN_SETPGROUP. Also target the leader
        // in case it moved; never target our own process group.
        if child > 1 && child != getpgrp() { _ = kill(-child, SIGKILL) }
        if child > 1 { _ = kill(child, SIGKILL) }

        var waited: pid_t
        repeat { waited = waitpid(child, &status, WNOHANG) }
        while waited == -1 && errno == EINTR
        if waited == 0 {
            // Do not block the UI indefinitely on a process stuck in a
            // kernel wait. Its group was signalled; finish reaping off-task.
            DispatchQueue.global(qos: .utility).async {
                var final: Int32 = 0
                while waitpid(child, &final, 0) == -1 && errno == EINTR {}
            }
        }
    }
}
