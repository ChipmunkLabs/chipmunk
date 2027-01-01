import Foundation

#if canImport(FoundationModels)
import FoundationModels
@available(macOS 26.0, *)
@Generable(description: "One exact selected-source anchor replacement. Do not choose new files, commands or paths.")
private struct AppleTargetedEditRow {
    @Guide(description: "Owner-numbered source file from the reviewed input", .range(1...5))
    var number: Int
    @Guide(description: "Exact nonempty original text occurring once in the reviewed source interval")
    var old: String
    @Guide(description: "Replacement text only. Preserve behavior outside the selected anchor.")
    var new: String
}
private struct AppleTargetedEditJSON: Encodable {
    let number: Int; let old: String; let new: String
}
@available(macOS 26.0, *)
enum AppleTargetedEditContract {
    static func respond(session: LanguageModelSession, prompt: String, responseTokens: Int) async throws -> String {
        guard responseTokens == LocalGenerationContract.appleTargetedEdits.maximumResponseTokens else { throw AppleOnDevice.Issue.structuredRejected }
        let response = try await session.respond(to: prompt, generating: [AppleTargetedEditRow].self,
            includeSchemaInPrompt: false, options: GenerationOptions(maximumResponseTokens: responseTokens))
        try Task.checkCancellation()
        let rows = response.content
        guard (1...12).contains(rows.count), rows.allSatisfy({
            (1...5).contains($0.number) && !$0.old.isEmpty && !$0.old.utf8.elementsEqual($0.new.utf8) &&
            $0.old.utf8.count <= 12 * 1024 && $0.new.utf8.count <= 12 * 1024
        }), rows.reduce(0, { $0 + $1.old.utf8.count + $1.new.utf8.count }) <= 128 * 1024 else {
            throw AppleOnDevice.Issue.structuredRejected
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(rows.map { AppleTargetedEditJSON(number: $0.number, old: $0.old, new: $0.new) })
        guard data.count <= 128 * 1024 else { throw AppleOnDevice.Issue.structuredRejected }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
