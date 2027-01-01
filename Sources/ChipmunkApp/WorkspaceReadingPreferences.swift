import SwiftUI

/// Device-local presentation choices. Never alter saved text, prompt
/// context, math source, model selection, or linked-device content.
enum WorkspaceReadingSize: String, CaseIterable {
    case compact = "Compact", standard = "Standard", large = "Large", extraLarge = "Extra large"
    static let key = "workspace.readingSize.v1"
    var pointSize: CGFloat {
        switch self { case .compact: return 13; case .standard: return 15; case .large: return 18; case .extraLarge: return 21 }
    }
    var scale: CGFloat { pointSize / 15 }
    var lineSpacing: CGFloat { 3 * scale }
    var summary: String { "\(Int(pointSize)) pt conversation text" }
}

enum WorkspaceReadingWidth: String, CaseIterable {
    case narrow = "Focused", standard = "Standard", wide = "Wide"
    static let key = "workspace.readingWidth.v1"
    var column: CGFloat {
        switch self { case .narrow: return 630; case .standard: return 760; case .wide: return 1000 }
    }
    var userBubble: CGFloat {
        switch self { case .narrow: return 465; case .standard: return 560; case .wide: return 730 }
    }
    var teamColumn: CGFloat {
        switch self { case .narrow: return 600; case .standard: return 710; case .wide: return 930 }
    }
    var summary: String { self == .wide ? "More room for code and comparison" : self == .narrow ? "Shorter lines for focused reading" : "Balanced reading and workspace width" }
}
