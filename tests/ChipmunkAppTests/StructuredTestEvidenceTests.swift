import Foundation
import Testing
@testable import ChipmunkApp

struct StructuredTestEvidenceTests {
    private let javaPath = "src/test/java/sample/SmallTest.java"
    private let reportPath = "target/surefire-reports/TEST-sample.SmallTest.xml"
    private let passed = #"<testsuite><testcase classname="sample.SmallTest" name="addition"/><testcase classname="sample.SmallTest" name="other"/><testcase classname="wrong.SmallTest" name="addition"/><testcase classname="sample.SmallTest" name="addition"><skipped/></testcase></testsuite>"#
    @Test func xmlOnlyCountsExactNonSkippedClassAndMethodAndRefusesEntities() {
        let evidence = CatalogMavenReportPlan.parse(Data(passed.utf8), className: "sample.SmallTest", method: "addition")
        #expect(evidence?.count == 1 && evidence?.failures == 0)
        let failed = #"<testsuite><testcase classname="sample.SmallTest" name="addition"><failure message="synthetic"/></testcase></testsuite>"#
        #expect(CatalogMavenReportPlan.parse(Data(failed.utf8), className: "sample.SmallTest", method: "addition")?.failures == 1)
        for invalid in [
            #"<!DOCTYPE testsuite [<!ENTITY x SYSTEM "file:///private/example">]><testsuite><testcase classname="sample.SmallTest" name="addition">&x;</testcase></testsuite>"#,
            "<testsuite><testcase></testsuite>", "<root><testsuite/></root>"
        ] {
            #expect(CatalogMavenReportPlan.parse(Data(invalid.utf8), className: "sample.SmallTest", method: "addition") == nil)
        }
        #expect(CatalogMavenReportPlan.parse(Data(passed.utf8), className: "sample.SmallTest", method: "notHere")?.count == 0)
    }

