import Foundation
import ChipmunkCore

/// Both the native editor and the token range use UTF-16 offsets. Only
/// complete the word at the insertion point, never the end of another line.
struct ShortcutToken: Equatable {
    enum Kind: String { case reference = "@", command = "/" }
    let kind: Kind
    let query: String
    let range: NSRange

    static func find(in text: String, selection: NSRange) -> Self? {
        guard selection.length == 0, selection.location != NSNotFound,
              let cursor = Range(selection, in: text)?.lowerBound else { return nil }
        let prefix = text[..<cursor]
        let line = prefix.suffix(from: prefix.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex)
        guard !line.drop(while: \.isWhitespace).hasPrefix(">"),
              let start = line.lastIndex(where: { $0 == "@" || $0 == "/" }),
              let kind = Kind(rawValue: String(line[start])) else { return nil }
        let before = line[..<start]
        if kind == .command {
            guard before.allSatisfy(\.isWhitespace) else { return nil }
        } else if let previous = before.last, !previous.isWhitespace && !"([{\"".contains(previous) {
            return nil
        }
        let query = line[line.index(after: start)...]
        guard query.count <= 80, query.allSatisfy({ $0.isNumber || $0.isLetter || "_-.".contains($0) }),
              cursor == text.endIndex || text[cursor].isWhitespace || ")]},!?\"".contains(text[cursor])
        else { return nil }
        if prefix.contains("\u{60}") {
            let fence = String(repeating: "\u{60}", count: 3)
            if String(prefix).components(separatedBy: fence).count.isMultiple(of: 2) { return nil }
        }
        return Self(kind: kind, query: String(query), range: NSRange(start..<cursor, in: text))
    }

    func replacing(in text: String, with value: String) -> (String, Int)? {
        guard let span = Range(range, in: text), text[span] == kind.rawValue + query else { return nil }
        let result = text.replacingCharacters(in: span, with: value)
        return (result, range.location + value.utf16.count)
    }
}

enum WorkspaceCommand: String, CaseIterable {
    case review, compare, artifact, schedule, chip, team, chat, new, plugins, settings, models, code, search, find, mac, scratch, stats, activity
    case explain, plan, tests, fix, summarize, rewrite

    var info: (icon: String, title: String, detail: String) {
        switch self {
        case .review: return ("arrow.triangle.pull", "Code Review", "Inspect a GitHub PR or a patch")
        case .code: return ("chevron.left.forwardslash.chevron.right", "Code", "Browse project files and Git changes")
        case .compare: return ("rectangle.split.2x1", "Compare text", "View a line-by-line diff")
        case .artifact: return ("square.on.square", "Artifacts", "Write, edit and restore versions")
        case .schedule: return ("calendar.badge.clock", "Schedule", "Manage local tasks and results")
        case .chip: return ("bubble.left.and.bubble.right", "Chip", "Open a temporary conversation")
        case .team: return ("person.2", "MiniChips", "Work with your team")
        case .chat: return ("bubble.left", "Chat", "Go to your current chat")
        case .new: return ("square.and.pencil", "New chat", "Start a conversation")
        case .scratch: return ("pencil.and.outline", "Scratchpad", "Edit a selection by voice or text")
        case .mac: return ("laptopcomputer", "Mac Link", "Pair a Mac and continue a chat or edit an artifact")
        case .search: return ("globe", "Search the web", "Review a query in Brave Search")
        case .find: return ("magnifyingglass", "Search workspace", "Find saved chats, artifacts, team rooms and tasks locally")
        case .plugins: return ("puzzlepiece", "Plugins", "Connect apps and search")
        case .settings: return ("gearshape", "Settings", "General, appearance, usage and privacy")
        case .models: return ("cpu", "Model settings", "Connect Apple Intelligence or a local server")
        case .stats: return ("chart.bar.xaxis", "Stats", "Usage and Chipmunk request limits")
        case .activity: return ("waveform.path", "Activity", "Review pending work and local receipts")
        case .explain: return ("lightbulb", "Explain", "Teach with an example")
        case .plan: return ("list.number", "Plan", "Break a goal into steps")
        case .tests: return ("checkmark.diamond", "Write tests", "Cover the important edge cases")
        case .fix: return ("wrench.and.screwdriver", "Fix a bug", "Draft a minimal patch")
        case .summarize: return ("text.alignleft", "Summarize", "Pull out key points and actions")
        case .rewrite: return ("pencil.line", "Rewrite", "Improve clarity and tone")
        }
    }

    /// These commands prepare editable instructions. Choosing one never sends.
    var template: String? {
        switch self {
        case .explain: return "Explain this in plain language with a worked example.\n\n"
        case .plan: return "Make a step-by-step plan. Include risks and how to verify each step.\n\n"
        case .tests: return "Write focused tests for this code. Include edge cases and explain what each test protects.\n\n"
        case .fix: return "Find the root cause, propose a minimal unified diff and include a regression test.\n\n"
        case .summarize: return "Summarize the key points, open questions and next actions.\n\n"
        case .rewrite: return "Rewrite this clearly and concisely while keeping my meaning and tone.\n\n"
        default: return nil
        }
    }

