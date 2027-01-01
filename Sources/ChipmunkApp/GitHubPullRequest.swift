import Foundation
import Darwin

/// Accept a GitHub.com pull request, never a general URL or command line.
/// Build the API path from validated components rather than forwarding input.
struct GitHubPullRequest: Equatable, Sendable {
    let repository: String
    let number: Int

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: String
        if let url = URLComponents(string: trimmed), url.scheme?.lowercased() == "https",
           url.host?.lowercased() == "github.com", url.port == nil, url.user == nil, url.password == nil,
           !trimmed.contains("\\"), !trimmed.contains("%"), !trimmed.contains(where: \.isWhitespace) {
            var parts = url.path.split(separator: "/", omittingEmptySubsequences: false)
            if parts.last == "" { parts.removeLast() }
            guard (5...6).contains(parts.count), parts.first == "", parts[3] == "pull",
                  parts.count == 5 || ["files", "commits", "checks", "changes"].contains(parts[5]) else {
                return nil
            }
            source = "\(parts[1])/\(parts[2])#\(parts[4])"
        } else {
            source = trimmed
        }
        let fields = source.split(separator: "#", omittingEmptySubsequences: false)
        guard fields.count == 2, fields[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(fields[1]), number > 0 else { return nil }
        let parts = fields[0].split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...39).contains(parts[0].count), (1...100).contains(parts[1].count),
              parts[0].first != "-", parts[0].last != "-",
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              parts[1] != ".", parts[1] != "..",
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
        else { return nil }
        self.repository = String(fields[0])
        self.number = number
    }

    var label: String { "\(repository)#\(number)" }
    var apiPath: String { "/repos/\(repository)/pulls/\(number)" }

    // Only active-actor capture at explicit connect and selected-account
    // non-refreshing token retrieval are allowed through the CLI. All actual
    // reads and reviewed writes use fixed, same-token REST routes.
    static func permittedCLI(_ arguments: [String]) -> Bool {
        if arguments == ["api", "--hostname", "github.com", "--method", "GET", "user", "--jq", "{login: .login, id: .id}"] { return true }
        guard arguments.count == 7, Array(arguments.prefix(5)) == ["auth","token","--hostname","github.com","--user"],
              arguments[6] == "--no-refresh" else { return false }
        return GitHubWriteActor(login: arguments[5], id: 1).valid
    }

    static func execute(_ arguments: [String]) async throws -> String {
        guard permittedCLI(arguments) else { throw ReviewIssue("Unsupported GitHub CLI action. Reconnect the selected account.") }
        let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/opt/local/bin/gh"]
        guard let executable = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ReviewIssue("Install GitHub CLI and sign in with gh auth login, or paste a diff.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
            "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"
        ]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        return try await Self.read(process, maxBytes: 16 * 1024)
    }

    /// Process is used only as a configuration value. Foundation's
    /// waitUntilExit can stall a continuation after its child is gone.
    /// Spawn directly and observe a bounded nonblocking stdout pipe and
    /// the exact child PID; cancellation never waits on a task group.
    static func read(_ process: Process, timeout: UInt64 = 30_000_000_000,
                     maxBytes: Int = ReviewPatch.maxBytes) async throws -> String {
        guard timeout > 0, timeout <= 120_000_000_000,
              maxBytes > 0, maxBytes <= ReviewPatch.maxBytes,
              let executable = process.executableURL, executable.isFileURL, executable.path.hasPrefix("/") else {
            throw ReviewIssue("Invalid GitHub CLI command configuration.")
        }
        let arguments = process.arguments ?? []
        let directory = process.currentDirectoryURL ?? URL(fileURLWithPath: "/", isDirectory: true)
        let environment = process.environment ?? ["PATH":"/usr/bin:/bin", "HOME":NSHomeDirectory(), "LANG":"en_US.UTF-8"]
        guard directory.isFileURL, directory.path.hasPrefix("/"),
              arguments.count <= 128, environment.count <= 64,
              !executable.path.utf8.contains(0), !directory.path.utf8.contains(0),
              arguments.allSatisfy({ $0.utf8.count <= 32768 && !$0.utf8.contains(0) }),
              environment.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) && $0.value.utf8.count <= 32768 }) else {
            throw ReviewIssue("Invalid GitHub CLI command configuration.")
        }
        try Task.checkCancellation()
        var descriptors = [Int32](repeating: -1, count: 2)
        guard pipe(&descriptors) == 0 else { throw ReviewIssue("Couldn’t open GitHub CLI output.") }
        defer { for fd in descriptors where fd >= 0 { _ = close(fd) } }
        // File actions must never accidentally consume one of the standard
        // descriptors if the launching process happened to have it closed.
        for index in descriptors.indices where descriptors[index] < 3 {
            let replacement = fcntl(descriptors[index], F_DUPFD_CLOEXEC, 3)
            guard replacement >= 0 else { throw ReviewIssue("Couldn’t open GitHub CLI output.") }
            _ = close(descriptors[index]); descriptors[index] = replacement
        }
        let readFD = descriptors[0], writeFD = descriptors[1]
        guard fcntl(readFD, F_SETFD, FD_CLOEXEC) == 0, fcntl(writeFD, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else { throw ReviewIssue("Couldn’t prepare GitHub CLI output.") }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ReviewIssue("Couldn’t prepare GitHub CLI.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw ReviewIssue("Couldn’t prepare GitHub CLI.") }
        defer { posix_spawnattr_destroy(&attributes) }
        var empty = sigset_t(), defaults = sigset_t()
        sigemptyset(&empty); sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGQUIT] { sigaddset(&defaults, signal) }
        let flags = Int16(bitPattern: UInt16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT |
                                           POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigmask(&attributes, &empty) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, directory.path) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addclose(&actions, readFD) == 0,
              posix_spawn_file_actions_addclose(&actions, writeFD) == 0 else {
            throw ReviewIssue("Couldn’t prepare GitHub CLI.")
        }
        var argv = ([executable.path] + arguments).map { strdup($0) }
        var envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") }
        defer { argv.compactMap { $0 }.forEach { free($0) }; envp.compactMap { $0 }.forEach { free($0) } }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else {
            throw ReviewIssue("Couldn’t prepare GitHub CLI.")
        }
        argv.append(nil); envp.append(nil)
        try Task.checkCancellation()
        var child: pid_t = 0
        guard posix_spawn(&child, executable.path, &actions, &attributes, &argv, &envp) == 0, child > 1 else {
            throw ReviewIssue("Couldn’t start GitHub CLI. Check the installation or paste a diff.")
        }
        _ = close(writeFD); descriptors[1] = -1
        // Keep the leader waitable until cleanup, so its PID anchors the
        // dedicated process group even if a descendant holds stdout open.
        // Never signal a group after an external reaper removed that anchor.
        var ownChild = true
        defer { if ownChild { stopAndReap(child) } }
        let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout) / 1_000_000_000
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        var leaderExit: (code: Int32, status: Int32)?
        var drainDeadline: TimeInterval?
        var eof = false
        while true {
            try Task.checkCancellation()
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else { throw ReviewIssue("GitHub timed out. Try loading the PR again.") }
            if leaderExit == nil {
                var info = siginfo_t()
                if waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) == 0 {
                    if info.si_pid == child {
                        leaderExit = (info.si_code, info.si_status)
                        drainDeadline = min(deadline, now + 0.5)
                    }
                } else if errno == ECHILD {
                    ownChild = false
                    throw ReviewIssue("Couldn’t verify GitHub CLI completion.")
                } else if errno != EINTR {
                    throw ReviewIssue("Couldn’t verify GitHub CLI completion.")
                }
            }
            if !eof {
                let count = Darwin.read(readFD, &buffer, buffer.count)
                if count > 0 {
                    guard count <= maxBytes - data.count else { throw ReviewIssue.tooLarge }
                    data.append(contentsOf: buffer.prefix(count))
                } else if count == 0 { eof = true }
                else if errno != EAGAIN && errno != EINTR { throw ReviewIssue("Couldn’t read GitHub CLI output.") }
            }
            if let leaderExit, eof {
                try Task.checkCancellation()
                guard leaderExit.code == CLD_EXITED, leaderExit.status == 0 else {
                    throw ReviewIssue("GitHub couldn’t load this diff. Check the PR link, gh auth status and repository access, or paste the diff.")
                }
                guard let value = String(data: data, encoding: .utf8) else {
                    throw ReviewIssue("The GitHub response isn’t UTF-8 text.")
                }
                return value
            }
            if let drainDeadline, now >= drainDeadline {
                throw ReviewIssue("GitHub CLI exited but subprocess output did not close. The response is incomplete.")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func stopAndReap(_ child: pid_t) {
        var info = siginfo_t(), status: Int32 = 0
        var anchored: Int32
        repeat { anchored = waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) }
        while anchored == -1 && errno == EINTR
        guard anchored == 0 else { return }
        if child > 1 && child != getpgrp() { _ = kill(-child, SIGKILL) }
        if child > 1 { _ = kill(child, SIGKILL) }
        var waited: pid_t
        repeat { waited = waitpid(child, &status, WNOHANG) } while waited == -1 && errno == EINTR
        if waited == 0 {
            // Kernel exit may not be immediate. Reap off-task rather than
            // keeping the caller or a structured task group blocked.
            DispatchQueue.global(qos: .utility).async {
                var final: Int32 = 0
                while waitpid(child, &final, 0) == -1 && errno == EINTR {}
            }
        }
    }
}