    private func wrapper(_ fixture: ScratchProject, _ text: String) throws {
        try fixture.write("mvnw", "#!/bin/sh\n" + text)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.url.appendingPathComponent("mvnw").path)
    }
    @Test func realApprovedSyntheticMavenWrapperNeedsFreshExactReportAndUnchangedSelectedSource() async throws {
        guard ProjectCheck.installedJavaHome() != nil else { return }
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("pom.xml", "<project/>")
        try f.write(javaPath, "package sample;\npublic class SmallTest {\n    @Test\n    public void addition() {}\n}\n")
        let root = try ProjectFolderScope(f.url), file = try root.read(javaPath)
        let create = """
            mkdir -p target/surefire-reports
            cat > '\(reportPath)' <<'EOF'
            \(passed)
            EOF
            exit 0
            """
        try wrapper(f, create)
        let command = try #require(ProjectCheck.maven.catalogProcess(in: root, filter: "addition", source: file))
        #expect(command.reviewedMavenReport?.relativePath == reportPath)
        #expect(ProjectCheck.permits(command, in: root))
        let observed = try await command.run()
        #expect(observed.status == 0 && observed.reviewedSourceUnchanged == true && observed.reviewedMavenNamedCount == 1)
        let evidence = ProjectTestObservation.examine(requestID: UUID(), commandLine: command.commandLine,
            runner: .maven, actualExit: observed.status, output: observed.text, reviewedSource: file, reviewedName: "addition",
            reviewedMavenNamedCount: observed.reviewedMavenNamedCount)
        #expect(evidence.execution == .positive(1) && evidence.reportBased)
        #expect(evidence.evidenceLabel.contains("Fresh reviewed Maven report"))
        // No rewrite of the already-existing report: exit 0 is not named proof.
        try wrapper(f, "exit 0\n")
        let staleCommand = try #require(ProjectCheck.maven.catalogProcess(in: root, filter: "addition", source: file))
        let stale = try await staleCommand.run()
        #expect(stale.status == 0 && stale.reviewedMavenNamedCount == nil)
        // Report fresh again but selected declaration itself changes in the run.
        try wrapper(f, "printf '\\n// changed' >> '\(javaPath)'\n" + create)
        let driftCommand = try #require(ProjectCheck.maven.catalogProcess(in: root, filter: "addition", source: file))
        let drift = try await driftCommand.run()
        #expect(drift.status == 0 && drift.reviewedSourceUnchanged == false && drift.reviewedMavenNamedCount == nil)
    }
    @Test func reportSymlinkAndExitContradictionNeverProvideNamedEvidence() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write(javaPath, "package sample;\npublic class SmallTest {\n    @Test\n    public void addition() {}\n}\n")
        let root = try ProjectFolderScope(f.url)
        let plan = try #require(CatalogMavenReportPlan(source: root.read(javaPath), method: "addition"))
        let before = plan.before(in: root)
        try f.write(reportPath, #"<testsuite><testcase classname="sample.SmallTest" name="addition"><failure/></testcase></testsuite>"#)
        #expect(plan.freshNamedCount(after: before, in: root, actualExit: 0) == nil)
        #expect(plan.freshNamedCount(after: before, in: root, actualExit: 1) == 1)
        try f.write("outside.xml", passed)
        let reportURL = f.url.appendingPathComponent(reportPath)
        try FileManager.default.removeItem(at: reportURL)
        try FileManager.default.createSymbolicLink(at: reportURL, withDestinationURL: f.url.appendingPathComponent("outside.xml"))
        #expect(plan.freshNamedCount(after: before, in: root, actualExit: 0) == nil)
    }
    @Test func conventionalMavenReportRetainsExactUnicodeModuleComponents() throws {
        let fixture=ScratchProject();defer{fixture.cleanup()}
        let module="workspace/\u{0301}module"
        let source=module+"/"+javaPath
        let report=module+"/"+reportPath
        try fixture.write(source,"package sample;\npublic class SmallTest {\n    @Test\n    public void addition() {}\n}\n")
        let scope=try ProjectFolderScope(fixture.url)
        let plan=try #require(CatalogMavenReportPlan(source:scope.read(source),method:"addition"))
        #expect(plan.relativePath.utf8.elementsEqual(report.utf8))
        let before=plan.before(in:scope)
        try fixture.write(report,passed)
        #expect(plan.freshNamedCount(after:before,in:scope,actualExit:0)==1)
    }

    @Test func VSTestExactClassScopeAndDetailedTerminalMethodNotGenericCounts() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("Fixture.csproj", "<Project/>")
        let path = "tests/CalculatorTests.cs"
        try f.write(path, "namespace sample;\npublic class CalculatorTests {\n    [Fact]\n    public void Exact() {}\n}\n")
        let root = try ProjectFolderScope(f.url), file = try root.read(path)
        #expect(CatalogCSharpType.qualifiedClass(in: file) == "sample.CalculatorTests")
        if let command = ProjectCheck.dotnet.catalogProcess(in: root, filter: "Exact", source: file) {
            #expect(command.arguments.suffix(4) == ["--filter", "FullyQualifiedName=sample.CalculatorTests.Exact", "--logger", "console;verbosity=detailed"])
            #expect(ProjectCheck.permits(command, in: root))
        }
        for terminal in ["Passed sample.CalculatorTests.Exact [1 ms]", "Passed CalculatorTests.Exact [1 ms]", "Passed Exact [1 ms]"] {
            let evidence = ProjectTestObservation.examine(requestID: UUID(), commandLine: "dotnet test", runner: .dotnet,
                actualExit: 0, output: terminal, reviewedSource: file, reviewedName: "Exact")
            #expect(evidence.execution == .positive(1))
        }
        for wrong in ["Passed: 1", "Passed sample.Other.Exact [1 ms]", "Passed ExactOther [1 ms]", "Skipped Exact [1 ms]"] {
            let evidence = ProjectTestObservation.examine(requestID: UUID(), commandLine: "dotnet test", runner: .dotnet,
                actualExit: 0, output: wrong, reviewedSource: file, reviewedName: "Exact")
            #expect(evidence.execution != .positive(1))
        }
    }
}
