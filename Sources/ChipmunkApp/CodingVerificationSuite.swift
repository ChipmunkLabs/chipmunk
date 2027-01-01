import Foundation

/// A named runner and filter, never arbitrary argv. This small recipe can be
/// saved for later review; it grants no permission and is not executable by
/// itself. All commands are regenerated inside the selected project scope.
struct CodingVerificationSpec: Codable, Hashable {
    var runnerName: String
    var filter: String
    var declaration: CodingGuidedDeclaration?

    init(runner: ProjectCheck, filter: String, declaration: CodingGuidedDeclaration? = nil) {
        self.runnerName = runner.rawValue
        self.filter = filter
        self.declaration = declaration
    }

    var runner: ProjectCheck? { ProjectCheck(rawValue: runnerName) }
    var isQualityCheck: Bool { runner?.isQualityCheck == true }
    var label: String { isQualityCheck ? runnerName + " · non-test check" : declaration.map { $0.label + " · source-bound" } ?? runnerName + " / " + filter }
    var valid: Bool {
        if isQualityCheck { return filter.isEmpty && declaration == nil }
        if let declaration, (!declaration.valid || declaration.runnerName != runnerName || declaration.name != filter) { return false }
        return runner?.supportsFilter == true && (1...128).contains(filter.utf8.count) &&
        filter.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    var qualityExecution: CodingWorkflowEvidence.TestExecution? {
        guard isQualityCheck else { return nil }
        return runner == .swiftBuild || runner == .dotnetBuild ? .buildOnly : .qualityOnly
    }

    func process(in root: ProjectFolderScope) -> ProjectProcess? {
        guard valid else { return nil }
        guard let runner else { return nil }
        if let declaration {
            guard let file = declaration.source(in: root, runner: runner, filter: filter) else { return nil }
            return runner.catalogProcess(in: root, filter: filter, source: file)
        }
        return runner.process(in: root, filter: isQualityCheck ? nil : filter)
    }
    func accepts(_ execution: CodingWorkflowEvidence.TestExecution?) -> Bool {
        if let qualityExecution { return execution == qualityExecution }
        if execution == .reviewedSourceChanged { return declaration != nil }
        return execution != .qualityOnly && execution != .buildOnly
    }
    func confirms(status: Int32?, execution: CodingWorkflowEvidence.TestExecution?) -> Bool {
        guard status == 0 else { return false }
        if let qualityExecution { return execution == qualityExecution }
        if case .positive(let count)? = execution { return count > 0 }
        return false
    }
}

/// Exact immutable command snapshot taken when the user reviews the setup.
/// The command is checked again at dispatch and on receipt. The ordinary
/// ProjectActions request/one-shot approval remains the only execution path.
struct CodingVerificationCheck {
    let spec: CodingVerificationSpec
    let command: ProjectProcess

    init(_ spec: CodingVerificationSpec, in root: ProjectFolderScope) throws {
        guard let command = spec.process(in: root),
              ProjectCheck.permits(command, in: root) else {
            throw ProjectProblem("Choose an available named check with a plain filter, or a fixed non-test check without a filter: \(spec.label).")
        }
        self.spec = spec
        self.command = command
    }

    func validate(in root: ProjectFolderScope) throws {
        let fresh = try Self(spec, in: root)
        guard Self.sameCommand(command, fresh.command) else {
            throw ProjectProblem("The reviewed check command or wrapper changed: \(spec.label). Start a fresh reviewed setup.")
        }
    }

    func receiptMatches(_ evidence: CodingWorkflowEvidence) -> Bool {
        evidence.command == command.commandLine && spec.accepts(evidence.execution)
    }

    func confirms(_ evidence: CodingWorkflowEvidence?) -> Bool {
        guard let evidence, receiptMatches(evidence) else { return false }
        return spec.confirms(status: evidence.status, execution: evidence.execution)
    }

    static func sameCommand(_ lhs: ProjectProcess, _ rhs: ProjectProcess) -> Bool {
        guard lhs.reviewedCheckName == rhs.reviewedCheckName else { return false }
        switch (lhs.reviewedCheckSource, rhs.reviewedCheckSource) {
        case (nil, nil): break
        case let (left?, right?): guard left.sameVersion(as: right) else { return false }
        default: return false
        }
        return sameInvocation(lhs, rhs)
    }

