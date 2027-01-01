import Foundation
@testable import ChipmunkApp

/// Thread-safe synthetic transport witness. A mutation consumes exactly one
/// prior explicit gate signal; read-only HTTP is not counted as mutation.
final class TestProviderMutationWitness: @unchecked Sendable {
    private let lock = NSLock()
    private var opens = 0
    private var mutations = 0
    var openCount: Int { lock.withLock { opens } }
    var mutationCount: Int { lock.withLock { mutations } }
    func open() { lock.withLock { opens += 1 } }
    func consume() throws {
        try lock.withLock {
            guard mutations < opens else { throw PluginIssue("Synthetic adapter reached mutation without the explicit gate.") }
            mutations += 1
        }
    }
}
