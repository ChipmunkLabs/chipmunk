import Foundation

/// One explicit generation contract, with no automatic provider fallback.
public enum LocalGenerationContract: String, CaseIterable, Sendable {
    case plainText = "plain-text-v1"
    case appleTargetedEdits = "apple-targeted-anchor-array-v1"
    case applePythonRepair = "apple-python-repair-v1"

    public var title: String {
        switch self {
        case .plainText: return "Plain text response"
        case .appleTargetedEdits: return "Apple structured targeted edits"
        case .applePythonRepair: return "Apple Python repair"
        }
    }

    public var maximumResponseTokens: Int? {
        switch self {
        case .plainText: return nil
        case .appleTargetedEdits: return 512
        case .applePythonRepair: return 800
        }
    }

    public var localBudget: LocalInferenceBudget {
        switch self {
        case .plainText: return .unrestricted
        case .appleTargetedEdits: return .init(time: .oneMinute, output: .thirtyTwoKiB)
        case .applePythonRepair: return .init(time: .thirtySeconds, output: .eightKiB)
        }
    }

    /// The owner sees this exact fixed contract before dispatch. It is not
    /// a hidden appended assistant/system message.
    public var reviewDescription: String {
        switch self {
        case .plainText: return "The reviewed prompt and instructions are sent as plain text."
        case .applePythonRepair:
            return "Apple’s on-device model returns one Python code block for the selected file. Greedy sampling, up to 800 response tokens, 30 seconds and 8 KiB. Review the complete diff before applying. No automatic retry or fallback."
        case .appleTargetedEdits:
            return "Apple targeted-anchor array v1. Schema row: One exact selected-source anchor replacement. Do not choose new files, commands or paths. Fields: number (integer 1–5), Owner-numbered source file from the reviewed input; old (string), Exact nonempty original text occurring once in the reviewed source interval; new (string), Replacement text only. Preserve behavior outside the selected anchor. Chipmunk validates 1–12 rows and at most 12 KiB UTF-8 per snippet. Requested SDK cap: 512 response tokens; the local client additionally limits 1 minute and 32 KiB output (configured lower limits still apply). No automatic text/provider fallback, new file, path, command, or write authority. This restricts response shape, not code correctness. The same exact local anchor, diff review and verification checks apply."
        }
    }
}
