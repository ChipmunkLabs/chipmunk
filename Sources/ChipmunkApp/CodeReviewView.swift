import SwiftUI
import ChipmunkCore

struct CodeReviewView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var review: CodeReview
    @ObservedObject var library: PluginLibrary
    @State private var connecting = false
    @State private var browsing = false
    let back: () -> Void
    let settings: () -> Void
    @State private var startingOver = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BackToChat(action: back).foregroundStyle(Color.readableSecondary)
                if review.patch != nil {
                    Spacer(minLength: 0)
                    Text(verbatim: review.title).font(.headline).lineLimit(1).truncationMode(.middle)
                        .help(review.title).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button("New review") { startingOver = true }.buttonStyle(ActionStyle(compact: true))
                        .disabled(review.reviewing)
                        .confirmationDialog("Start a new review?", isPresented: $startingOver, titleVisibility: .visible) {
                            Button("Clear and start over", role: .destructive) { review.reset() }
                        } message: { Text("The current diff and review will be removed from this window.") }
                } else {
                    Spacer()
                }
            }
            .padding(.horizontal, 16).frame(height: 52)

            if let patch = review.patch {
                Divider()
                reviewToolbar(patch)
                Divider()
                if review.tab == .changes {
                    DiffViewer(files: review.selectedFile.map { [$0] } ?? patch.files, review: review)
                        .id("\(patch.id)-\(review.selectedFile?.id ?? -1)")
                } else {
                    feedback
                }
                Divider()
                reviewControls
            } else {
                entry
            }
        }
        .onChange(of: review.selectedFile?.id) { _ in copied = false }
        .sheet(isPresented: $connecting) {
            if library.enabled.contains(.github), let project = model.projects.project(for: model.current?.id) {
                ProjectPluginPermission(library: library, plugin: .github, project: project) { connecting = false }
            } else {
                PluginConnectionView(library: library, plugin: .github)
            }
        }
        .sheet(isPresented: $browsing) {
            PluginSheet(model: model, library: library, plugin: .github, toTeam: false,
                        didInsert: {}, browsingPulls: true)
        }
        .onChange(of: library.projectID) { _ in connecting = false; browsing = false }
        .onChange(of: library.canUse(.github)) { active in
            if active { connecting = false } else { browsing = false }
        }
    }

    private var entry: some View {
        GeometryReader { frame in
            ScrollView {
                VStack(spacing: 16) {
                    if frame.size.height > 580 || review.source == .github {
                        PullRequestIcon(size: 32).foregroundStyle(Color.warmAccent).frame(width: 64, height: 64)
                            .background(Color.warmAccent.opacity(0.09), in: Circle())
                    }
                    VStack(spacing: 7) {
                        Text("Code Review").font(.system(size: 27, weight: .semibold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Text("Inspect a diff, then ask a local model to review it.")
                            .foregroundStyle(Color.readableSecondary).font(.system(size: 14))
                            .multilineTextAlignment(.center)
                    }
                    WorkspaceTabs(options: CodeReview.Source.allCases, selection: $review.source,
                                  title: { $0.rawValue }).frame(maxWidth: 334).disabled(review.loading)
                    .padding(.vertical, 5)
                    switch review.source {
                    case .github: github
                    case .pasted:
                        editor("Paste a unified diff here…", value: $review.paste, height: 190)
                        loadButton
                    case .compare:
                        HStack(alignment: .top, spacing: 12) {
                            editor("Original", value: $review.original, height: 168)
                            editor("Revised", value: $review.revised, height: 168)
                        }
                        loadButton
                    }
                    if let issue = review.issue {
                        Text(issue).foregroundStyle(Color.orange).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Label("Diffs and notes stay in memory. Nothing is posted to GitHub.", systemImage: "lock").font(.callout).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: review.source == .compare ? 860 : 570)
                .padding(.horizontal, 34).padding(.vertical, 22)
                .frame(maxWidth: .infinity, minHeight: frame.size.height)
            }
        }
    }

    private var github: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                WorkspacePlugin.github.icon
                VStack(alignment: .leading, spacing: 3) {
                    Text("GitHub").font(.headline)
                    Text(library.label(.github) ?? (library.isSaved(.github) ? "Saved in Keychain" : "Connect to browse pull requests"))
                        .foregroundStyle(Color.readableSecondary).font(.callout).lineLimit(2)
                }
                Spacer(minLength: 0)
                if library.canUse(.github) {
                    Button("Find a PR") { browsing = true }.buttonStyle(ActionStyle()).disabled(review.loading)
                } else if library.enabled.contains(.github) {
                    Button("Allow in project…") { connecting = true }.buttonStyle(ActionStyle(.primary))
                } else if library.paused.contains(.github) {
                    Button("Resume") { library.setPaused(false, for: .github) }.buttonStyle(ActionStyle())
                } else {
                    Button(library.isSaved(.github) ? "Unlock" : "Connect") { connecting = true }
                        .buttonStyle(ActionStyle(.primary))
                        .disabled(library.changing.contains(.github))
                }
            }
            NetworkNotice("Loading from GitHub")
            HStack(spacing: 9) {
                Image(systemName: "link").foregroundStyle(Color.readableSecondary)
                TextField("PR link or owner/repo#123", text: $review.link)
                    .font(.system(size: 14)).textFieldStyle(.plain).disabled(review.loading)
                    .onSubmit { if review.hasInput && library.canUse(.github) { review.load(using: library) } }
                loadButton
            }
            .padding(.leading, 13).padding(.trailing, 6).frame(height: 48)
            .background(Color.primary.opacity(0.048), in: RoundedRectangle(cornerRadius: 15))
        }
        .padding(17)
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.12)))
    }

    private func editor(_ prompt: String, value: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(prompt).font(.callout.weight(.medium)).foregroundStyle(Color.readableSecondary)
                Spacer()
                Button {
                    if let text = NSPasteboard.general.string(forType: .string) { value.wrappedValue = text }
                } label: { Image(systemName: "doc.on.clipboard") }
                .buttonStyle(ActionStyle(.quiet, compact: true)).help("Paste").accessibilityLabel("Paste \(prompt)")
            }
            TextEditor(text: value).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden)
                .frame(height: height).workspaceField().accessibilityLabel(prompt)
        }
    }

    @ViewBuilder private var loadButton: some View {
        if review.loading {
            ProgressView().controlSize(.small)
            Button("Cancel") { review.cancelLoad() }
        } else {
            Button(review.source == .github ? "Load PR" : review.source == .compare ? "Compare text" : "Inspect diff") {
                review.load(using: library)
            }
            .buttonStyle(ActionStyle(.primary))
            .disabled(!review.hasInput || (review.source == .github && !library.canUse(.github)))
        }
    }

    private func reviewToolbar(_ patch: ReviewPatch) -> some View {
        let files = review.selectedFile.map { [$0] } ?? patch.files
        return HStack(spacing: 12) {
            WorkspaceChoice(label: "Files to review", icon: "doc.on.doc", values: [-1] + patch.files.map(\.id),
                            selection: Binding(get: { review.selectedFile?.id ?? -1 },
                                               set: { review.chooseFile($0 == -1 ? nil : $0) }),
                            title: { index in
                                patch.files.indices.contains(index) ? patch.files[index].path : "All files (\(patch.files.count))"
                            }, summary: { index in
                                let result = review.hasReview(for: index == -1 ? nil : index) ? " · Reviewed" : ""
                                guard patch.files.indices.contains(index) else { return "\(review.viewed.count) viewed" + result }
                                let file = patch.files[index]
                                return "+\(file.additions) −\(file.deletions)" + result + (review.viewed.contains(index) ? " · Viewed" : "")
                            })
                .frame(minWidth: 90, maxWidth: 310, alignment: .leading).disabled(review.reviewing)
            HStack(spacing: 6) {
                Text("+\(files.reduce(0) { $0 + $1.additions })").foregroundStyle(Color.green)
                Text("−\(files.reduce(0) { $0 + $1.deletions })").foregroundStyle(Color.red)
            }.font(.callout.monospacedDigit()).fixedSize()
            Spacer(minLength: 0)
            if review.tab == .changes {
                AskChipButton(chip: model.chip, title: review.selectedFile?.path ?? "Current diff", text: review.visibleText)
            }
            WorkspaceTabs(options: CodeReview.Tab.allCases, selection: $review.tab, title: { $0.rawValue })
                .frame(width: 156)
        }.padding(.horizontal, 18).frame(height: 48)
    }

    private var feedback: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if review.reviewedBy.isEmpty {
                    Text("Choose a local model and click Review to get feedback on the selected changes.")
                        .foregroundStyle(Color.readableSecondary)
                } else {
                    HStack {
                        Text(verbatim: review.reviewedBy).lineLimit(1).font(.headline)
                        Spacer()
                        if !review.feedback.isEmpty {
                            AskChipButton(chip: model.chip, title: "Code review", text: review.feedback, labeled: true)
                                .disabled(review.reviewing)
                            Button {
                                copied = MessageClipboard.copy(review.feedback)
                            } label: {
                                Label(copied ? "Copied" : "Copy review", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }.buttonStyle(ActionStyle(compact: true)).disabled(review.reviewing)
                        }
                    }
                    if !review.feedback.isEmpty {
                        MarkdownView(content: review.feedback).equatable().textSelection(.enabled)
                    }
                    if review.reviewing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reviewing changes…").foregroundStyle(Color.readableSecondary)
                        }
                    }
                }
            }
            .frame(maxWidth: 740, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
    }

    private var reviewControls: some View {
        let modelID = review.modelID.isEmpty ? model.selectedModel : review.modelID
        let available = model.models.contains { $0.name == modelID }
        return VStack(alignment: .leading, spacing: 10) {
            if model.isGenerating && !review.reviewing {
                Text("Finish the current reply before starting a review.").foregroundStyle(Color.readableSecondary)
            } else if review.exceedsLimit {
                Text("This selection exceeds 96 KB. Choose a smaller file or paste a smaller diff.")
                    .foregroundStyle(Color.orange)
            } else if let issue = review.issue {
                Text(issue).foregroundStyle(Color.orange)
            }
            TextField("What should the reviewer focus on? (optional)", text: $review.focus)
                .workspaceField().disabled(review.reviewing)
            HStack(spacing: 12) {
                if model.models.isEmpty {
                    Button("Connect a local model", action: settings).buttonStyle(.link)
                } else {
                    WorkspaceChoice(label: "Review model", icon: "cpu", values: [""] + model.models.map(\.name),
                                    selection: $review.modelID, title: { value in
                        if value.isEmpty { return "Chat model · \(model.selectedModel)" }
                        return value + (model.models.contains(where: { $0.name == value }) ? "" : " (unavailable)")
                    })
                    .frame(maxWidth: 290).disabled(!model.canPickModel)
                }
                Spacer(minLength: 0)
                if review.reviewing {
                    Button("Stop") { model.stopWorkspaceTask(for: .review) }
                } else {
                    Button(review.reviewedBy.isEmpty ? "Review" : "Review again") {
                        copied = false
                        review.review(using: model)
                    }
                    .buttonStyle(ActionStyle(.primary))
                    .disabled(review.exceedsLimit || !model.canPickModel || !available)
                }
            }
            Text(review.notes.isEmpty ? "Use the bubble beside any line to add a note for the local reviewer." :
                 "\(review.notes.count) line \(review.notes.count == 1 ? "note" : "notes") · Only notes in the selected files go to the local reviewer.")
                .foregroundStyle(Color.readableSecondary).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}
