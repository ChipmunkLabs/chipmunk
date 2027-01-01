import SwiftUI

/// Display and indentation preferences only. No project permission or
/// model/run authority, source content or history is stored here.
enum CodingEditorPreferences {
    static let fontSizeKey = "codingEditorFontSize.v1"
    static let lineNumbersKey = "codingEditorLineNumbers.v1"
    static let indentKey = "codingDraftIndentStyle.v1" // existing preference
    static let defaultSize = 13
    static let sizes = Array(11...18)
    static func fontSize(_ raw: Int) -> CGFloat { CGFloat(max(11, min(18, raw))) }
    static func numberWidth(_ raw: Int) -> CGFloat { max(49, ceil(fontSize(raw) * 3.65 + 5)) }
}

struct CodingWorkspaceSettings: View {
    var enabled = true
    @Environment(\.colorScheme) private var scheme
    @AppStorage(CodingSyntaxColor.storageKey) private var syntaxColors = true
    @AppStorage(CodingEditorPreferences.fontSizeKey) private var rawSize = CodingEditorPreferences.defaultSize
    @AppStorage(CodingEditorPreferences.lineNumbersKey) private var lineNumbers = true
    @AppStorage(CodingEditorPreferences.indentKey) private var indent = CodingDraftIndentStyle.four
    @State private var showingSafety = false

    private let sample = ["func example() {", "    return 42", "}"]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Source and working copies", detail: "Reading preferences are shared by Code's source panes and native working-copy editor. Changes apply immediately on this Mac without changing project bytes.") {
                WorkspaceChoice(label: "Code font size", icon: "textformat.size", values: CodingEditorPreferences.sizes,
                                selection: Binding(get: { Int(CodingEditorPreferences.fontSize(rawSize)) }, set: { rawSize = $0 }),
                                title: { "\($0) pt" })
                    .accessibilityIdentifier("code-settings-font")
                Toggle(isOn: $lineNumbers) {
                    SettingsExplanation(title: "Show line numbers", detail: "Keep the gutter or use more horizontal space. Go to Line in the reader and working-copy cursor positions remain available.")
                }.toggleStyle(.switch).accessibilityIdentifier("code-settings-line-numbers")
                Divider()
                Toggle(isOn: $syntaxColors) {
                    SettingsExplanation(title: "Show syntax colors", detail: "Bounded local lexical preview for common languages, not compiler diagnostics or a language server. Search highlights take priority.")
                }.toggleStyle(.switch).accessibilityIdentifier("code-settings-syntax")
                preview
            }
            SettingsCard(title: "Working-copy editing", detail: "The selected indentation applies to new indentation gestures; existing tabs, spaces and source line endings stay exactly as supplied.") {
                WorkspaceChoice(label: "Default indentation", icon: "text.alignleft", values: CodingDraftIndentStyle.allCases,
                                selection: $indent, title: { $0.rawValue })
                    .accessibilityIdentifier("code-settings-indent")
                Text("⌘S previews a reviewed diff. ⌘Z and ⇧⌘Z undo and redo draft changes locally; no direct source-file save.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
            SettingsCard(title: "Project checks and review") {
                CodingExecutionWarning()
                SettingsExplanation(title: "Restricted Python option", detail: "Test Navigator can offer a separate bundled restricted runtime for supported, explicitly selected unittest cases and files when the runtime is available. It does not fall back to an unrestricted command or modify the original project.")
                Button("Read check safety details…") { showingSafety = true }
                    .buttonStyle(ActionStyle(.secondary, compact: true)).accessibilityIdentifier("code-settings-check-safety")
            }
            HStack(alignment: .top) {
                Text("Display preferences never grant source access, AI disclosure, edits or check execution.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Restore defaults") {
                    rawSize = CodingEditorPreferences.defaultSize; lineNumbers = true; syntaxColors = true; indent = .four
                }.buttonStyle(ActionStyle(.secondary, compact: true))
                    .accessibilityIdentifier("code-settings-defaults")
            }
        }.disabled(!enabled)
            .sheet(isPresented: $showingSafety) { CodingExecutionSafetyView() }
    }

    private var preview: some View {
        let doc = syntaxColors ? (try? CodingSyntaxColor.tokenize(lines: sample, path: "Example.swift")) ?? .empty : .empty
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(sample.indices, id: \.self) { line in
                HStack(spacing: 8) {
                    if lineNumbers { Text("\(line + 1)").monospacedDigit().foregroundStyle(Color.readableSecondary).frame(width: 24, alignment: .trailing) }
                    Text(CodingSyntaxColor.attributed(sample[line], tokens: doc.lines[line+1] ?? [], dark: scheme == .dark, find: [], selected: nil))
                }.font(.system(size: CodingEditorPreferences.fontSize(rawSize), design: .monospaced))
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("Synthetic code appearance preview")
    }
}
