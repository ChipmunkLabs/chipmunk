import Foundation
import SwiftUI

/// An owner-authored text recipe. It never runs directly, grants permissions,
/// adds hidden instructions, or stores variable values.
struct PromptTemplate: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var body: String

    static let maxCount = 64
    static let maxBodyBytes = 16_384
    static let maxVariables = 8
    static let maxValueBytes = 8_192
    static let maxOutputBytes = 65_536

    enum Issue: String, LocalizedError {
        case invalid = "Give the prompt a unique name and nonempty text (up to 16 KB and 8 variables)."
        case missing = "Fill every variable before inserting this prompt."
        case tooLarge = "A value or the completed prompt is too large."
        case changed = "This draft or saved prompt changed. Reopen Saved prompts to choose the current version."
        case command = "Start with ordinary prompt text rather than a slash command."
        var errorDescription: String? { rawValue }
    }

    private static let pattern = try! NSRegularExpression(pattern: #"\{\{([a-zA-Z][a-zA-Z0-9_]{0,23})\}\}"#)

    private var matches: [(span: Range<String.Index>, name: String)] {
        Self.pattern.matches(in: body, range: NSRange(body.startIndex..<body.endIndex, in: body)).compactMap {
            guard let span = Range($0.range, in: body), let name = Range($0.range(at: 1), in: body)
            else { return nil }
            return (span, String(body[name]))
        }
    }

    var variables: [String] {
        var seen = Set<String>()
        return matches.compactMap { seen.insert($0.name).inserted ? $0.name : nil }
    }

    var key: String {
        name.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    var valid: Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && name.count <= 80 && name.utf8.count <= 256
            && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && body.utf8.count <= Self.maxBodyBytes && variables.count <= Self.maxVariables
    }

    func render(values: [String: String]) throws -> String {
        guard valid else { throw Issue.invalid }
        let names = variables
        guard Set(values.keys) == Set(names), names.allSatisfy({
            guard let value = values[$0] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw Issue.missing }
        guard values.values.allSatisfy({ $0.utf8.count <= Self.maxValueBytes }) else { throw Issue.tooLarge }

        // Build directly from the original source ranges: values are literal,
        // not searched for more placeholders, and cannot alter the recipe.
        var result = ""
        var offset = body.startIndex
        for match in matches {
            result += String(body[offset..<match.span.lowerBound])
            result += values[match.name] ?? ""
            guard result.utf8.count <= Self.maxOutputBytes else { throw Issue.tooLarge }
            offset = match.span.upperBound
        }
        result += String(body[offset...])
        guard result.utf8.count <= Self.maxOutputBytes else { throw Issue.tooLarge }
        return result
    }

    func inserting(values: [String: String], into draft: String) throws -> String {
        let rendered = try render(values: values)
        let result = draft + (draft.isEmpty ? "" : "\n\n") + rendered
        guard result.utf8.count <= Self.maxOutputBytes else { throw Issue.tooLarge }
        guard WorkspaceCommand.typed(in: result) == nil else { throw Issue.command }
        return result
    }
}

struct PromptTemplatesSheet: View {
    @ObservedObject var history: ChatHistory
    let draft: String
    var libraries: LibraryLocations? = nil
    let insert: (PromptTemplate, [String: String]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected: PromptTemplate?
    @State private var editing = false
    @State private var name = ""
    @State private var bodyText = ""
    @State private var values: [String: String] = [:]
    @State private var issue: String?
    @State private var deleting = false

    private var visible: [PromptTemplate] {
        history.index.templates.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var candidate: PromptTemplate {
        PromptTemplate(id: selected?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), body: bodyText)
    }

    private var preview: String? {
        guard let selected else { return nil }
        return try? selected.render(values: values.filter { selected.variables.contains($0.key) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Saved prompts").font(.title2.bold())
                    Text("Reusable text and imported skill recipes. Preview and insert into your draft; nothing is sent.").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                PromptRecipeTransferMenu(history: history, libraries: libraries)
                    .disabled(editing)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    TextField("Search prompts", text: $query)
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(visible) { item in
                                Button {
                                    selected = item
                                    editing = false
                                    values = [:]
                                    issue = nil
                                } label: {
                                    HStack {
                                        Image(systemName: "bookmark")
                                        Text(item.name).lineLimit(1)
                                        Spacer(minLength: 4)
                                    }
                                    .padding(8)
                                    .background(selected?.id == item.id ? Color.primary.opacity(0.10) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected?.id == item.id ? .isSelected : [])
                                .disabled(editing)
                            }
                            if visible.isEmpty {
                                Text(query.isEmpty ? "No saved prompts yet" : "No matching prompts")
                                    .foregroundStyle(Color.readableSecondary).font(.caption)
                                    .padding(.vertical, 16)
                            }
                        }
                    }
                    Button {
                        selected = nil; beginEdit(text: "")
                    } label: { Label("New prompt", systemImage: "plus") }
                    .disabled(editing || history.loadFailed || history.index.templates.count >= PromptTemplate.maxCount)
                    Button("Save current draft as prompt") { selected = nil; beginEdit(text: draft) }
                        .disabled(editing || history.loadFailed || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || draft.utf8.count > PromptTemplate.maxBodyBytes
                                  || history.index.templates.count >= PromptTemplate.maxCount)
                }.frame(width: 225)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if editing {
                            Text(selected == nil ? "New prompt" : "Edit prompt").font(.headline)
                            TextField("Prompt name", text: $name)
                            TextEditor(text: $bodyText)
                                .font(.body).frame(minHeight: 160)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.16)))
                                .accessibilityLabel("Prompt text")
                            Text("Use {{topic}} or {{audience}} to add fill-in fields. Up to 8 named fields; letters, digits and underscores. Fill-in values are not saved.")
                                .font(.caption).foregroundStyle(Color.readableSecondary)
                            HStack {
                                Button("Cancel edit") { editing = false; issue = nil }
                                Spacer()
                                Button("Save prompt") { save() }.buttonStyle(ActionStyle(.primary))
                                    .disabled(!candidate.valid)
                            }
                        } else if let selected {
                            Text(selected.name).font(.headline)
                            HStack {
                                Button("Edit") { beginEdit(text: selected.body) }
                                Button("Delete", role: .destructive) { deleting = true }
                            }.disabled(history.loadFailed)
                            ForEach(selected.variables, id: \.self) { variable in
                                TextField(variable, text: Binding(get: { values[variable] ?? "" },
                                                                 set: { values[variable] = $0 }), axis: .vertical)
                                    .lineLimit(1...4)
                                    .accessibilityLabel("Value for " + variable)
                            }
                            if preview == nil && !selected.variables.isEmpty {
                                Text("Each field needs a value (up to 8 KB); completed prompts may not exceed 64 KB.")
                                    .font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                            Text(preview == nil ? "Template" : "Completed preview")
                                .font(.caption.weight(.semibold))
                            Text(preview ?? selected.body).textSelection(.enabled)
                                .font(.body).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                            Button("Insert into draft") {
                                do { try insert(selected, values); dismiss() }
                                catch { issue = error.localizedDescription }
                            }.buttonStyle(ActionStyle(.primary))
                                .disabled(preview == nil || history.loadFailed)
                        } else {
                            Text("Create your own workflow").font(.headline)
                            Text("Save a checklist, review guide or repeatable request. Choose it whenever you need it, fill in any variables, and edit the draft before sending.")
                                .foregroundStyle(Color.readableSecondary)
                        }
                        if let message = issue ?? history.issue {
                            Text(message).font(.caption).foregroundStyle(Color.orange)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
                }
            }.frame(height: 398)
        }
        .padding(20).frame(width: 750)
        .onAppear {
            if selected == nil && !editing { selected = visible.first }
        }
        .confirmationDialog("Delete this saved prompt?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                guard let selected, history.removeTemplate(selected) else {
                    issue = PromptTemplate.Issue.changed.localizedDescription; return
                }
                self.selected = nil; values = [:]; issue = nil
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func beginEdit(text: String) {
        name = selected?.name ?? ""
        bodyText = text
        editing = true
        issue = nil
    }

    private func save() {
        let next = candidate
        guard history.saveTemplate(next, replacing: selected) else {
            issue = history.issue ?? PromptTemplate.Issue.invalid.localizedDescription
            return
        }
        selected = next
        values = [:]
        editing = false
        issue = nil
    }
}
