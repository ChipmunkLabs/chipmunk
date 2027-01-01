import Foundation

/// Portable history for display only. It contains no path, goal,
/// test filter, command, source, output, error text, date, UUID or permission.
/// It is historical self-reported evidence, without a signature.
struct CodingPortableReceipt: Codable, Sendable, Equatable {
    enum Purpose: String, Codable, Sendable {
        case namedTest, buildOnly, qualityOnly
    }
    enum Observation: String, Codable, Sendable {
        case notRun, receiptUnconfirmed, testsObserved, noTests, testCountUnconfirmed, buildOnly, qualityOnly, reviewedSourceChanged
    }
    struct Check: Codable, Sendable, Equatable {
        let runner: String
        let purpose: Purpose
        let sourceBound: Bool
        let observation: Observation
        let actualExit: Int32?
        let observedCount: Int?
        let confirmed: Bool
    }
    struct Round: Codable, Sendable, Equatable {
        let number: Int
        let input: Check?
        let editedFileCount: Int
        let editObserved: Bool
        let primary: Check
        let additional: [Check]
        let suiteConfirmed: Bool
    }

    let schemaVersion: Int
    let kind: String
    let historical: Bool
    let attested: Bool
    let verificationOnly: Bool
    let editableFileCount: Int
    let protectedFileCount: Int
    let selectedSourceCount: Int
    let rounds: [Round]

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }
}

/// Parse only Chipmunk's ordered Minimal JSON. This validates structure and
/// consistency for display. It cannot authenticate the author or the run.
extension CodingPortableReceipt {
    static let maximumBytes = 32 * 1024

    static func read(_ text: String) -> Self? {
        guard text.utf8.count <= maximumBytes, let receipt = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)),
              receipt.valid, let canonical = try? receipt.json() else { return nil }
        // Reject extra, omitted or duplicate keys, noncanonical numbers and
        // free text. Accept indentation changes and differences in line endings.
        func tokens(_ value: String) -> [UInt8] {
            // All valid field values have already been checked against fixed
            // enums, numeric ranges and exact strings.
            value.utf8.filter { ![9, 10, 13, 32].contains($0) }
        }
        return tokens(canonical) == tokens(text) ? receipt : nil
    }

    private var valid: Bool {
        guard kind == "chipmunk.workflow.receipt", schemaVersion == 1, historical && !attested,
              (1...5).contains(selectedSourceCount), (0...4).contains(protectedFileCount),
              editableFileCount == (verificationOnly ? 0 : selectedSourceCount),
              (1...4).contains(rounds.count), !verificationOnly || rounds.count == 1,
              let first = rounds.first, first.additional.count <= 3 else { return false }
        for (index, round) in rounds.enumerated() {
            guard round.number == index + 1, round.primary.valid, round.primary.purpose == .namedTest,
                  round.primary.sameRole(as: first.primary), round.additional.count == first.additional.count,
                  (0...editableFileCount).contains(round.editedFileCount),
                  !round.editObserved || round.editedFileCount > 0,
                  verificationOnly || round.editObserved || round.primary.observation == .notRun,
                  round.suiteConfirmed == ((verificationOnly || round.editObserved) && round.primary.confirmed
                                            && round.additional.allSatisfy(\.confirmed)) else { return false }
            if verificationOnly {
                guard round.input == nil else { return false }
            } else if let input = round.input {
                guard input.valid else { return false }
                if index == 0 {
                    guard first.primary.sameRole(as: input) else { return false }
                } else {
                    let previous = rounds[index - 1]
                    guard let code = input.actualExit, code != 0,
                          ([previous.primary] + previous.additional).contains(input) else { return false }
                }
            } else if index > 0 || round.editedFileCount > 0 { return false }
            var runnable = round.primary.confirmed
            for (check, initial) in zip(round.additional, first.additional) {
                guard check.valid, check.sameRole(as: initial),
                      runnable || check.observation == .notRun else { return false }
                runnable = runnable && check.confirmed
            }
        }
        return true
    }
}

private extension CodingPortableReceipt.Check {
    func sameRole(as other: Self) -> Bool {
        runner == other.runner && sourceBound == other.sourceBound && purpose == other.purpose
    }

    var valid: Bool {
        guard let known = SyncCodingCheckEvidence.Runner(rawValue: runner), known != .other else { return false }
        switch known {
        case .swiftBuild, .dotnetBuild: guard purpose == .buildOnly && !sourceBound else { return false }
        case .rustCheck, .rustClippy, .goVet: guard purpose == .qualityOnly && !sourceBound else { return false }
        default: guard purpose == .namedTest else { return false }
        }
        switch observation {
        case .notRun, .receiptUnconfirmed:
            return actualExit == nil && observedCount == nil && !confirmed
        case .testsObserved:
            guard let observedCount, (1...1_000_000).contains(observedCount), purpose == .namedTest else { return false }
        case .noTests, .testCountUnconfirmed, .reviewedSourceChanged:
            return purpose == .namedTest && actualExit != nil && observedCount == nil && !confirmed &&
                (observation != .reviewedSourceChanged || sourceBound)
        case .buildOnly: guard purpose == .buildOnly, observedCount == nil else { return false }
        case .qualityOnly: guard purpose == .qualityOnly, observedCount == nil else { return false }
        }
        return actualExit != nil && confirmed == (actualExit == 0)
    }
}
