import Foundation

/// User-facing interaction choices. Unknown or old defaults safely fall back
/// to the original behavior. No account, file or model permissions are stored.
enum ComposerSendShortcut: String, CaseIterable {
    case returnKey = "Return"
    case commandReturn = "Command + Return"
    static let key = "chat.sendShortcut"

    static func load(_ preferences: UserDefaults?) -> Self {
        preferences?.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .returnKey
    }
    var help: String {
        self == .returnKey ? "Send (Return or ⌘Return) · New line (Shift-Return)"
                            : "Send (⌘Return) · New line (Return)"
    }
    /// Return always selects an open command/reference suggestion; otherwise
    /// the user's send-key choice controls whether it inserts a line break.
    func acceptsReturn(hasSuggestions: Bool) -> Bool {
        hasSuggestions || self == .returnKey
    }
}

enum ChatStartup: String, CaseIterable {
    case continueLast = "Continue last conversation"
    case newChat = "Start on a new chat"
    static let key = "chat.startup"
    static func load(_ preferences: UserDefaults?) -> Self {
        preferences?.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .continueLast
    }
}

enum ChatBehaviorDefaults {
    static let replyStyleKey = "chat.replyStyle"
    static let followKey = "chat.followLiveReply"
    static func replyStyle(_ preferences: UserDefaults?) -> ReplyStyle {
        preferences?.string(forKey: replyStyleKey).flatMap(ReplyStyle.init(rawValue:)) ?? .balanced
    }
    static func followsLiveReply(_ preferences: UserDefaults?) -> Bool {
        preferences?.object(forKey: followKey) as? Bool ?? true
    }
}
