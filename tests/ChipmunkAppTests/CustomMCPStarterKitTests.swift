import ChipmunkCore
import Darwin
import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct CustomMCPStarterKitTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MCPStarter-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test func ambiguousFolderDelimiterGraphemesNeverPrepareDestination() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:root)}
        let kit=try CustomMCPStarterKit.make(name:"Fixture",port:32123,mode:.legacyHandshake,source:Data("synthetic".utf8))
        for name in [".\u{0301}hidden","Back\\\u{0301}slash","Colon:\u{0301}name"] {
            let target=root.appendingPathComponent(name,isDirectory:true)
            #expect(throws:CustomMCPStarterKit.Issue.unsafeDestination){_ = try kit.prepareDestination(target)}
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath:root.path).isEmpty)
    }

    @Test func bundledStarterIsExactInertManifestAndThreePrivateFiles() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for mode in [CustomMCPProtocolMode.legacyHandshake, .stateless2026] {
            let kit = try CustomMCPStarterKit.bundled(name: "Synthetic starter", port: 8765, mode: mode)
            #expect(kit.manifest.name == "Synthetic starter" && kit.manifest.endpoint == "http://127.0.0.1:8765/mcp")
            #expect(kit.manifest.mode == mode && kit.manifest.profiles.isEmpty)
            #expect(Set(kit.files.map(\.name)) == [CustomMCPStarterKit.serverName, CustomMCPStarterKit.manifestName, CustomMCPStarterKit.readmeName])
            #expect(kit.files.allSatisfy { !$0.bytes.isEmpty && $0.fingerprint.count == 64 })
            let script = try #require(kit.files.first(where: { $0.name == CustomMCPStarterKit.serverName }))
            #expect(String(decoding: script.bytes, as: UTF8.self).contains("validate_request_headers"))
            let readme = try #require(kit.files.first(where: { $0.name == CustomMCPStarterKit.readmeName }))
            #expect(String(decoding: readme.bytes, as: UTF8.self).contains(mode == .stateless2026 ? "--port 8765 --modern" : "--port 8765"))
            let target = root.appendingPathComponent(mode == .stateless2026 ? "Modern starter" : "Legacy starter")
            let plan = try kit.prepareDestination(target)
            #expect(plan.kitFingerprint == kit.fingerprint)
            let exported = try kit.publish(plan)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: exported.path)) == Set(kit.files.map(\.name)))
            for entry in kit.files {
                let url = exported.appendingPathComponent(entry.name)
                #expect(try Data(contentsOf: url) == entry.bytes)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: exported.path)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            let imported = try CustomMCPManifest.read(exported.appendingPathComponent(CustomMCPStarterKit.manifestName))
            #expect(imported == kit.manifest && imported.profiles.isEmpty)
            #expect(throws: CustomMCPStarterKit.Issue.exists) { _ = try kit.prepareDestination(target) }
        }
    }

    @Test func existingFileSymlinkAndPublicationCollisionNeverOverwrite() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let kit = try CustomMCPStarterKit.bundled(name: "Fixture", port: 8765, mode: .legacyHandshake)
        let existing = root.appendingPathComponent("Existing")
        try Data("keep".utf8).write(to: existing)
        #expect(throws: CustomMCPStarterKit.Issue.exists) { _ = try kit.prepareDestination(existing) }
        let symlink = root.appendingPathComponent("Dangling")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: root.appendingPathComponent("Missing"))
        #expect(throws: CustomMCPStarterKit.Issue.exists) { _ = try kit.prepareDestination(symlink) }
        let collision = root.appendingPathComponent("Collision")
        let review = try kit.prepareDestination(collision)
        #expect(throws: CustomMCPStarterKit.Issue.exists) {
            _ = try kit.publish(review, beforePublish: { _, output in
                let folder = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                try Data("untouched".utf8).write(to: folder.appendingPathComponent("sentinel"))
            })
        }
        #expect(try String(contentsOf: existing, encoding: .utf8) == "keep")
        #expect(try String(contentsOf: collision.appendingPathComponent("sentinel"), encoding: .utf8) == "untouched")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".chipmunk-starter-") })
    }

    @Test func unknownStagingEntryIsPreservedAndPostPublicationSubstitutionNeverReportsSuccess() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let kit = try CustomMCPStarterKit.bundled(name: "Fixture", port: 8765, mode: .stateless2026)
        let unknownTarget = root.appendingPathComponent("Unknown")
        let review = try kit.prepareDestination(unknownTarget)
        var unknownStage: String?
        do {
            _ = try kit.publish(review, beforePublish: { stage, _ in
                unknownStage = stage
                try Data("unknown".utf8).write(to: URL(fileURLWithPath: stage).appendingPathComponent("unexpected"))
            })
            Issue.record("An unknown stage entry was published")
        } catch let error as CustomMCPStarterKit.Issue {
            guard case .needsInspection(let path) = error else { Issue.record("Expected inspection: \(error)"); return }
            #expect(path == unknownStage)
        }
        let staged = try #require(unknownStage)
        #expect(try String(contentsOf: URL(fileURLWithPath: staged).appendingPathComponent("unexpected"), encoding: .utf8) == "unknown")
        #expect(!FileManager.default.fileExists(atPath: unknownTarget.path))
        let swapped = root.appendingPathComponent("Swapped")
        let moved = root.appendingPathComponent("Published but moved")
        let swapReview = try kit.prepareDestination(swapped)
        do {
            _ = try kit.publish(swapReview, afterPublish: { path in
                let output = URL(fileURLWithPath: path)
                try FileManager.default.moveItem(at: output, to: moved)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                try Data("replacement".utf8).write(to: output.appendingPathComponent("sentinel"))
            })
            Issue.record("A substituted output falsely succeeded")
        } catch let error as CustomMCPStarterKit.Issue {
            guard case .needsInspection(let path) = error else { Issue.record("Expected inspection: \(error)"); return }
            #expect(path == swapReview.path)
        }
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent(CustomMCPStarterKit.readmeName).path))
        #expect(try String(contentsOf: swapped.appendingPathComponent("sentinel"), encoding: .utf8) == "replacement")
    }

    @Test func movedParentAndChangedKitAreRejectedWithoutWritingIntoReplacement() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("Parent")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let kit = try CustomMCPStarterKit.bundled(name: "Fixture", port: 8765, mode: .legacyHandshake)
        let review = try kit.prepareDestination(parent.appendingPathComponent("New"))
        let other = try CustomMCPStarterKit.bundled(name: "Fixture", port: 8766, mode: .legacyHandshake)
        #expect(throws: CustomMCPStarterKit.Issue.changed) { _ = try other.publish(review) }
        let moved = root.appendingPathComponent("Moved parent")
        do {
            _ = try kit.publish(review, beforePublish: { _, _ in
                try FileManager.default.moveItem(at: parent, to: moved)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                try Data("unrelated".utf8).write(to: parent.appendingPathComponent("sentinel"))
            })
            Issue.record("A moved parent falsely succeeded")
        } catch let error as CustomMCPStarterKit.Issue {
            guard case .needsInspection = error else { Issue.record("Expected inspection: \(error)"); return }
        }
        #expect(!FileManager.default.fileExists(atPath: parent.appendingPathComponent("New").path))
        #expect(try String(contentsOf: parent.appendingPathComponent("sentinel"), encoding: .utf8) == "unrelated")
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).contains(where: { $0.hasPrefix(".chipmunk-starter-") }))
        #expect(throws: CustomMCPStarterKit.Issue.invalid) { _ = try CustomMCPStarterKit.bundled(name: "Fixture", port: 80, mode: .legacyHandshake) }
    }

    @Test func inheritedExtendedDirectoryAndFileACLRemovedFromEveryExportedStarterEntry() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        try #require(parent >= 0)
        defer { close(parent) }
        // Only a synthetic private temporary directory; no user ACL touched.
        let text = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow,file_inherit,directory_inherit:read\n"
        let inherited = try #require(acl_from_text(text))
        defer { acl_free(UnsafeMutableRawPointer(inherited)) }
        try #require(acl_set_fd_np(parent, inherited, ACL_TYPE_EXTENDED) == 0)
        try #require(mkdirat(parent, "empty-probe", 0o700) == 0)
        let probe = openat(parent, "empty-probe", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        try #require(probe >= 0)
        defer { close(probe) }
        let inheritedProbe = try #require(acl_get_fd_np(probe, ACL_TYPE_EXTENDED))
        acl_free(UnsafeMutableRawPointer(inheritedProbe))
        let kit = try CustomMCPStarterKit.bundled(name: "Synthetic ACL", port:8765, mode:.stateless2026)
        let plan = try kit.prepareDestination(root.appendingPathComponent("Private kit"))
        func verifyDirectory(_ path:String) throws {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            try #require(fd >= 0)
            defer { close(fd) }
            try PrivateDescriptorACL.verifyOwnerOnly(fd, mode:0o700)
            for entry in kit.files {
                let file = openat(fd,entry.name,O_RDONLY | O_NOFOLLOW)
                try #require(file >= 0)
                defer { close(file) }
                try PrivateDescriptorACL.verifyOwnerOnly(file,mode:0o600)
            }
        }
        let published = try kit.publish(plan, beforePublish: { stage,_ in try verifyDirectory(stage) })
        try verifyDirectory(published.path)
    }

    @Test func simpleModernHeaderToolRetainsTypedArgumentEditor() throws {
        let tool = CustomMCPTool(name: "echo", description: "Synthetic", descriptor: #"{"name":"echo","inputSchema":{"type":"object","properties":{"text":{"type":"string","x-mcp-header":"Echo-Text"}},"required":["text"]}}"#)
        let fields = try #require(try CustomMCPSchema.fields(tool))
        #expect(fields.count == 1 && fields.first?.name == "text")
        let args = try CustomMCPSchema.arguments(fields, values: ["text":"한글"], include: [], tool: tool)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any])
        let headers = try CustomMCPModernHeaders.mirrored(CustomMCPModernHeaders.templates(schema: CustomMCPSchema.schema(tool)), arguments: object)
        #expect(headers.first?.name == "Mcp-Param-Echo-Text" && headers.first?.value == CustomMCPModernHeaders.encode("한글"))
    }

    private func freePort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CustomMCPProblem.unavailable }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { throw CustomMCPProblem.unavailable }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &length) }
        }
        guard named == 0 else { throw CustomMCPProblem.unavailable }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func settle(_ registry: CustomMCPRegistry) async throws {
        for _ in 0..<200 where registry.activeID != nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(registry.activeID == nil)
    }

    /// Opt-in fixture launch only, never application starter export. Don't
    /// make a native test depend on Foundation Process.waitUntilExit.
    private func launchSyntheticStarter(_ exported: URL, port: Int, mode: CustomMCPProtocolMode) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw CustomMCPProblem.unavailable }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw CustomMCPProblem.unavailable }
        defer { posix_spawnattr_destroy(&attributes) }
        var empty = sigset_t(), defaults = sigset_t()
        sigemptyset(&empty); sigemptyset(&defaults)
        for signal in [SIGPIPE,SIGINT,SIGTERM,SIGHUP,SIGQUIT] { sigaddset(&defaults,signal) }
        let flags = Int16(bitPattern: UInt16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        guard posix_spawnattr_setflags(&attributes,flags) == 0,
              posix_spawnattr_setpgroup(&attributes,0) == 0,
              posix_spawnattr_setsigmask(&attributes,&empty) == 0,
              posix_spawnattr_setsigdefault(&attributes,&defaults) == 0,
              posix_spawn_file_actions_addchdir_np(&actions,exported.path) == 0,
              posix_spawn_file_actions_addopen(&actions,STDIN_FILENO,"/dev/null",O_RDONLY,0) == 0,
              posix_spawn_file_actions_addopen(&actions,STDOUT_FILENO,"/dev/null",O_WRONLY,0) == 0,
              posix_spawn_file_actions_addopen(&actions,STDERR_FILENO,"/dev/null",O_WRONLY,0) == 0 else { throw CustomMCPProblem.unavailable }
        let argvStrings = ["/usr/bin/env","python3",exported.appendingPathComponent(CustomMCPStarterKit.serverName).path,"--port",String(port)] +
            (mode == .stateless2026 ? ["--modern"] : [])
        var argv = argvStrings.map { strdup($0) }
        let envStrings: [String] = ["PATH=/usr/bin:/bin:/opt/homebrew/bin","PYTHONDONTWRITEBYTECODE=1","PYTHONUNBUFFERED=1"]
        var env = envStrings.map { strdup($0) }
        defer { argv.compactMap{$0}.forEach{free($0)}; env.compactMap{$0}.forEach{free($0)} }
        guard argv.allSatisfy({$0 != nil}),env.allSatisfy({$0 != nil}) else { throw CustomMCPProblem.unavailable }
        argv.append(nil);env.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid,"/usr/bin/env",&actions,&attributes,&argv,&env) == 0, pid > 1 else { throw CustomMCPProblem.unavailable }
        return pid
    }

    private func stopSyntheticStarter(_ child: pid_t) {
        var info = siginfo_t(), status: Int32 = 0
        var anchored: Int32
        repeat { anchored = waitid(P_PID,id_t(child),&info,WEXITED | WNOWAIT | WNOHANG) } while anchored == -1 && errno == EINTR
        guard anchored == 0 else { return }
        if child > 1 && child != getpgrp() { _ = kill(-child,SIGKILL) }
        if child > 1 { _ = kill(child,SIGKILL) }
        var waited: pid_t
        repeat { waited = waitpid(child,&status,WNOHANG) } while waited == -1 && errno == EINTR
        if waited == 0 {
            DispatchQueue.global(qos:.utility).async {
                var final: Int32 = 0
                while waitpid(child,&final,0) == -1 && errno == EINTR {}
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_MCP_STARTER_LIVE"] == "1"))
    func realExportedStarterSupportsReviewedToolsResourcesAndPromptsInBothModes() async throws {
        for mode in [CustomMCPProtocolMode.legacyHandshake, .stateless2026] {
            let root = try folder()
            defer { try? FileManager.default.removeItem(at: root) }
            let port = try freePort()
            let kit = try CustomMCPStarterKit.bundled(name: "Synthetic starter", port: port, mode: mode)
            let exported = try kit.publish(kit.prepareDestination(root.appendingPathComponent("Export")))
            let child = try launchSyntheticStarter(exported, port: port, mode: mode)
            defer { stopSyntheticStarter(child) }
            let registry = CustomMCPRegistry(directory: root.appendingPathComponent("audit"), operationTimeout: .seconds(3))
            let manifest = try CustomMCPManifest.read(exported.appendingPathComponent(CustomMCPStarterKit.manifestName))
            let setup = try registry.prepareImport(manifest, scope: .workspace)
            let id = try registry.confirmImport(setup.id)
            try #require(registry.enabledProfiles.isEmpty && registry.auditRecords.isEmpty)
            let readinessDeadline = ContinuousClock.now.advanced(by: .seconds(8))
            while ContinuousClock.now < readinessDeadline {
                if (try? await registry.discover(id)) != nil { break } // metadata readiness only
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(registry.discoveries[id]?.tools.count == 3)
            let echoTool = try #require(registry.discoveries[id]?.tools.first(where: { $0.name == "echo_synthetic" }))
            let typedFields = try #require(try CustomMCPSchema.fields(echoTool))
            #expect(typedFields.map(\.name) == ["text"])
            let echo = try registry.review(definition: id, tool: "echo_synthetic", arguments: #"{"text":"한글 proof"}"#)
            #expect(registry.auditRecords.isEmpty)
            #expect(registry.confirm(echo.id) && !registry.confirm(echo.id))
            try await settle(registry)
            guard case .completed(let result, false) = registry.outcome(echo.id) else { Issue.record("Missing starter echo"); continue }
            #expect(result.contains("한글 proof"))
            let create = try registry.review(definition: id, tool: "create_synthetic_note", arguments: #"{"key":"proof","text":"exact synthetic"}"#)
            #expect(registry.confirm(create.id)); try await settle(registry)
            let read = try registry.review(definition: id, tool: "read_synthetic_note", arguments: #"{"key":"proof"}"#)
            #expect(registry.confirm(read.id)); try await settle(registry)
            guard case .completed(let note, false) = registry.outcome(read.id) else { Issue.record("Missing starter note"); continue }
            #expect(note.contains("exact synthetic"))

            let resourceOwner = UUID()
            try await registry.discoverResources(id, owner: resourceOwner, scope: .workspace, origin: nil)
            let resource = try #require(registry.resources(owner: resourceOwner, definitionID: id, scope: .workspace, origin: nil)?.resources.first)
            let readResource = try registry.reviewResource(resource.id, owner: resourceOwner, definitionID: id, scope: .workspace, origin: nil)
            #expect(registry.confirm(readResource.id, resourceOwner: resourceOwner)); try await settle(registry)
            guard case .completed(let resourceText, false) = registry.outcome(readResource.id) else { Issue.record("Missing starter resource"); continue }
            #expect(resourceText.contains("Disposable local starter"))
            try await registry.discoverResources(id, owner: resourceOwner, scope: .workspace, origin: nil, templatesOnly: true)
            let template = try #require(registry.resources(owner: resourceOwner, definitionID: id, scope: .workspace, origin: nil)?.templates.first)
            let templateRead = try registry.reviewResourceTemplate(template.id, values: ["key":"proof"], owner: resourceOwner, definitionID: id, scope: .workspace, origin: nil)
            #expect(templateRead.resource?.uri == "starter://synthetic/note/proof")
            #expect(registry.confirm(templateRead.id, resourceOwner: resourceOwner)); try await settle(registry)
            guard case .completed(let templateText, false) = registry.outcome(templateRead.id) else { Issue.record("Missing starter template read"); continue }
            #expect(templateText.contains("exact synthetic"))
            let promptOwner = UUID()
            try await registry.discoverPrompts(id, owner: promptOwner, scope: .workspace, origin: nil)
            let prompt = try #require(registry.prompts(owner: promptOwner, definitionID: id, scope: .workspace, origin: nil)?.prompts.first)
            let get = try registry.reviewPrompt(prompt.id, values: ["topic":"synthetic starter"], owner: promptOwner, definitionID: id, scope: .workspace, origin: nil)
            #expect(registry.confirm(get.id, promptOwner: promptOwner)); try await settle(registry)
            guard case .completed(let promptText, false) = registry.outcome(get.id) else { Issue.record("Missing starter prompt"); continue }
            #expect(promptText.contains("Advertised user message") && promptText.contains("synthetic starter"))
            #expect(registry.auditRecords.count == 6)
            let restored = CustomMCPRegistry(directory: root.appendingPathComponent("audit"))
            #expect(restored.auditRecords == registry.auditRecords && restored.auditRecords.allSatisfy { $0.state == .completed })
            #expect(restored.enabledProfiles.isEmpty && restored.outcome(create.id) == nil)
            print("Actual exported \(mode.label) developer starter verified manual tools, resource and template reads, and inert prompt retrieval.")
        }
    }
}
