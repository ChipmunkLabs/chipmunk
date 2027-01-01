import AppKit
import SwiftUI

/// The empty Code workspace is useful without connecting a model. Opening
/// an existing project reads only scoped files; creation is a separate
/// explicit reviewed local action.
struct CodingLandingView: View {
    let projectURL: URL?
    let available: Bool
    let reading: Bool
    let issue: String?
    let openLinked: (URL) -> Void
    let chooseFolder: () -> Void
    let createPractice: () -> Void
    var openSafety: () -> Void = {}
    var modelGuide: CodingStartModelGuide? = nil
    var modelActionsEnabled = false
    var performModelAction: (CodingStartModelGuide.Action) -> Void = { _ in }
    var findModels: () -> Void = {}
    var bundledPythonIncluded = false

    var body: some View {
        ScrollView {
            VStack(spacing: 15) {
                Image(systemName: "folder.badge.gearshape").font(.system(size: 40, weight: .medium))
                    .foregroundStyle(Color.warmAccent)
                    .frame(width: 72, height: 72)
                    .background(Color.warmAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
                Text(reading ? "Opening project…" : "Start coding").font(.system(size: 25, weight: .semibold))
                Text("Browse and edit your local source, inspect changes, and review project checks. A model connection is optional.")
                    .font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: openSafety) {
                    Label(CodingExecutionSafety.title, systemImage: "exclamationmark.shield")
                        .font(.caption.weight(.medium)).foregroundStyle(Color.warmAccent)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .padding(6)
                }.buttonStyle(WorkspaceButtonStyle(radius: 8))
                    .accessibilityLabel("Read Code execution safety before running project checks")
                VStack(alignment: .leading, spacing: 10) {
                    Label("Open a project", systemImage: "folder")
                        .font(.headline)
                    Text("Choose an existing local source folder. Hidden/private files and symbolic links stay outside the browser.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack { openControls; Spacer(minLength: 0) }
                        VStack(alignment: .leading, spacing: 7) { openControls }
                    }.disabled(!available)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(card)
                VStack(alignment: .leading, spacing: 10) {
                    Label("Try a practice project", systemImage: "testtube.2").font(.headline)
                    Text("Choose a Python puzzle. Reproduce a failure, review the change and rerun three real tests. You can edit by hand or ask a model.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack { practiceControls; Spacer(minLength: 0) }
                        VStack(alignment: .leading, spacing: 6) { practiceControls }
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(card)
                if let modelGuide {
                    CodingStartModelCard(guide: modelGuide, enabled: modelActionsEnabled,
                                         perform: performModelAction, discover: findModels)
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 11) { shortcutLabels }
                    VStack(spacing: 5) { shortcutLabels }
                }.font(.caption2).foregroundStyle(Color.readableSecondary)
                Text("Opening a folder may inspect read-only Git metadata. It does not run project scripts, apply edits or send source to a model.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
            }.padding(25).frame(maxWidth: 550)
                .frame(maxWidth: .infinity, alignment: .center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var openControls: some View {
        if let projectURL {
            Button("Open " + projectURL.lastPathComponent) { openLinked(projectURL) }
                .buttonStyle(ActionStyle(.primary)).help(projectURL.path).lineLimit(1).truncationMode(.middle)
        }
        Button("Choose folder…", action: chooseFolder)
            .buttonStyle(ActionStyle(projectURL == nil ? .primary : .secondary))
    }

    @ViewBuilder private var practiceControls: some View {
        Button("Create practice project…", action: createPractice)
            .buttonStyle(ActionStyle(.secondary)).disabled(!available)
            .accessibilityIdentifier("coding-starter-open")
        Text(bundledPythonIncluded ? "Bundled restricted checker included" : "Compatible Python runner needed")
            .font(.caption2).foregroundStyle(Color.readableSecondary)
    }

    @ViewBuilder private var shortcutLabels: some View {
        Label("⌘P Quick Open", systemImage: "doc.text.magnifyingglass")
        Label("⇧⌘F Search", systemImage: "magnifyingglass")
        Label("⌘K Commands", systemImage: "command")
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 13).fill(Color.primary.opacity(0.035))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
    }
}

struct StarterCodingProjectView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var work: CodingWorkspace
    @ObservedObject var actions: ProjectActions
    let session: String?
    let open: (ProjectFolderScope, StarterRepair) throws -> Void
    @State private var repair = StarterRepair.bounds
    @State private var plan: StarterCodingProject?
    @State private var selected: String?
    @State private var reviewed: Set<String> = []
    @State private var creating = false
    @State private var failed = false
    @State private var expired = false
    @State private var created: ProjectFolderScope?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(model: ChatViewModel, initialPlan: StarterCodingProject? = nil,
         open: @escaping (ProjectFolderScope, StarterRepair) throws -> Void) {
        self.model = model; self.work = model.coding; self.actions = model.projectActions
        self.session = model.current?.id; self.open = open
        _plan = State(initialValue: initialPlan)
        _repair = State(initialValue: initialPlan?.repair ?? .bounds)
        _selected = State(initialValue: initialPlan?.repair.source)
        _expired = State(initialValue: initialPlan.map { Date() >= $0.expires } ?? false)
    }

    private var current: Bool {
        model.current?.id == session && work.index == nil && !work.reading && !actions.busy && !actions.waiting &&
            !model.resetting && !model.changingProvider && !model.branchingChat && !model.isGenerating
    }
    private var files: [StarterCodingProject.File] { (plan?.repair ?? repair).files }
    private var allIDs: Set<String> { Set(files.map(\.id)) }
    private var canCreate: Bool {
        current && !creating && !failed && !expired && reviewed == allIDs && plan.map { Date() < $0.expires } == true
    }
    private var file: StarterCodingProject.File? { files.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "testtube.2", title: "Create a coding practice project",
                         detail: "Three local files · three unit tests · no downloads")
            if let created {
                success(created)
            } else if let plan {
                review(plan)
            } else {
                examplePicker
            }
            if !current && !creating {
                Label("The active Code workspace changed. The practice folder won't be opened automatically.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(Color.warmAccent)
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Color.warmAccent)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(created == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(ActionStyle(.quiet)).disabled(creating)
                Spacer()
                if let created {
                    Button("Open created project") { openCreated(created) }.buttonStyle(ActionStyle(.primary)).disabled(!current)
                } else if plan != nil {
                    if creating {
                        ProgressView().controlSize(.small)
                        Text("Creating and verifying…").font(.caption).foregroundStyle(Color.readableSecondary)
                    } else {
                        Button(failed || expired ? "Review another destination…" : "Change destination…", action: choose)
                            .buttonStyle(ActionStyle(.quiet)).disabled(!current)
                        Button("Create & open once", action: create).buttonStyle(ActionStyle(.primary))
                            .disabled(!canCreate).accessibilityIdentifier("coding-starter-create")
                    }
                }
            }
        }.padding(22).frame(width: 730, height: 540)
            .interactiveDismissDisabled(creating)
            .task(id: plan?.nonce) {
                guard let plan else { return }
                let remaining = plan.expires.timeIntervalSinceNow
                if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(min(remaining, 300) * 1_000_000_000)) }
                guard !Task.isCancelled, self.plan?.nonce == plan.nonce, created == nil, !creating else { return }
                expired = true
            }
    }

    private var examplePicker: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Choose a repair").font(.headline)
            HStack(alignment: .top, spacing: 12) {
                ForEach(StarterRepair.allCases) { item in
                    Button {
                        repair = item
                        issue = nil
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: item.symbol).font(.title2)
                                Spacer()
                                Image(systemName: item == repair ? "checkmark.circle.fill" : "circle")
                            }.foregroundStyle(item == repair ? Color.warmAccent : Color.readableSecondary)
                            Text(item.title).font(.title3.weight(.semibold))
                            Text(item.example).font(.callout).foregroundStyle(Color.readableSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text(verbatim: item.source).font(.caption.monospaced())
                        }.frame(maxWidth: .infinity, minHeight: 125, maxHeight: 147, alignment: .topLeading).padding(15)
                            .background(item == repair ? Color.warmAccent.opacity(0.065) : Color.primary.opacity(0.035),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(item == repair ? Color.warmAccent : Color.primary.opacity(0.1), lineWidth: 1.5))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(item == repair ? .isSelected : [])
                }
            }
            Divider()
            Text("Where should the project go?").font(.headline)
            Text("Review the destination and each file before creating a new folder. Temporary files may be removed by macOS. Keep a copy elsewhere if you want to save your work.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 9) {
                Button("Choose parent folder…", action: choose).buttonStyle(ActionStyle(.primary))
                Button("Review in temporary folder") {
                    prepare(in: FileManager.default.temporaryDirectory.resolvingSymlinksInPath())
                }.buttonStyle(ActionStyle(.secondary))
            }.disabled(!current)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func review(_ plan: StarterCodingProject) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Review all three files and the destination. Chipmunk only creates a new folder.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("New folder").font(.caption.weight(.semibold))
                Text(verbatim: plan.destination.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).help(plan.destination.path)
                Text("Owner-only file/folder permissions · preview expires " + plan.expires.formatted(date: .omitted, time: .standard))
                    .font(.caption2).foregroundStyle(Color.readableSecondary)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(files) { item in
                        Button { selected = item.id } label: {
                            HStack(spacing: 6) {
                                Image(systemName: reviewed.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(reviewed.contains(item.id) ? Color.warmAccent : Color.readableSecondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: item.id).font(.caption.weight(.medium)).lineLimit(1)
                                    Text("\(item.text.utf8.count) bytes").font(.caption2).foregroundStyle(Color.readableSecondary)
                                }
                                Spacer(minLength: 0)
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(selected == item.id ? 0.09 : 0.035), in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected == item.id ? .isSelected : [])
                            .accessibilityLabel(item.id + (reviewed.contains(item.id) ? ", reviewed" : ", not reviewed"))
                            .disabled(creating)
                    }
                    Spacer(minLength: 4)
                    Text("\(reviewed.count) of \(files.count) files reviewed").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }.frame(width: 185)
                Divider()
                if let file {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(verbatim: file.id).font(.callout.weight(.semibold))
                        ScrollView([.vertical, .horizontal]) {
                            Text(verbatim: file.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                        Toggle("I reviewed this exact file", isOn: Binding(get: { reviewed.contains(file.id) }, set: { value in
                            if value { reviewed.insert(file.id) } else { reviewed.remove(file.id) }
                        })).disabled(creating || failed || expired)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Label("No test, Git command, model request or dependency download runs during creation. Use the restricted bundled Python checker if available, or a compatible local runner, for explicit checks.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if expired { Text("Preview expired. Review a fresh exact destination before creating files.").font(.caption).foregroundStyle(Color.warmAccent) }
        }
    }

    private func success(_ scope: ProjectFolderScope) -> some View {
        VStack(spacing: 11) {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 39)).foregroundStyle(Color.warmAccent)
            Text("Practice folder created and verified").font(.headline)
            Text(verbatim: scope.url.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .multilineTextAlignment(.center).lineLimit(3).help(scope.url.path)
            Text("All three exact files read back correctly. Open the project in Code to inspect the example; no checks or model requests have started.")
                .font(.callout).foregroundStyle(Color.readableSecondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func choose() {
        guard current, !creating else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true; picker.canChooseFiles = false; picker.allowsMultipleSelection = false
        picker.prompt = "Review destination"
        picker.message = "Choose a parent folder on this Mac. No folder or files will be created until you review the new destination."
        guard picker.runModal() == .OK, let url = picker.url, current else { return }
        prepare(in: url)
    }

    private func prepare(in url: URL) {
        guard current, !creating else { return }
        do {
            plan = try StarterCodingProject(parent: url, repair: repair)
            selected = repair.source; reviewed = []; failed = false; expired = false; issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func create() {
        guard canCreate, let plan else { return }
        creating = true; issue = nil
        Task { @MainActor in
            let worker = Task.detached(priority: .userInitiated) { try plan.create() }
            do {
                let scope = try await worker.value
                created = scope; creating = false
                openCreated(scope)
            } catch {
                // Never retry or remove uncertain user filesystem changes.
                creating = false; failed = true; issue = error.localizedDescription
            }
        }
    }

    private func openCreated(_ scope: ProjectFolderScope) {
        guard current else {
            issue = "The folder was created and verified. Open it from Code after returning to an empty workspace."
            return
        }
        guard let plan else { return }
        do { try open(scope, plan.repair); dismiss() }
        catch {
            issue = "The folder was created and verified, but Code couldn't open it: " + error.localizedDescription
        }
    }
}

struct StarterCodingWalkthrough: View {
    let repair: StarterRepair
    let available: Bool
    let canGuide: Bool
    let guide: () -> Void
    let openReadme: () -> Void
    let discoverTests: () -> Void
    let dismiss: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 4)
                controls
            }
            VStack(alignment: .leading, spacing: 5) {
                title
                HStack { controls }
            }
        }.padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.warmAccent.opacity(0.07)).overlay(alignment: .bottom) { Divider() }
    }

    private var title: some View {
        HStack(spacing: 7) {
            Image(systemName: "testtube.2").foregroundStyle(Color.warmAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Practice · " + repair.title).font(.caption.weight(.semibold))
                Text("Protect the tests, review a repair and compare runs.")
                    .font(.caption2).foregroundStyle(Color.readableSecondary).lineLimit(2)
            }
        }.help("Follow the README to practice a failing and passing test with reviewed edits.")
    }
    private var controls: some View {
        HStack(spacing: 6) {
            Button("Review guided repair", action: guide).buttonStyle(ActionStyle(.primary, compact: true))
                .disabled(!canGuide).accessibilityIdentifier("coding-starter-guided")
                .help("Review the source, protected tests and Python check. Each run needs your approval.")
            Button("README", action: openReadme).buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!available)
            Button("Discover tests…", action: discoverTests).buttonStyle(ActionStyle(.secondary, compact: true)).disabled(!available)
            Button(action: dismiss) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel("Dismiss practice walkthrough")
        }
    }
}
