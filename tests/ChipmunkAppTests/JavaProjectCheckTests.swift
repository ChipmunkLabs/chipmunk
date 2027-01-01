import Foundation
import Testing
@testable import ChipmunkApp

@MainActor
struct JavaProjectCheckTests {
    private func wrapper(_ path: URL, text: String) throws {
        try Data(text.utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }
    @Test func safeJavaWrapperAndExactNamedArgument() async throws {
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("build.gradle", "plugins { id 'java' }")
        try f.write("pom.xml", "<project/>")
        try wrapper(f.url.appendingPathComponent("gradlew"), text: "#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
        try wrapper(f.url.appendingPathComponent("mvnw"), text: "#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
        let root = try ProjectFolderScope(f.url)
        if ProjectCheck.installedJavaHome() == nil {
            #expect(ProjectCheck.gradle.process(in: root) == nil && ProjectCheck.maven.process(in: root) == nil)
            return
        }
        let gradle = try #require(ProjectCheck.gradle.process(in: root, filter: "SmallTest"))
        let maven = try #require(ProjectCheck.maven.process(in: root, filter: "SmallTest"))
        #expect(gradle.arguments == ["--offline", "--no-daemon", "test", "--tests", "*SmallTest*"])
        #expect(maven.arguments == ["--offline", "--batch-mode", "test", "-Dtest=*SmallTest*"])
        #expect(gradle.reviewedWrapper?.id == "gradlew" && maven.javaHome != nil)
        #expect(ProjectCheck.permits(gradle, in: root) && ProjectCheck.permits(maven, in: root))
        #expect(ProjectCheck.recommended(in: root, named: true) == .gradle)
        #expect(ProjectCheck.gradle.process(in: root, filter: "--init-script") == nil)
        #expect(ProjectCheck.maven.process(in: root, filter: "Foo;rm") == nil)
        let result = try await gradle.run()
        #expect(result.status == 0 && result.text.contains("*SmallTest*"))
        let other = try await maven.run()
        #expect(other.status == 0 && other.text.contains("-Dtest=*SmallTest*"))
        // Replacement after approval, even with the same executable name,
        // must fail revalidation before the wrapper can execute.
        try wrapper(f.url.appendingPathComponent("gradlew"), text: "#!/bin/sh\necho changed\n")
        #expect(!ProjectCheck.permits(gradle, in: root))
        await #expect(throws: ProjectProblem.self) { _ = try await gradle.run() }
        try FileManager.default.removeItem(at: f.url.appendingPathComponent("gradlew"))
        try FileManager.default.createSymbolicLink(at: f.url.appendingPathComponent("gradlew"), withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        #expect(ProjectCheck.gradle.process(in: root) == nil)
    }

    @Test func guidedRepairCannotInheritFailureFromReplacedWrapper() throws {
        guard ProjectCheck.installedJavaHome() != nil else { return }
        let f = ScratchProject()
        defer { f.cleanup() }
        try f.write("build.gradle", "plugins { id 'java' }")
        try f.write("Calculator.java", "final class Calculator {}")
        try wrapper(f.url.appendingPathComponent("gradlew"), text: "#!/bin/sh\nexit 1\n")
        let root = try ProjectFolderScope(f.url)
        let entries = [ProjectEntry(id: "Calculator.java")]
        let old = ProjectIndex(root: root, entries: entries)
        let draft = try CodingWorkflowDraft(goal: "Repair calculation", names: ["Calculator.java"], index: old, runner: .gradle, filter: "SmallTest")
        let failure = CodingWorkflowEvidence(status: 1, command: draft.command.commandLine, output: "failed fixture")
        try wrapper(f.url.appendingPathComponent("gradlew"), text: "#!/bin/sh\nexit 0\n")
        let fresh = ProjectIndex(root: root, entries: entries)
        #expect(throws: ProjectProblem.self) {
            try draft.repair(after: failure, index: fresh, runner: .gradle, filter: "SmallTest", completedRounds: 1, applied: [:])
        }
    }

    /// Existing local cached distribution and jars are explicitly provided by
    /// the rehearsal operator. All build outputs stay in a disposable fixture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_GRADLE_LIVE"] == "1"))
    func realGradleJUnitBaselineReviewedEditAndVerification() async throws {
        let env = ProcessInfo.processInfo.environment
        let distribution = try #require(env["CHIPMUNK_GRADLE_EXECUTABLE"])
        let junit = try #require(env["CHIPMUNK_JUNIT_JAR"])
        let hamcrest = try #require(env["CHIPMUNK_HAMCREST_JAR"])
        try #require(FileManager.default.isExecutableFile(atPath: distribution))
        let f = ScratchProject()
        let local = await WorkspaceModelFixture(persistWorkspace: true)
        defer { f.cleanup(); local.cleanup() }
        try f.write("settings.gradle", "rootProject.name = 'chipmunk-java-fixture'\n")
        try FileManager.default.copyItem(atPath: junit, toPath: f.url.appendingPathComponent("junit.jar").path)
        try FileManager.default.copyItem(atPath: hamcrest, toPath: f.url.appendingPathComponent("hamcrest.jar").path)
        try f.write("build.gradle", "plugins { id 'java' }\ndependencies { testImplementation files('junit.jar', 'hamcrest.jar') }\n")
        try FileManager.default.createDirectory(at: f.url.appendingPathComponent("src/test/java"), withIntermediateDirectories: true)
        let testSource = "src/test/java/SmallTest.java"
        try f.write(testSource, "import org.junit.Test; import static org.junit.Assert.*; public class SmallTest { @Test public void addition() { assertEquals(2, Calculator.add(1, 1)); } }\n")
        let java = "src/main/java/Calculator.java"
        try f.write(java, "public class Calculator { public static int add(int a, int b) { return a + b + 1; } }\n")
        let quoted = "'" + distribution.replacingOccurrences(of: "'", with: "'\\''") + "'"
        try wrapper(f.url.appendingPathComponent("gradlew"), text: "#!/bin/sh\nexport GRADLE_USER_HOME=\"$PWD/.gradle-fixture\"\nexec " + quoted + " \"$@\"\n")
        let m = local.model, actions = m.projectActions
        m.coding.open(f.url)
        for _ in 0..<300 where m.coding.reading { try await Task.sleep(for: .milliseconds(10)) }
        let root = try #require(m.coding.root)
        let command = try #require(ProjectCheck.gradle.process(in: root, filter: "SmallTest"))
        func run() async throws {
            for _ in 0..<300 where m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
            try #require(!m.coding.reading)
            try actions.request(.check(command), root: root, session: nil)
            let id = try #require(actions.pending?.id)
            #expect(await actions.approve(id, model: m))
            for _ in 0..<1200 where actions.busy || m.coding.reading { try await Task.sleep(for: .milliseconds(100)) }
            try #require(!actions.busy && !m.coding.reading)
            try #require(!actions.busy)
            print("GRADLE FIXTURE \(actions.status)\n\(actions.output)")
        }
        try await run()
        #expect(actions.status.hasPrefix("Exit 1") && actions.output.contains("FAILED"))
        let before = try root.read(java)
        let edit = try ProjectEdit(file: before, replacement: before.text.replacingOccurrences(of: "a + b + 1", with: "a + b"))
        for _ in 0..<300 where m.coding.reading { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!m.coding.reading)
        try actions.request(.edit(edit), root: root, session: nil)
        let accepted = try #require(actions.pending?.id)
        #expect(await actions.approve(accepted, model: m))
        try await run()
        #expect(actions.status.hasPrefix("Exit 0") && actions.output.contains("BUILD SUCCESSFUL"))
        #expect(try root.read(testSource).text.contains("assertEquals(2, Calculator.add(1, 1))"))
    }
}
