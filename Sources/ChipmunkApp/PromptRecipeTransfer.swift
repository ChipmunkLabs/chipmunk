import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct PromptRecipeImportTarget: Identifiable {
    let id = UUID()
    let baseline: [PromptTemplate]
    let pack: PromptRecipePack
}
private struct PromptRecipeExportTarget: Identifiable {
    let id = UUID()
    let baseline: [PromptTemplate]
}

/// Explicit import/export for text-only skills and saved prompts. The one
/// file selected by the owner is inspected as data, not loaded as tools.
struct PromptRecipeTransferMenu: View {
    @ObservedObject var history: ChatHistory
    let libraries: LibraryLocations?
    @State private var importing: PromptRecipeImportTarget?
    @State private var exporting: PromptRecipeExportTarget?
    @State private var issue: String?

    var body: some View {
        Menu {
            Button("Import .chipprompt or SKILL.md…") { pick() }
                .disabled(history.loadFailed || history.index.templates.count >= PromptTemplate.maxCount)
            Button("Export saved prompts…") { exporting = .init(baseline: history.index.templates) }
                .disabled(history.loadFailed || history.index.templates.isEmpty)
        } label: { Label("Transfer", systemImage: "arrow.down.left.arrow.up.right") }
            .menuStyle(.button).fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("prompt-recipe-transfer")
            .alert("Prompt transfer could not complete", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK", role: .cancel) { issue = nil }
            } message: { Text(issue ?? "") }
            .sheet(item: $importing) { target in
                PromptRecipeImportSheet(history: history, baseline: target.baseline, pack: target.pack)
            }
            .sheet(item: $exporting) { target in
                PromptRecipeExportSheet(history: history, baseline: target.baseline, libraries: libraries)
            }
    }
    private func pick() {
        let panel = NSOpenPanel()
        panel.title = "Import a text-only prompt recipe"
        panel.prompt = "Review"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.allowedContentTypes = [PromptRecipePack.contentType, UTType(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { importing = .init(baseline: history.index.templates, pack: try PromptRecipePack.read(url)) }
        catch { issue = error.localizedDescription }
    }
}

struct PromptRecipeImportSheet: View {
    @ObservedObject var history: ChatHistory
    let baseline: [PromptTemplate]
    let pack: PromptRecipePack
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String]
    @State private var selected = Set<Int>()
    @State private var focus = 0
    @State private var issue: String?

    init(history: ChatHistory, baseline: [PromptTemplate], pack: PromptRecipePack) {
        self.history = history; self.baseline = baseline; self.pack = pack
        _names = State(initialValue: pack.entries.map(\.name))
    }
    private var plan: PromptRecipeImportPlan {
        .init(baseline: baseline, entries: pack.entries.indices.filter { selected.contains($0) }.map { index in
            .init(name: names[index].trimmingCharacters(in: .whitespacesAndNewlines), body: pack.entries[index].body)
        })
    }
    private var valid: Bool { !history.loadFailed && (try? plan.additions(current: history.index.templates)) != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "tray.and.arrow.down", title: "Review imported prompt text",
                         detail: "A skill is plain editable prompt text here. No tool, script, link, sibling file, permission or model request is run by importing it.")
            HSplitView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Select all") { selected = Set(pack.entries.indices) }.buttonStyle(.link)
                        Button("Clear") { selected = [] }.buttonStyle(.link)
                        Spacer()
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(pack.entries.indices, id: \.self) { index in
                                HStack(alignment: .top, spacing: 7) {
                                    Toggle(isOn: Binding(get: { selected.contains(index) }, set: { flag in
                                        if flag { selected.insert(index) } else { selected.remove(index) }; focus = index; issue = nil
                                    })) { EmptyView() }.toggleStyle(.checkbox).accessibilityLabel("Import \(names[index])")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Button { focus = index } label: {
                                            Text(verbatim: pack.entries[index].name).font(.caption.weight(.medium)).lineLimit(2)
                                        }.buttonStyle(.plain)
                                        TextField("Unique saved name", text: $names[index]).workspaceField()
                                            .accessibilityLabel("Saved name for prompt \(index + 1)")
                                    }
                                }.padding(5).background(focus == index ? Color.primary.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }.frame(minWidth: 230, idealWidth: 270)
                VStack(alignment: .leading, spacing: 8) {
                    if pack.entries.indices.contains(focus) {
                        Text(verbatim: names[focus]).font(.headline).lineLimit(2)
                        Text("Exact source text · \(pack.entries[focus].body.utf8.count.formatted()) UTF-8 bytes")
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                        ScrollView {
                            Text(verbatim: pack.entries[focus].body).textSelection(.enabled)
                                .font(.system(.callout, design: .monospaced)).padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.padding(.leading, 8).frame(minWidth: 310, maxWidth: .infinity)
            }.frame(height: 310)
            if !PromptRecipePack.exact(baseline, history.index.templates) {
                Label("Saved prompts changed. Close this review and reopen it.", systemImage: "exclamationmark.triangle").foregroundStyle(Color.warmAccent).font(.callout)
            } else if !selected.isEmpty && !valid {
                Label("Choose unique valid names and stay within the library's 64-prompt limit. No existing prompt is overwritten.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent)
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.warmAccent) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Import \(selected.count) reviewed prompt\(selected.count == 1 ? "" : "s")") {
                    do { _ = try history.importPromptRecipes(plan); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(!valid).accessibilityIdentifier("prompt-import-reviewed")
            }
        }.padding(22).frame(width: 725).background(WorkspaceBackground())
    }
}

struct PromptRecipeExportSheet: View {
    @ObservedObject var history: ChatHistory
    let baseline: [PromptTemplate]
    let libraries: LibraryLocations?
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<UUID>()
    @State private var focus: UUID?
    @State private var issue: String?
    private var chosen: [PromptTemplate] { baseline.filter { selected.contains($0.id) } }
    private var current: PromptTemplate? { baseline.first { $0.id == focus } ?? baseline.first }
    private var valid: Bool { PromptRecipePack.exact(baseline, history.index.templates) && !history.loadFailed && (try? PromptRecipePack(templates: chosen)) != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "square.and.arrow.up", title: "Export prompt recipes",
                         detail: "Choose 1–20 reusable prompt texts. No drafts, filled variables, project grants, original IDs, or conversations are included.")
            HSplitView {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(baseline) { item in
                            HStack {
                                Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { flag in
                                    if flag && selected.count < PromptRecipePack.maximumEntries { selected.insert(item.id) }
                                    else if !flag { selected.remove(item.id) }; focus = item.id
                                })) { EmptyView() }.toggleStyle(.checkbox)
                                    .accessibilityLabel("Include \(item.name)")
                                    .disabled(!selected.contains(item.id) && selected.count >= PromptRecipePack.maximumEntries)
                                Button { focus = item.id } label: {
                                    Text(verbatim: item.name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }.padding(7).background(current?.id == item.id ? Color.primary.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }.frame(minWidth: 220, idealWidth: 250)
                if let current {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: current.name).font(.headline)
                        Text("Exact reusable text").font(.caption).foregroundStyle(Color.readableSecondary)
                        ScrollView {
                            Text(verbatim: current.body).textSelection(.enabled).font(.system(.callout, design: .monospaced))
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                    }.padding(.leading, 8).frame(minWidth: 310, maxWidth: .infinity)
                }
            }.frame(height: 290)
            Label("The file is unencrypted text data, not executable code. Share it only with your intended recipient; choose a new file rather than overwriting an existing one.", systemImage: "lock.open")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if !PromptRecipePack.exact(baseline, history.index.templates) { Text("Saved prompts changed. Reopen this review.").font(.caption).foregroundStyle(Color.warmAccent) }
            if let issue { Text(issue).font(.callout).foregroundStyle(Color.warmAccent) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Choose export location…") { save() }.buttonStyle(ActionStyle(.primary)).disabled(!valid).accessibilityIdentifier("prompt-export-reviewed")
            }
        }.padding(22).frame(width: 690).background(WorkspaceBackground())
    }
    private func save() {
        do {
            guard valid else { throw PromptRecipePack.Issue.changed }
            let pack = try PromptRecipePack(templates: chosen)
            let panel = NSSavePanel(); panel.title = "Export reviewed prompt recipes"; panel.prompt = "Export"
            panel.allowedContentTypes = [PromptRecipePack.contentType]; panel.nameFieldStringValue = "Chipmunk prompts.chipprompt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            guard PromptRecipePack.exact(baseline, history.index.templates), !history.loadFailed else { throw PromptRecipePack.Issue.changed }
            try libraries?.checkDestination(url)
            try pack.write(to: url)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
