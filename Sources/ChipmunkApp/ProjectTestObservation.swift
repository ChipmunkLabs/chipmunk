import Foundation

/// A runner's actual process exit and independent observation of conventional
/// test output. A zero exit does not prove a named test actually executed.
/// Tests are trusted local project code; their output isn't an attestation.
struct ProjectTestObservation: Equatable, Sendable {
    enum Execution: Equatable, Sendable {
        case positive(Int)
        case noTests
        case unconfirmed
        var label: String {
            switch self {
            case .positive(let count): return "Observed at least \(count) test(s) in runner output"
            case .noTests: return "Runner reported no matching executed tests"
            case .unconfirmed: return "Test execution count not confirmed from runner output"
            }
        }
    }
    let requestID: UUID
    let commandLine: String
    let actualExit: Int32
    let execution: Execution
    var reportBased = false
    var evidenceLabel: String {
        if reportBased, case .positive(let count) = execution {
            return "Fresh reviewed Maven report observed at least \(count) executed test(s)"
        }
        return execution.label
    }

    private static func nativeNodeExecution(commandLine: String, output: String) -> Execution {
        let commandRange = NSRange(commandLine.startIndex..<commandLine.endIndex, in: commandLine)
        let pattern = #"--test-name-pattern\s+'?\^([A-Za-z0-9_]{1,128})\$'?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let hit = regex.firstMatch(in: commandLine, range: commandRange),
              let nameRange = Range(hit.range(at: 1), in: commandLine) else {
            // An unfiltered Node run may count file-level wrappers. Its
            // actual exit remains available, but named execution isn't proven.
            return output.contains("# tests 0") ? .noTests : .unconfirmed
        }
        let name = NSRegularExpression.escapedPattern(for: String(commandLine[nameRange]))
        let terminal = #"(?m)^[ \t]*(?:not )?ok[ \t]+[0-9]+[ \t]+-[ \t]+"# + name + #"(?:[ \t]+#[^\r\n]*)?[ \t]*$"#
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        guard let matcher = try? NSRegularExpression(pattern: terminal) else { return .unconfirmed }
        let matches = matcher.matches(in: output, range: range).prefix(1000).compactMap { match in
            Range(match.range, in: output).map { String(output[$0]).lowercased() }
        }
        let ran = matches.filter { !$0.contains("# skip") && !$0.contains("# todo") }.count
        if ran > 0 { return .positive(ran) }
        if !matches.isEmpty || output.contains("# tests 0") || output.split(whereSeparator: \.isNewline).contains(where: { $0.trimmingCharacters(in: .whitespaces) == "1..0" }) {
            return .noTests
        }
        return .unconfirmed
    }

