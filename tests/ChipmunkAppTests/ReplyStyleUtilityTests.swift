import Foundation
import Testing
import ChipmunkCore
@testable import ChipmunkApp

/// Opt-in, offline comparison. The ordinary suite never invokes a model.
/// Each trial is a fresh one-turn context on the same Apple model.
@MainActor
struct ReplyStyleUtilityTests {
    private struct Trial {
        let name: String
        let prompt: String
        let style: ReplyStyle
        let markers: [(String, [String])]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIPMUNK_REPLY_STYLE_LIVE"] == "1"))
    func compareDefaultStyleAndEditablePromptOnDevice() async throws {
        try #require(AppleOnDevice.available)
        let client = OMLXClient(endpoint: .onDevice)
        let trials: [Trial] = [
            .init(name: "concise utility",
                  prompt: "What is the difference between RAM and disk storage, and when does each matter?",
                  style: .concise,
                  markers: [("RAM temporary", ["temporary", "volatile", "loses", "power off"]),
                            ("disk persistent", ["persistent", "permanent", "long-term", "non-volatile", "retains", "power off"]),
                            ("performance", ["fast", "speed", "performance", "multitask"]),
                            ("storage use", ["files", "applications", "documents", "save"])]),
            .init(name: "explain utility",
                  prompt: "Why does a Python function with a mutable default list keep earlier values between calls, and what is a safe way to fix it?",
                  style: .explain,
                  markers: [("evaluated once", ["once", "definition time", "when the function is defined"]),
                            ("shared mutable state", ["shared", "same list", "same object", "reuse"]),
                            ("None sentinel", ["none"]),
                            ("concrete example", ["append", "example", "def "])])
        ]
        for trial in trials {
            let explicitInstruction = trial.style == .explain
                ? try #require(WorkspaceCommand.explain.template)
                : try #require(trial.style.instructions) + "\n\n"
            let variants: [(String, String, String?)] = [
                ("default", trial.prompt, nil),
                ("system instructions", trial.prompt, trial.style.instructions),
                ("editable prompt", explicitInstruction + trial.prompt, nil)
            ]
            for (variant, prompt, instructions) in variants {
                let began = ProcessInfo.processInfo.systemUptime
                let result = try await client.streamChat(
                    model: AppleOnDevice.modelID,
                    messages: [.init(position: 1, role: .user, content: prompt, state: .complete)],
                    systemPrompt: instructions, onDelta: { _ in }
                )
                let elapsed = ProcessInfo.processInfo.systemUptime - began
                try #require(result.completed && result.malformed == 0 && !result.fullText.isEmpty)
                let text = result.fullText.lowercased()
                let markers = trial.markers.map { marker in
                    let found = marker.1.contains { text.contains($0) }
                    return "\(marker.0)=\(found ? "present" : "absent")"
                }
                let words = result.fullText.split(whereSeparator: \.isWhitespace).count
                print("""
                REPLY UTILITY | \(trial.name) | \(variant)
                words=\(words) inputTokens=\(result.inputTokens.map(String.init) ?? "unreported") outputTokens=\(result.outputTokens.map(String.init) ?? "unreported") elapsed=\(String(format: "%.2f", elapsed))s
                Surface markers (not correctness grading): \(markers.joined(separator: ", "))
                \(result.fullText)
                END REPLY UTILITY
                """)
            }
        }
        // Content is printed for comparative human review, not forced into a
        // brittle pass/fail syntax. One sample per variant is not model proof.
    }
}
