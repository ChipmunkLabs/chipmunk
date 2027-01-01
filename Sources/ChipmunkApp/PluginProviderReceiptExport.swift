import CryptoKit
import Foundation

/// Portable metadata only. The exported schema deliberately has no project
/// or operation IDs, provider account/recipient/target, body or remote receipt.
struct PluginProviderReceiptExport: Equatable, Sendable {
    struct Row: Encodable, Sendable {
        let action: String
        let adapterRevision: Int
        let writeContractRevision: Int
        let approvedAt: String
        let dispatchAt: String?
        let finishedAt: String
        let outcome: String
    }
    private struct Document: Encodable {
        let format = "chipmunk-provider-write-receipts"
        let version = 1
        let records: [Row]
    }
    let bytes: Data
    var fingerprint: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static let limit = 128 * 1024

    init(records: [PluginProviderWriteRecord]) throws {
        guard (1...200).contains(records.count), records.allSatisfy({ $0.valid && $0.state.terminal && $0.finishedAt != nil })
        else { throw PluginProviderReceiptExportProblem.stale }
        let date = ISO8601DateFormatter(); date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rows = try records.map { record -> Row in
            guard let finished = record.finishedAt else { throw PluginProviderReceiptExportProblem.stale }
            return Row(action: record.action.rawValue, adapterRevision: record.pluginManifestRevision,
                       writeContractRevision: record.writeContractRevision, approvedAt: date.string(from: record.approvedAt),
                       dispatchAt: record.dispatchAt.map(date.string(from:)), finishedAt: date.string(from: finished), outcome: record.state.rawValue)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(Document(records: rows))
        guard data.count <= Self.limit else { throw PluginProviderReceiptExportProblem.stale }
        bytes = data
    }
}

struct PluginProviderReceiptExportReview: Identifiable, Equatable, Sendable {
    let id = UUID()
    let project: UUID
    let selected: Set<UUID>
    // Retain exact source metadata only in memory to reject any stale selection,
    // even when two dates have the same rendered millisecond.
    let source: [PluginProviderWriteRecord]
    let export: PluginProviderReceiptExport
    let expires = Date().addingTimeInterval(300)
}

typealias PluginProviderReceiptExportProblem = ReviewedPrivateExportIssue

typealias PluginProviderReceiptExportDestination = ReviewedPrivateExportDestination

extension ReviewedPrivateExportDestination {
    static func prepare(_ url: URL, export: PluginProviderReceiptExport) throws -> Self {
        try prepare(url, bytes: export.bytes, fileExtension: "json", limit: PluginProviderReceiptExport.limit)
    }
    func publish(_ export: PluginProviderReceiptExport) throws { try publish(export.bytes) }
}
