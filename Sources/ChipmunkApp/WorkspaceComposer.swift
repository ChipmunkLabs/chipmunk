import AppKit
import SwiftUI

struct WorkspaceComposer: View {
    @ObservedObject var model: ChatViewModel
    @Binding var text: String
    @Binding var focused: Bool
    var team = false
    var welcome = false
    var placeholder: String
    let canSend: Bool
    let generating: Bool
    let managePlugins: () -> Void
    let send: () -> Void
    let stop: () -> Void

    @Environment(\.runWorkspaceCommand) private var navigate
    @Environment(\.schedulePrompt) private var schedule
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var selection: NSRange?
    @State private var highlighted = 0
    @State private var dismissed: ShortcutToken?
    @State private var selectedPlugin: WorkspacePlugin?
    @State private var webQuery = ""
    @State private var cloud = false
    @State private var reviewingContext = false
    @State private var reviewingRetry = false
    @State private var projectBriefEditor: ProjectBriefEditorTarget?
    @State private var promptLibrary: PromptLibraryTarget?
    @State private var preview: ComposerReference?
    @State private var issue: String?
    @State private var picking = false
    @State private var extraction: Task<Void, Never>?
    @State private var extractionID: UUID?

    private struct PromptLibraryTarget: Identifiable {
        let id = UUID()
        let target: PluginTarget
        let original: String
    }

    private var enabled: Bool { team || !generating }
    private var target: PluginTarget { team ? .room(model.miniChips.roomID) : .chat(model.current?.id) }
    private var token: ShortcutToken? {
        guard enabled, focused, preview == nil, selectedPlugin == nil, !picking, extractionID == nil, issue == nil else { return nil }
        return ShortcutToken.find(in: text, selection: selection ?? NSRange(location: text.utf16.count, length: 0))
    }
    private var rows: [ShortcutChoice] {
        guard let token, token != dismissed else { return [] }
        let choices = token.kind == .command ? ShortcutChoice.commands(palette: false)
            : ShortcutChoice.references(model: model, team: team)
        return ShortcutChoice.filtered(choices, by: token.query)
    }

