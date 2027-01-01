import Foundation
import Testing
@testable import ChipmunkApp

struct ProjectRunnerReadinessTests {
    @Test func inspectionUsesOnlyMetadataAndDoesNotExecuteProjectScripts() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("package.json", #"{"name":"fixture","scripts":{"test":"touch SHOULD_NOT_EXIST"}}"#)
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "package.json")])
        let result = try ProjectRunnerReadiness.inspect(index: index)
        #expect(result.rows.count == ProjectCheck.allCases.count)
        let npm = try #require(result.rows.first { $0.runner == .npm })
        #expect(npm.recognizedManifest)
        #expect(result.rows.first { $0.runner == .python }?.recognizedManifest == false)
        #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("SHOULD_NOT_EXIST").path))
        if npm.process != nil {
            let reviewed = try result.reviewed(.npm, index: index)
            #expect(reviewed.arguments == ["test"])
            #expect(ProjectCheck.permits(reviewed, in: root))
        }
        let stale = ProjectIndex(root: root, entries: index.entries)
        #expect(throws: ProjectProblem.self) { try result.reviewed(.npm, index: stale) }
    }
    @Test func changedExecutableWrapperCannotInheritOldReadinessReview() throws {
        let f = ScratchProject(); defer { f.cleanup() }
        try f.write("build.gradle", "// synthetic Gradle fixture")
        let wrapper = f.url.appendingPathComponent("gradlew")
        try f.write("gradlew", "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        let root = try ProjectFolderScope(f.url)
        let index = ProjectIndex(root: root, entries: [.init(id: "build.gradle"), .init(id: "gradlew")])
        let snapshot = try ProjectRunnerReadiness.inspect(index: index)
        let row = try #require(snapshot.rows.first { $0.runner == .gradle })
        #expect(row.recognizedManifest)
        if row.process != nil {
            _ = try snapshot.reviewed(.gradle, index: index)
            try f.write("gradlew", "#!/bin/sh\nexit 1\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        }
        #expect(throws: ProjectProblem.self) { try snapshot.reviewed(.gradle, index: index) }
    }
}