    static func sameInvocation(_ lhs: ProjectProcess, _ rhs: ProjectProcess) -> Bool {
        lhs.directory == rhs.directory && lhs.executable == rhs.executable &&
        lhs.arguments == rhs.arguments && lhs.timeout == rhs.timeout && lhs.byteLimit == rhs.byteLimit &&
        lhs.javaHome == rhs.javaHome && lhs.offlineGo == rhs.offlineGo && lhs.git == rhs.git &&
        lhs.gitMetadataIdentity == rhs.gitMetadataIdentity && lhs.sameWrapper(as: rhs) &&
        lhs.projectScope == rhs.projectScope && lhs.commandLine == rhs.commandLine
    }
}

/// The primary named check reproduces the task and drives repair. Up to three
/// additional named checks guard against regressions after the primary passes.
/// A check with zero tests, no receipt, or failed exit blocks further dispatch.
struct CodingVerificationSuite {
    static let maxAdditional = 3
    let primary: CodingVerificationCheck
    let additional: [CodingVerificationCheck]

    init(primary: CodingVerificationSpec, additional specs: [CodingVerificationSpec], in root: ProjectFolderScope) throws {
        guard Self.validSetup(primary: primary, additional: specs) else {
            throw ProjectProblem("Choose a primary named test and up to three distinct additional named or fixed non-test checks.")
        }
        self.primary = try CodingVerificationCheck(primary, in: root)
        additional = try specs.map { try CodingVerificationCheck($0, in: root) }
        // Guard against distinct recipes resolving to the exact same argv.
        let checks = [self.primary] + additional
        for (i, check) in checks.enumerated() where checks.prefix(i).contains(where: { CodingVerificationCheck.sameCommand(check.command, $0.command) }) {
            throw ProjectProblem("Every reviewed check must resolve to a different exact command.")
        }
    }

    static func validSetup(primary: CodingVerificationSpec, additional: [CodingVerificationSpec]) -> Bool {
        primary.valid && !primary.isQualityCheck && additional.count <= maxAdditional && additional.allSatisfy(\.valid) &&
        Set([primary] + additional).count == additional.count + 1
    }

    func validate(in root: ProjectFolderScope) throws {
        try primary.validate(in: root)
        for check in additional { try check.validate(in: root) }
    }

    func samePlan(as other: Self) -> Bool {
        primary.spec == other.primary.spec && CodingVerificationCheck.sameCommand(primary.command, other.primary.command) &&
        additional.count == other.additional.count && zip(additional, other.additional).allSatisfy {
            $0.0.spec == $0.1.spec && CodingVerificationCheck.sameCommand($0.0.command, $0.1.command)
        }
    }

    struct Result: Equatable {
        let evidence: CodingWorkflowEvidence?
        let reason: String

        var confirmedSuccess: Bool { evidence?.confirmedSuccess == true || evidence?.confirmedQuality == true }
        var knownFailure: Bool {
            evidence.map { $0.status != 0 && !$0.blocksRepair } == true
        }
        var summary: String {
            evidence?.verificationSummary ?? (reason.isEmpty ? "No terminal receipt was confirmed." : reason)
        }
    }

    /// Every result, including interrupted or zero-match, occupies its exact
    /// slot. No subsequent check may start without a positive receipt for all
    /// preceding checks and the primary verification on these same sources.
    func nextIndex(primary result: CodingWorkflowEvidence?, after completed: [Result]) -> Int? {
        guard result?.command == primary.command.commandLine, result?.confirmedSuccess == true,
              completed.count < additional.count,
              zip(completed, additional).allSatisfy({ $0.1.confirms($0.0.evidence) }) else { return nil }
        return completed.count
    }

    var declarationPaths: Set<String> { Set(([primary] + additional).compactMap { $0.spec.declaration?.path }) }
    var hasQualityChecks: Bool { additional.contains { $0.spec.isQualityCheck } }

    func confirmed(primary result: CodingWorkflowEvidence?, additional completed: [Result]) -> Bool {
        result?.command == primary.command.commandLine && result?.confirmedSuccess == true &&
        completed.count == additional.count && zip(completed, additional).allSatisfy {
            $0.1.confirms($0.0.evidence)
        }
    }
}
