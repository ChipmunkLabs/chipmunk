import Foundation
import Testing
@testable import ChipmunkApp

struct JavaCatalogReceiptTests {
    @Test func reviewedJavaSelectorRequiresLiteralClassAndPackageAndExactTerminalMethod() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        let path = "src/test/java/sample/SmallTest.java"
        try f.write(path, """
            package sample;
            public class SmallTest {
                @Test
                public void addition() {}
            }
            """)
        let root = try ProjectFolderScope(f.url)
        let file = try root.read(path)
        #expect(CatalogJavaType.qualifiedClass(in: file) == "sample.SmallTest")
        let exact = "sample.SmallTest > addition() PASSED"
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .gradle, sourcePath: path, name: "addition", output: exact, javaType: "sample.SmallTest") == .positive(1))
        for wrong in ["OtherTest > addition() PASSED", "different.SmallTest > addition() PASSED", "SmallTest > additionOther() PASSED",
                      "SmallTest > addition() SKIPPED", "1 tests completed"] {
            #expect(CatalogCheckReceipt.execution(.positive(1), runner: .gradle, sourcePath: path, name: "addition", output: wrong, javaType: "sample.SmallTest") == .unconfirmed)
        }
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: "test", runner: .gradle,
            actualExit: 0, output: exact, reviewedSource: file, reviewedName: "addition").execution == .positive(1))
        #expect(CatalogCheckReceipt.execution(.positive(1), runner: .maven, sourcePath: path, name: "addition", output: "Tests run: 1") == .unconfirmed)
        try f.write(path, "package sample.*;\npublic class SmallTest {}")
        #expect(CatalogJavaType.qualifiedClass(in: try root.read(path)) == nil)
        try f.write(path, "package sample;\nclass OtherTest {}")
        #expect(CatalogJavaType.qualifiedClass(in: try root.read(path)) == nil)
    }

    @Test func namedCatalogGradleAndMavenUseExactClassMethodNotWildcard() throws {
        guard ProjectCheck.installedJavaHome() != nil else { return }
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("build.gradle", "plugins { id 'java' }")
        try f.write("pom.xml", "<project/>")
        for name in ["gradlew", "mvnw"] {
            try f.write(name, "#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.url.appendingPathComponent(name).path)
        }
        let path = "src/test/java/sample/SmallTest.java"
        try f.write(path, "package sample;\npublic class SmallTest {\n    @Test\n    public void addition() {}\n}\n")
        let root = try ProjectFolderScope(f.url), file = try root.read(path)
        let g = try #require(ProjectCheck.gradle.catalogProcess(in: root, filter: "addition", source: file))
        let m = try #require(ProjectCheck.maven.catalogProcess(in: root, filter: "addition", source: file))
        #expect(g.arguments.suffix(2) == ["--tests", "sample.SmallTest.addition"])
        #expect(m.arguments.last == "-Dtest=sample.SmallTest#addition")
        #expect(ProjectCheck.permits(g, in: root) && ProjectCheck.permits(m, in: root))
        #expect(g.reviewedCheckSource?.sameVersion(as: file) == true)
        try f.write(path, file.text + "// changed")
        #expect(!ProjectCheck.permits(g, in: root))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_JAVA_CATALOG_LIVE"] == "1"))
    func actualOfflineGradleCatalogRunsOnlyExactSelectedMethodAndCorroboratesPass() async throws {
        let env = ProcessInfo.processInfo.environment
        let distribution = try #require(env["CHIPMUNK_GRADLE_EXECUTABLE"])
        let junit = try #require(env["CHIPMUNK_JUNIT_JAR"])
        let hamcrest = try #require(env["CHIPMUNK_HAMCREST_JAR"])
        let f = ScratchProject(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.url, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: junit, toPath: f.url.appendingPathComponent("junit.jar").path)
        try FileManager.default.copyItem(atPath: hamcrest, toPath: f.url.appendingPathComponent("hamcrest.jar").path)
        try f.write("settings.gradle", "rootProject.name = 'chipmunk-java-catalog-fixture'\n")
        try f.write("build.gradle", """
            plugins { id 'java' }
            dependencies { testImplementation files('junit.jar', 'hamcrest.jar') }
            test { testLogging { events 'passed', 'failed', 'skipped' } }
            """)
        let script = "#!/bin/sh\nexport GRADLE_USER_HOME=\"$PWD/.gradle-fixture\"\nexec '" + distribution.replacingOccurrences(of: "'", with: "'\\''") + "' \"$@\"\n"
        try f.write("gradlew", script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.url.appendingPathComponent("gradlew").path)
        let testPath = "src/test/java/sample/SmallTest.java"
        try f.write(testPath, """
            package sample;
            import org.junit.Test;
            import static org.junit.Assert.*;
            public class SmallTest {
                @Test
                public void addition() { assertEquals(2, Calculator.add(1, 1)); }
                @Test
                public void unrelated() { fail("unselected test"); }
            }
            """)
        let sourcePath = "src/main/java/sample/Calculator.java"
        let broken = "package sample;\npublic class Calculator { public static int add(int a, int b) { return a + b + 1; } }\n"
        try f.write(sourcePath, broken)
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [testPath, sourcePath, "build.gradle"].map { .init(id: $0) })
        let catalog = try ProjectTestCatalog.load(index: index)
        let entry = try #require(catalog.entries.first { $0.name == "addition" })
        let reviewed = try catalog.selection(entry, index: index)
        #expect(reviewed.command.arguments.last == "sample.SmallTest.addition")
        let baseline = try await reviewed.command.run()
        print("JAVA CATALOG BASELINE exit=\(baseline.status)\n\(baseline.text)")
        #expect(baseline.status != 0 && baseline.reviewedSourceUnchanged == true)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: reviewed.command.commandLine,
            runner: .gradle, actualExit: baseline.status, output: baseline.text,
            reviewedSource: reviewed.file, reviewedName: entry.name).execution == .positive(1))
        _ = try root.replace(ProjectEdit(file: root.read(sourcePath), replacement: broken.replacingOccurrences(of: "a + b + 1", with: "a + b")))
        let verified = try await reviewed.command.run()
        print("JAVA CATALOG VERIFIED exit=\(verified.status)\n\(verified.text)")
        #expect(verified.status == 0 && verified.reviewedSourceUnchanged == true)
        #expect(ProjectTestObservation.examine(requestID: UUID(), commandLine: reviewed.command.commandLine,
            runner: .gradle, actualExit: verified.status, output: verified.text,
            reviewedSource: reviewed.file, reviewedName: entry.name).execution == .positive(1))
        #expect(!verified.text.contains("unrelated"))
    }
}
