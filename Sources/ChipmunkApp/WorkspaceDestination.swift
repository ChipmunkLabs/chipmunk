import Foundation
import ChipmunkCore

struct ChatArtifact: Identifiable {
    let id: String
    let language: String
    let code: String

    static func extract(from messages: [ChatMessage]) -> [Self] {
        messages.filter { $0.role == .assistant && $0.state == .complete }.flatMap { message in
            MarkdownParseCache.blocks(for: message.content).enumerated().compactMap { index, block in
                guard case let .codeBlock(language, code) = block, !code.isEmpty else { return nil }
                return Self(id: "\(message.id)-\(index)", language: language ?? "Code", code: code)
            }
        }
    }
}