    static func typed(in draft: String) -> Self? {
        guard draft.first == "/", let word = draft.dropFirst().split(maxSplits: 1, omittingEmptySubsequences: false,
                                                                     whereSeparator: \.isWhitespace).first else { return nil }
        return Self(rawValue: word.lowercased())
    }
}

struct ShortcutChoice: Identifiable {
    enum Action: Hashable {
        case command(WorkspaceCommand), file, artifact(UUID), plugin(WorkspacePlugin), member(UUID), changes, answer
    }
    let id: Action
    let icon: String
    let title: String
    let detail: String
    var keywords = ""

    static func commands(palette: Bool) -> [Self] {
        WorkspaceCommand.allCases.map { action in
            let info = action.info
            return Self(id: .command(action), icon: info.icon, title: palette ? info.title : "/" + action.rawValue,
                        detail: info.detail, keywords: action.rawValue + " " + info.title)
        }
    }

    @MainActor static func references(model: ChatViewModel, team: Bool) -> [Self] {
        var rows = [Self]()
        if !team || model.miniChips.direct == nil {
            rows += model.miniChips.members.map {
                Self(id: .member($0.id), icon: $0.badge.rawValue, title: "@" + $0.name,
                     detail: team ? $0.role : "Copy draft to MiniChips · \($0.role)", keywords: "team")
            }
        }
        rows.append(Self(id: .file, icon: "doc.badge.plus", title: "File…", detail: "Preview text, PDF, or screenshot text"))
        if !model.codeReview.visibleText.isEmpty {
            rows.append(Self(id: .changes, icon: "rectangle.split.2x1", title: "Current diff",
                             detail: model.codeReview.selectedFile?.path ?? model.codeReview.title, keywords: "review changes"))
        }
        if !team && model.lastCompleteAnswer != nil {
            rows.append(Self(id: .answer, icon: "text.bubble", title: "Last reply", detail: "Quote the latest response in this chat"))
        }
        rows += model.artifacts.items.sorted { $0.modified > $1.modified }.map {
            Self(id: .artifact($0.id), icon: $0.kind.symbol, title: $0.displayTitle,
                 detail: "Artifact · " + $0.kind.rawValue, keywords: "artifact " + $0.language)
        }
        rows += WorkspacePlugin.allCases.map {
            Self(id: .plugin($0), icon: $0.symbol, title: $0.name,
                 detail: model.plugins.enabled.contains($0) ? $0.summary : "Connect \($0.name)…", keywords: "plugin")
        }
        return rows
    }

    static func filtered(_ rows: [Self], by query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return rows }
        var matches = [[Self]](repeating: [], count: 3)
        for row in rows {
            let name = row.title.lowercased().drop(while: { $0 == "@" || $0 == "/" })
            if name == term { matches[0].append(row) }
            else if name.hasPrefix(term) { matches[1].append(row) }
            else if name.contains(term) || row.keywords.localizedCaseInsensitiveContains(term) { matches[2].append(row) }
        }
        return matches.flatMap { $0 }
    }
}

extension ChatViewModel {
    var lastCompleteAnswer: String? {
        current?.messages.last { $0.role == .assistant && $0.state == .complete }?.content
    }

    func appendToChat(_ text: String) {
        guard !resetting, !isStreaming, !text.isEmpty else { return }
        draftPrompt += (draftPrompt.isEmpty ? "" : "\n\n") + text
        requestComposerFocus()
    }

    @discardableResult func stageMention(_ id: UUID, draft: String) -> Bool {
        guard !resetting, !miniChips.loadFailed, miniChips.members.contains(where: { $0.id == id }) else { return false }
        miniChips.select(MiniChipArchive.teamID)
        miniChips.draft += (miniChips.draft.isEmpty ? "" : "\n\n") + draft
        return true
    }
}

extension WorkspaceRouter {
    func perform(_ action: WorkspaceCommand, model: ChatViewModel) {
        guard !model.resetting, !model.changingProvider else { return }
        switch action {
        case .review: open(.review, model: model)
        case .code: open(.code, model: model)
        case .compare:
            let review = model.codeReview
            if !review.loading, !review.reviewing, review.patch == nil { review.source = .compare }
            open(.review, model: model)
        case .artifact: open(.artifacts, model: model)
        case .schedule: open(.schedule, model: model)
        case .chip: open(.chip, model: model)
        case .team: open(.miniChips, model: model)
        case .chat: open(.chat, model: model); model.requestComposerFocus()
        case .new: newChat(model: model)
        case .scratch: open(.scratch, model: model)
        case .mac: open(.macLink, model: model)
        case .search: showingWebSearch = true
        case .find: showingWorkspaceSearch = true
        case .plugins: open(.plugins, model: model)
        case .settings: open(.settings, model: model)
        case .models: openSettings(.api, model: model)
        case .stats: open(.stats, model: model)
        case .activity: open(.activity, model: model)
        default:
            guard let text = action.template, !model.isStreaming else { return }
            model.appendToChat(text)
            open(.chat, model: model)
        }
    }
}