    static func examine(requestID: UUID, commandLine: String, runner: ProjectCheck,
                        actualExit: Int32, output: String, reviewedSource: ProjectFile? = nil, reviewedName: String? = nil, reviewedMavenNamedCount: Int? = nil) -> Self {
        let text = String(decoding: output.utf8.prefix(256 * 1024), as: UTF8.self)
        // Node's TAP reporter can exit zero and report a passing file-level
        // wrapper even if the requested name matched no test. For the fixed
        // native named preset, require an exact terminal assertion receipt.
        if runner == .nodeTest {
            return Self(requestID: requestID, commandLine: commandLine, actualExit: actualExit,
                        execution: CatalogCheckReceipt.execution(nativeNodeExecution(commandLine: commandLine, output: text), runner: runner,
                            sourcePath: reviewedSource?.id, name: reviewedName, output: text, javaType: reviewedSource.flatMap(CatalogJavaType.qualifiedClass(in:)), dotnetType: reviewedSource.flatMap(CatalogCSharpType.qualifiedClass(in:)), rustQualified: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogRustIdentity.qualifiedTest(in: source, method: $0) } }, swiftSuite: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogSwiftIdentity.suite(in: source, method: $0) } },
                            pythonSuite: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogPythonIdentity.suite(in:source,method:$0) } },
                            pythonDigest: reviewedSource.map(CatalogPythonIdentity.sourceDigest), actualExit: actualExit))
        }
        let pattern: [String]
        let explicitNone: [String]
        switch runner {
        case .swift:
            pattern = []
            explicitNone = ["no matching test cases", "no tests found"]
        case .python:
            pattern = [#"Ran\s+(\d+)\s+tests?"#]
            explicitNone = ["no tests ran"]
        case .pytest:
            pattern = [#"(\d+)\s+passed\b"#, #"(\d+)\s+failed\b"#, #"collected\s+(0)\s+items"#]
            explicitNone = ["no tests ran", "no tests collected", "collected 0 items", "0 selected"]
        case .cargo:
            pattern = []
            explicitNone = ["running 0 tests", "0 passed; 0 failed"]
        case .go:
            pattern = []
            explicitNone = ["[no tests to run]", "[no test files]", "warning: no tests to run"]
        case .nodeTest:
            // Returned by the exact native Node observer above.
            pattern = []; explicitNone = []
        case .npm:
            pattern = [#"(?m)^#\s+tests\s+(\d+)\b"#, #"Tests:\s*(\d+)\s+(?:passed|failed|total)"#]
            explicitNone = ["no tests found", "no tests to run"]
        case .gradle:
            pattern = []
            explicitNone = ["no tests found", "test no-source", "no matching tests"]
        case .maven:
            pattern = []
            explicitNone = ["no tests to run", "no tests were executed", "no tests matching"]
        case .dotnetBuild, .swiftBuild, .cargoCheck, .goVet, .cargoClippy:
            pattern = []; explicitNone = []
        case .dotnet:
            pattern = [#"Total tests:\s*(\d+)"#, #"Passed:\s*(\d+)"#, #"Failed:\s*(\d+)"#]
            explicitNone = ["no test is available", "no test matches", "no tests found", "no tests ran"]
        }
        var counts: [Int] = []
        let ns = NSRange(text.startIndex..<text.endIndex, in: text)
        for raw in pattern {
            guard let regex = try? NSRegularExpression(pattern: raw, options: [.caseInsensitive]) else { continue }
            for match in regex.matches(in: text, range: ns).prefix(1000) {
                if let range = Range(match.range(at: 1), in: text), let count = Int(text[range]), count <= 1_000_000 {
                    counts.append(count)
                }
            }
        }
        func values(_ expression: String) -> [Int] {
            guard let regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive]) else { return [] }
            return regex.matches(in: text, range: ns).prefix(1000).compactMap { match in
                Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) }.flatMap { $0 <= 1_000_000 ? $0 : nil }
            }
        }
        // Count only executed tests, not all discovered/selected tests.
        // Use the skip number from the same terminal summary line; separate
        // modules may have different totals, so a global max-minus-max can
        // erase real evidence or invent it.
        func executedSummaries(_ totalPattern: String, skippedPattern: String) -> [Int] {
            guard let total = try? NSRegularExpression(pattern: totalPattern, options: [.caseInsensitive]),
                  let skipped = try? NSRegularExpression(pattern: skippedPattern, options: [.caseInsensitive]) else { return [] }
            return total.matches(in: text, range: ns).prefix(1000).compactMap { hit -> Int? in
                guard let totalRange = Range(hit.range(at: 1), in: text), let count = Int(text[totalRange]),
                      (0...1_000_000).contains(count),
                      let lineRange = Range(hit.range, in: text) else { return nil }
                let line = String(text[lineRange])
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                guard let skipHit = skipped.firstMatch(in: line, range: range),
                      let skipRange = Range(skipHit.range(at: 1), in: line) else { return count }
                guard let omitted = Int(line[skipRange]), (0...count).contains(omitted) else { return nil }
                return count - omitted
            }
        }
        if runner == .swift {
            counts += executedSummaries(#"(?m)^[ \t]*Executed\s+(\d+)\s+tests?[^\r\n]*"#,
                                        skippedPattern: #"(\d+)\s+tests?\s+skipped"#)
        }
        if runner == .gradle {
            // Conventional configured Gradle test logging emits terminal
            // Class > method PASSED/FAILED lines. Never count SKIPPED or
            // merely selected tests as executed.
            if let terminal = try? NSRegularExpression(pattern: #"(?m)^[ \t]*[A-Za-z_][A-Za-z0-9_.]*[ \t]+>[ \t]+[A-Za-z_][A-Za-z0-9_]*(?:\(\))?[ \t]+(?:PASSED|FAILED)[ \t]*$"#) {
                let count = terminal.numberOfMatches(in: text, range: ns)
                if count > 0 { counts.append(min(count, 1_000_000)) }
            }
            counts += executedSummaries(#"(?m)^[ \t]*(\d+)\s+tests?\s+completed[^\r\n]*"#,
                                        skippedPattern: #"(\d+)\s+skipped"#)
        }
        if runner == .gradle || runner == .maven {
            counts += executedSummaries(#"(?m)^[^\r\n]*Tests run:\s*(\d+)[^\r\n]*"#,
                                        skippedPattern: #"Skipped:\s*(\d+)"#)
        }
        if runner == .go {
            // -v reports terminal pass/fail/skip; a RUN followed by SKIP
            // isn't evidence of executed assertions.
            if let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*--- (PASS|FAIL): "#) {
                let count = regex.numberOfMatches(in: text, range: ns)
                if count > 0 { counts.append(count) }
                else if text.contains("--- SKIP:") { counts.append(0) }
            }
        }
        if runner == .swift {
            let lines = text.split(whereSeparator: \.isNewline)
            let individual = lines.filter { line in
                (line.hasPrefix("✔ Test ") || line.hasPrefix("✘ Test ")) &&
                    !line.hasPrefix("✔ Test run") && !line.hasPrefix("✘ Test run") &&
                    (line.contains(" passed after ") || line.contains(" failed after "))
            }.count
            if individual > 0 { counts.append(individual) }
            else if lines.contains(where: { $0.hasPrefix("➜ Test ") && $0.contains(" skipped") }) && counts.max() == nil {
                counts.append(0)
            }
        }
        if runner == .python, let total = counts.max(), let skipped = values(#"skipped=(\d+)"#).max() {
            counts = [max(0, total - skipped)]
        }
        if runner == .dotnet {
            if let terminal = try? NSRegularExpression(pattern: #"(?m)^[ \t]*(?:Passed|Failed)[ \t]+[A-Za-z_][A-Za-z0-9_.]*[ \t]+\[[^\r\n]{1,60}\][ \t]*$"#) {
                let terminalCount = terminal.numberOfMatches(in: text, range: ns)
                if terminalCount > 0 { counts.append(min(terminalCount, 1_000_000)) }
            }
            let passed = values(#"Passed:\s*(\d+)"#)
            let failed = values(#"Failed:\s*(\d+)"#)
            if !passed.isEmpty || !failed.isEmpty { counts = [(passed.max() ?? 0) + (failed.max() ?? 0)] }
        }
        if runner == .npm {
            let passed = values(#"(?m)^#\s+pass\s+(\d+)"#)
            let failed = values(#"(?m)^#\s+fail\s+(\d+)"#)
            if !passed.isEmpty || !failed.isEmpty { counts = [(passed.max() ?? 0) + (failed.max() ?? 0)] }
        }

        // Some test systems print a zero-count sub-suite plus another
        // successful suite. Nonzero counters win over a zero sub-summary.
        // Rust's "running N tests" announces selected tests, including ignored
        // cases, and is not a terminal receipt. Require actual pass/fail counts.
        if runner == .cargo, let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*test result:[^\r\n]*?(\d+)\s+passed;\s+(\d+)\s+failed(?:;|$)"#, options: [.caseInsensitive]) {
            let outcomes = regex.matches(in: text, range: ns).prefix(1000).compactMap { result -> Int? in
                guard let passed = Range(result.range(at: 1), in: text).flatMap({ Int(text[$0]) }),
                      let failed = Range(result.range(at: 2), in: text).flatMap({ Int(text[$0]) }), passed <= 1_000_000,
                      failed <= 1_000_000 else { return nil }
                return passed + failed
            }
            counts += outcomes
        }
        let maximum = counts.max()
        let execution: Execution
        if let maximum, maximum > 0 { execution = .positive(maximum) }
        else if maximum == 0 || explicitNone.contains(where: { text.localizedCaseInsensitiveContains($0) }) { execution = .noTests }
        else { execution = .unconfirmed }
        if runner == .maven, reviewedSource != nil, reviewedName != nil, let count = reviewedMavenNamedCount,
           (1...1000).contains(count), execution != .noTests {
            return Self(requestID: requestID, commandLine: commandLine, actualExit: actualExit, execution: .positive(count), reportBased: true)
        }
        return Self(requestID: requestID, commandLine: commandLine, actualExit: actualExit,
                    execution: CatalogCheckReceipt.execution(execution, runner: runner, sourcePath: reviewedSource?.id, name: reviewedName, output: text, javaType: reviewedSource.flatMap(CatalogJavaType.qualifiedClass(in:)), dotnetType: reviewedSource.flatMap(CatalogCSharpType.qualifiedClass(in:)), rustQualified: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogRustIdentity.qualifiedTest(in: source, method: $0) } }, swiftSuite: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogSwiftIdentity.suite(in: source, method: $0) } },
                            pythonSuite: reviewedSource.flatMap { source in reviewedName.flatMap { CatalogPythonIdentity.suite(in:source,method:$0) } },
                            pythonDigest: reviewedSource.map(CatalogPythonIdentity.sourceDigest), actualExit: actualExit))
    }
}
