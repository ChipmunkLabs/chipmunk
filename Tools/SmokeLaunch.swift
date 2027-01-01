// macOS only. Use the assembled candidate and fresh temporary storage.
// This checks launch and normal termination without sending UI events.
import AppKit
import Foundation

enum SmokeFailure: Error {
    case invalidBundle, failedLaunch, failedTermination, missingWorkspace, leftoverWorkspace
}

func wait(upTo seconds: TimeInterval, until ready: () -> Bool) -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while !ready(), ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return ready()
}

func verifyLaunch(_ app: URL) throws {
    guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.kdh462009.chipmunk",
          bundle.object(forInfoDictionaryKey: "ChipmunkBuildChannel") as? String == "Local release candidate",
          let executable = bundle.executableURL else { throw SmokeFailure.invalidBundle }
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: scratch) }
    let child = Process()
    child.executableURL = executable
    child.currentDirectoryURL = scratch
    child.arguments = ["--temporary-library", "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
    child.environment = ["TMPDIR": scratch.path + "/", "HOME": scratch.path, "CFFIXED_USER_HOME": scratch.path,
                         "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    child.standardInput = FileHandle.nullDevice
    let start = ProcessInfo.processInfo.systemUptime
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    guard wait(upTo: 20, until: {
        !child.isRunning || NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching == true
    }), child.isRunning, let running = NSRunningApplication(processIdentifier: pid),
        running.executableURL?.resolvingSymlinksInPath() == executable.resolvingSymlinksInPath()
    else { throw SmokeFailure.failedLaunch }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "macOS finished launching in %.0f ms (50 ms polling).", elapsed * 1000))
    // Only sample the freshly launched candidate. This is a point sample
    // before loading a model, not a peak or a whole-system measurement.
    let memory = Process()
    memory.executableURL = URL(fileURLWithPath: "/bin/ps")
    memory.arguments = ["-p", String(pid), "-o", "rss="]
    memory.standardInput = FileHandle.nullDevice
    let output = Pipe()
    memory.standardOutput = output
    if child.isRunning, (try? memory.run()) != nil {
        let sample = output.fileHandleForReading.readDataToEndOfFile()
        memory.waitUntilExit()
        if memory.terminationStatus == 0, let kib = Int(String(decoding: sample, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) {
            print("App resident memory at launch \(kib) KiB.")
        }
    }
    func workspaces() -> [URL] {
        ((try? fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Chipmunk-Temporary-") }
    }
    // Hardened processes may receive the system temporary directory even if
    // the parent supplies TMPDIR. Observe only this child’s open scheduler lease.
    func temporaryDirectoryOfChild() -> URL? {
        let query = Process()
        query.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        query.arguments = ["-nP", "-p", String(pid), "-Fn"]
        let pipe = Pipe()
        query.standardInput = FileHandle.nullDevice
        query.standardOutput = pipe
        query.standardError = FileHandle.nullDevice
        guard child.isRunning, (try? query.run()) != nil else { return nil }
        let records = pipe.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        guard query.terminationStatus == 0, child.isRunning else { return nil }
        for record in String(decoding: records, as: UTF8.self).split(separator: "\n")
            where record.hasPrefix("n/") && record.hasSuffix("/Workspace/.schedule.json.lock") {
            let folder = URL(fileURLWithPath: String(record.dropFirst())).deletingLastPathComponent().deletingLastPathComponent()
            let prefix = "Chipmunk-Temporary-"
            guard folder.lastPathComponent.hasPrefix(prefix),
                  UUID(uuidString: String(folder.lastPathComponent.dropFirst(prefix.count))) != nil else { return nil }
            return folder
        }
        return nil
    }
    var location: URL?
    _ = wait(upTo: 2) {
        if let workspace = workspaces().first, fm.fileExists(atPath: workspace.appendingPathComponent("Workspace/.schedule.json.lock").path) {
            location = workspace
        }
        return location != nil
    }
    if location == nil { location = temporaryDirectoryOfChild() }
    print("Candidate launched and finished macOS initialization.")
    guard child.isRunning, running.terminate(), wait(upTo: 10, until: { !child.isRunning }),
          child.terminationReason == .exit, child.terminationStatus == 0 else {
        throw SmokeFailure.failedTermination
    }
    guard let location else { throw SmokeFailure.missingWorkspace }
    guard workspaces().isEmpty && !fm.fileExists(atPath: location.path) else { throw SmokeFailure.leftoverWorkspace }
    print("Temporary library opened, normal quit succeeded and temporary files were removed.")
}

do {
    guard CommandLine.arguments.count == 2 else { throw SmokeFailure.invalidBundle }
    try verifyLaunch(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL)
} catch {
    print("Launch check failed. \(error)")
    exit(1)
}