    var body: some View {
        let matches = rows
        VStack(spacing: 9) {
            if !team && model.canReviewLocalRetry {
                HStack(spacing: 7) {
                    Label("Previous reviewed reply didn't finish", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                    Spacer(minLength: 2)
                    Button("Review retry…") { reviewingRetry = true }
                        .buttonStyle(ActionStyle(.secondary, compact: true))
                        .help("Review the exact previously selected context; no new prompt is appended")
                }.padding(.horizontal, 6)
            }
            Group {
                if team {
                    HStack(alignment: .bottom, spacing: 6) {
                        tools
                        input.padding(.vertical, 7)
                        submit
                    }.padding(8)
                } else {
                    VStack(spacing: 10) {
                        input.padding(.horizontal, 7)
                        HStack(spacing: 4) {
                            tools
                            Spacer()
                            submit
                        }
                    }.padding(.horizontal, 13).padding(.top, 18).padding(.bottom, 12)
                }
            }
            .background(GlassSurface(radius: team ? 22 : 25))
            .overlay {
                RoundedRectangle(cornerRadius: team ? 22 : 25, style: .continuous)
                    .strokeBorder(focused ? (theme.customAccent?.readable(dark: scheme == .dark).color ?? Color.primary.opacity(0.2)) : Color.primary.opacity(0.09),
                                  lineWidth: focused && theme.customAccent != nil ? 1.4 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: team ? 22 : 25))
            .onTapGesture { if enabled { focused = true } }
            .dropDestination(for: URL.self) { urls, _ in
                guard canChooseFile, urls.count == 1, let file = urls.first, file.isFileURL else { return false }
                loadFile(file, destination: target, original: text, token: nil)
                return true
            }
            .overlay(alignment: .topLeading) {
                if !welcome && !matches.isEmpty {
                    picker(matches)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                        .frame(height: 0, alignment: .bottom)
                }
            }
            if extractionID != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Preparing local text preview…").font(.caption)
                    Spacer()
                    Button("Cancel") { cancelExtraction() }.buttonStyle(.plain)
                }.foregroundStyle(Color.readableSecondary).padding(.horizontal, 8)
            }
            if welcome && !matches.isEmpty { picker(matches) }
        }
        .sheet(item: $promptLibrary, onDismiss: { focused = true }) { snapshot in
            PromptTemplatesSheet(history: model.history, draft: snapshot.original, libraries: model.libraries) { template, values in
                guard enabled, !model.resetting, target == snapshot.target, text == snapshot.original,
                      !model.history.loadFailed, model.history.index.templates.contains(template) else {
                    throw PromptTemplate.Issue.changed
                }
                let updated = try template.inserting(values: values, into: text)
                replace((updated, updated.utf16.count))
            }
        }
        .sheet(isPresented: $cloud, onDismiss: { focused = true }) {
            CloudPreview(model: model, accounts: model.accounts)
        }
        .sheet(isPresented: $reviewingContext, onDismiss: { focused = true }) {
            LocalContextReviewSheet(model: model)
        }
        .sheet(isPresented: $reviewingRetry, onDismiss: { focused = true }) {
            ReviewedLocalRetrySheet(model: model)
        }
        .sheet(item: $projectBriefEditor, onDismiss: { focused = true }) { target in
            ProjectBriefEditorSheet(model: model, projectID: target.id)
        }
        .onChange(of: token) { new in
            highlighted = 0
            if new != dismissed { dismissed = nil }
        }
        .onChange(of: target) { _ in
            cancelExtraction()
            selection = nil; dismissed = nil
        }
        .onChange(of: text) { _ in cancelExtraction() }
        .onChange(of: enabled) { ready in if !ready { cancelExtraction() } }
        .onDisappear { cancelExtraction() }
        .sheet(item: $selectedPlugin, onDismiss: { webQuery = ""; focused = true }) { plugin in
            PluginSheet(model: model, library: model.plugins, plugin: plugin, toTeam: team, didInsert: {
                selection = nil
                focused = true
            }, initialQuery: webQuery)
        }
        .sheet(item: $preview, onDismiss: { focused = true }) { reference in
            ReferencePreview(reference: reference) {
                do { replace(try reference.insertion(draft: text, into: target)) }
                catch { issue = error.localizedDescription }
            }
        }
        .alert("Couldn’t insert reference", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { focused = true }
        } message: { Text(issue ?? "") }
    }

    private var input: some View {
        ComposerField(text: $text, selection: $selection, focused: $focused, fontSize: team ? 15 : 16,
                      lines: team ? 1...5 : 2...6, label: team ? placeholder : "Message", enabled: enabled, onKey: handle,
                      onCommandReturn: { submitDraft(); return true })
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder).font(.system(size: team ? 15 : 16)).foregroundStyle(Color.readablePlaceholder)
                        .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    private var tools: some View {
        HStack(spacing: 2) {
            PluginMenu(model: model, library: model.plugins, toTeam: team, manage: managePlugins) {
                selection = nil
                focused = true
            }
            Button { pickFile(token: nil) } label: {
                Image(systemName: "paperclip").font(.system(size: 16, weight: .medium)).frame(width: 29, height: 32)
            }.disabled(!canChooseFile).help("Preview text, PDF, or screenshot").accessibilityLabel("Add a file reference")
            Button { trigger(.reference) } label: {
                Image(systemName: "at").font(.system(size: 16, weight: .medium)).frame(width: 29, height: 32)
            }.help("Add a reference (@)").accessibilityLabel("Add a reference")
            Button { trigger(.command) } label: {
                Text("/").font(.system(size: 17, weight: .medium, design: .rounded)).frame(width: 29, height: 32)
            }.help("Commands (/) · Search all commands (⌘K)").accessibilityLabel("Insert a command")
            Button { promptLibrary = PromptLibraryTarget(target: target, original: text) } label: {
                Image(systemName: "bookmark").font(.system(size: 15, weight: .medium)).frame(width: 29, height: 32)
            }.help("Saved prompts · repeat a workflow").accessibilityLabel("Saved prompts")
                .disabled(!enabled || model.resetting)
            if !team {
                if let project = model.projects.project(for: model.current?.id) {
                    Button { projectBriefEditor = ProjectBriefEditorTarget(id: project.id) } label: {
                        Image(systemName: project.instructionBrief == nil ? "note.text" : "note.text.badge.plus")
                            .font(.system(size: 15, weight: .medium)).frame(width: 29, height: 32)
                    }
                    .disabled(model.isGenerating || model.branchingChat || model.resetting)
                    .accessibilityLabel("Edit project brief")
                    .help(project.instructionBrief == nil ? "Write a project brief…" : "Edit saved project brief…")
                }
                Button { reviewingContext = true } label: {
                    Image(systemName: "text.badge.checkmark").font(.system(size: 15, weight: .medium))
                        .frame(width: 29, height: 32)
                }
                .disabled(model.endpoint == nil || !model.canChooseProviderModel || !canSend || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Review local context before sending")
                .help("Choose previous turns for one local reply; keep all conversation history")
                Button { cloud = true } label: {
                    Image(systemName: model.cloudAllowed ? "cloud" : "icloud.slash")
                        .font(.system(size: 15, weight: .medium)).frame(width: 31, height: 32)
                }.disabled(!model.cloudAllowed || model.isGenerating)
                    .accessibilityLabel("Review a cloud request")
                    .help(model.cloudAllowed ? "Review one cloud request…" : "Cloud requests are disabled for this project")
            }
        }.disabled(!enabled).buttonStyle(WorkspaceButtonStyle(radius: 15))
    }

    private var submit: some View {
        Button {
            if generating { stop() } else { submitDraft() }
        } label: {
            Image(systemName: generating ? "stop.fill" : "arrow.up")
                .font(.system(size: generating ? 14 : (team ? 15 : 19), weight: .bold))
                .foregroundStyle(theme.customAccent != nil ? theme.customControlInk(dark: scheme == .dark) : (team ? Color.white : Color(nsColor: .textBackgroundColor)))
                .frame(width: team ? 32 : 35, height: team ? 32 : 35)
                .background(theme.customAccent?.readable(dark: scheme == .dark).color ?? (team ? Color.accentColor : Color.primary), in: Circle())
                .opacity(canSend || generating ? 1 : 0.4)
        }
        .buttonStyle(.plain).disabled(!canSend && !generating)
        .accessibilityLabel(generating ? "Stop" : (team ? "Send to MiniChips" : "Send"))
        .help(generating ? "Stop generating" : model.composerSendShortcut.help)
    }

    private func picker(_ choices: [ShortcutChoice]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(token?.kind == .command ? "Commands" : "References").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("↑ ↓  Navigate    ↩  Select    esc  Close").font(.caption)
            }.foregroundStyle(Color.readableSecondary).padding(.horizontal, 10).padding(.vertical, 4)
            ShortcutList(choices: choices, index: $highlighted, maxRows: welcome ? 4 : 5, pick: choose)
        }
        .padding(7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
        .shadow(color: .black.opacity(0.09), radius: 12, y: 4)
    }

    private func handle(_ key: ComposerField.Key) -> Bool {
        let options = rows
        if options.isEmpty {
            guard key == .accept, model.composerSendShortcut.acceptsReturn(hasSuggestions: false) else { return false }
            submitDraft()
            return true
        }
        switch key {
        case .dismiss: dismissed = token
        case .next, .previous:
            highlighted = ShortcutList.move(highlighted, count: options.count, forward: key == .next)
        case .accept, .tab:
            if options.indices.contains(highlighted) { choose(options[highlighted]) }
        }
        return true
    }

    private func submitDraft() {
        if dismissed == nil, let action = WorkspaceCommand.typed(in: text) {
            let rest = String(text.dropFirst(1 + action.rawValue.count).drop(while: \.isWhitespace))
            let update = (action.template ?? "") + rest
            replace((update, update.utf16.count))
            if action == .search {
                webQuery = rest
                selectedPlugin = .brave
            } else if action == .schedule && !rest.isEmpty { schedule(rest) }
            else if action.template == nil {
                let review = model.codeReview
                if action == .review, let pr = GitHubPullRequest(rest), review.patch == nil,
                   !review.reviewing, !review.loading, review.link.isEmpty {
                    review.source = .github
                    review.link = pr.label
                }
                navigate(action)
            }
        } else if canSend {
            selection = nil
            send()
        }
    }

    private func trigger(_ kind: ShortcutToken.Kind) {
        focused = true
        dismissed = nil
        if let token, token.kind == kind { return }
        let current = text.utf16.count
        let caret = selection.flatMap { Range($0, in: text)?.lowerBound } ?? text.endIndex
        let before = text[..<caret]
        let after = text[caret...]
        let divider = kind == .command ? "\n" : " "
        let prefix = before.isEmpty || (kind == .command ? before.last?.isNewline : before.last?.isWhitespace) == true ? "" : divider
        let suffix = after.isEmpty || after.first?.isWhitespace == true ? "" : " "
        let offset = current - after.utf16.count + prefix.utf16.count + 1
        replace((String(before) + prefix + kind.rawValue + suffix + after, offset))
    }

    private func replace(_ edit: (String, Int)) {
        text = edit.0
        selection = NSRange(location: edit.1, length: 0)
        dismissed = nil
        focused = true
    }

    private func choose(_ choice: ShortcutChoice) {
        guard let token, let removed = token.replacing(in: text, with: "") else { return }
        do {
            switch choice.id {
            case .command(let action):
                if let template = action.template, let next = token.replacing(in: text, with: template) {
                    replace(next)
                } else {
                    replace(removed)
                    if action == .search { selectedPlugin = .brave } else { navigate(action) }
                }
            case .member(let id):
                guard let member = model.miniChips.members.first(where: { $0.id == id }),
                      let result = token.replacing(in: text, with: "@\(member.name) ") else { return }
                if team { replace(result) }
                else {
                    guard model.stageMention(id, draft: result.0) else { throw ComposerReference.Issue.changed }
                    replace(removed)
                    navigate(.team)
                }
            case .plugin(let plugin): replace(removed); selectedPlugin = plugin
            case .artifact(let id):
                guard let item = model.artifacts.items.first(where: { $0.id == id }) else { throw ComposerReference.Issue.changed }
                try show(name: item.displayTitle, body: item.body, token: token)
            case .changes: try show(name: "Diff · " + model.codeReview.title, body: model.codeReview.visibleText, token: token)
            case .answer: try show(name: "Previous reply", body: model.lastCompleteAnswer ?? "", token: token)
            case .file: pickFile(token: token)
            }
        } catch { issue = error.localizedDescription }
    }

    private func show(name: String, body: String, token: ShortcutToken) throws {
        preview = try ComposerReference(name: name, content: body, target: target, original: text, token: token)
    }

    private var canChooseFile: Bool {
        enabled && !picking && extractionID == nil && preview == nil && selectedPlugin == nil && !cloud
    }

    private func cancelExtraction() {
        extractionID = nil
        extraction?.cancel()
        extraction = nil
    }

    private func loadFile(_ url: URL, destination: PluginTarget, original: String, token: ShortcutToken?) {
        guard canChooseFile, target == destination, text == original else {
            issue = ComposerReference.Issue.changed.localizedDescription
            return
        }
        let id = UUID()
        extractionID = id
        extraction = Task { @MainActor in
            do {
                let result = try await ComposerReference.load(url)
                try Task.checkCancellation()
                guard extractionID == id else { return }
                guard enabled, target == destination, text == original else { throw ComposerReference.Issue.changed }
                preview = try ComposerReference(name: url.lastPathComponent, content: result.text,
                                                target: destination, original: original, token: token, source: result.source)
            } catch {
                guard !Task.isCancelled, extractionID == id else { return }
                issue = error.localizedDescription
            }
            if extractionID == id {
                extractionID = nil
                extraction = nil
            }
        }
    }

    private func pickFile(token: ShortcutToken?) {
        guard canChooseFile else { return }
        let panel = NSOpenPanel()
        panel.title = "Select a file reference"
        panel.prompt = "Preview"
        if !team, case .local(let path) = model.projects.folder(for: model.current?.id) {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        panel.resolvesAliases = false
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose UTF-8 text (64 KB), a PDF (30 pages), or a PNG/JPEG screenshot (16 MB and 16 megapixels). Text is extracted on this Mac and previewed before insertion."
        let original = text
        let destination = target
        picking = true
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            picking = false
            focused = true
            guard response == .OK, let url = panel.url else { return }
            loadFile(url, destination: destination, original: original, token: token)
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }
}
