import ChipmunkCore
import SwiftUI
import UniformTypeIdentifiers

struct RouteLabel: View {
    let receipt: InferenceReceipt
    private var usage: String {
        guard let input = receipt.inputTokens, let output = receipt.outputTokens else { return "Token usage unavailable" }
        return "\(input) input · \(output) output tokens"
    }
    var body: some View {
        HStack(spacing: 3) {
            Label(receipt.model, systemImage: receipt.remote ? "cloud" : "desktopcomputer")
            if receipt.reviewedContext == true {
                Image(systemName: "text.badge.checkmark").accessibilityHidden(true)
            }
            if receipt.projectBriefReviewed == true {
                Image(systemName: "note.text").accessibilityHidden(true)
            }
        }
        .font(.caption2).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.readableSecondary)
        .frame(maxWidth: 155, alignment: .leading)
        .help("\(receipt.provider) · \(receipt.model)\n\(usage)" + (receipt.reviewedContext == true ? "\nContext chosen for this reply" : "")
              + (receipt.projectBriefReviewed == true ? "\nProject brief explicitly reviewed" : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(receipt.provider), \(receipt.model), \(usage)" + (receipt.reviewedContext == true ? ", reviewed context" : "")
                            + (receipt.projectBriefReviewed == true ? ", reviewed project brief" : ""))
    }
}

struct CloudSettings: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var accounts: CloudAccounts
    @State private var key = ""
    @State private var remember = false
    @State private var forgetting: CloudProvider?
    var body: some View {
        let provider = accounts.selected
        VStack(alignment: .leading, spacing: 15) {
            WorkspaceChoice(label: "Cloud provider", icon: "cloud", values: CloudProvider.allCases, selection: $accounts.selected, title: { $0.rawValue })
                .disabled(accounts.loading != nil || model.isGenerating)
            NetworkNotice("Cloud access")
            Text("Cloud requests are optional. Use the cloud button in regular chat to preview and approve a single request. Return and the arrow button always use your selected local model.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                Label(provider.billing, systemImage: "creditcard").font(.headline)
                if provider == .plan {
                    Label("Preview · Eligibility for this build is unconfirmed", systemImage: "exclamationmark.circle")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.warmAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: provider.host).font(.callout.monospaced()).foregroundStyle(.secondary)
                if let connection = accounts.connections[provider] {
                    Label("\(connection.label) · \(connection.models.count) models listed", systemImage: "checkmark.circle.fill")
                    Text("Availability depends on the model and account. Connecting only checks the catalog.")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                    HStack {
                        Button(provider == .plan ? "Sign out" : "Disconnect") { accounts.disconnect(provider) }
                            .buttonStyle(ActionStyle()).disabled(model.isGenerating)
                        if accounts.isSaved(provider) {
                            Button("Forget saved key") { forgetting = provider }.buttonStyle(ActionStyle(.quiet)).disabled(model.isGenerating)
                        }
                        Link("Manage usage ↗", destination: provider.usage)
                    }
                } else if accounts.loading != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(provider == .plan ? "Checking ChatGPT connection…" : "Checking available models…")
                        Spacer()
                        Button("Cancel") { accounts.cancel() }.buttonStyle(ActionStyle(.quiet))
                    }
                } else if provider == .plan {
                    Text("Sign in using your system browser and allow plan usage. Eligible accounts can use their ChatGPT allowance or credits. Chipmunk receives account identity and plan access, without access to ChatGPT conversations.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Continue with ChatGPT") { accounts.connect(.plan, key: "") }.buttonStyle(ActionStyle(.primary))
                        if accounts.registered {
                            Button("Use another account") { accounts.forgetRegistration() }.buttonStyle(ActionStyle(.quiet))
                        }
                    }.disabled(model.isGenerating)
                    Text("This personal Mac build uses a loopback callback. Sign out to revoke the session before quitting.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if accounts.isSaved(provider) {
                    Label("API key saved in macOS Keychain", systemImage: "key.fill").font(.callout)
                    Text("Reconnect explicitly to check the model catalog. No provider request is sent on launch.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Reconnect") { accounts.connect(provider, key: "", useSaved: true) }
                            .buttonStyle(ActionStyle(.primary)).disabled(model.isGenerating)
                        Button("Forget saved key") { forgetting = provider }
                            .buttonStyle(ActionStyle(.quiet)).disabled(model.isGenerating)
                    }
                } else {
                    SecureField("API key", text: $key).workspaceField().id(provider)
                    if accounts.canRemember {
                        Toggle("Remember API key in macOS Keychain", isOn: $remember).toggleStyle(.checkbox)
                    }
                    HStack {
                        Button("Connect") {
                            accounts.connect(provider, key: key, remember: remember)
                            key = ""; remember = false
                        }.buttonStyle(ActionStyle(.primary)).disabled(key.isEmpty || model.isGenerating)
                        Text("API billing is separate from your chat subscription.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let issue = accounts.issue { Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
            Text("API keys remain in memory unless you choose to save them in macOS Keychain on this device. Disconnect clears the session, but saved keys remain until you choose Forget. ChatGPT tokens stay in memory. There’s no automatic connection or fallback to a paid service.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: accounts.selected) { _ in key = ""; remember = false }
        .onDisappear { key = ""; remember = false }
        .confirmationDialog("Forget saved API key?", isPresented: Binding(get: { forgetting != nil },
              set: { if !$0 { forgetting = nil } }), titleVisibility: .visible, presenting: forgetting) { provider in
            Button("Forget \(provider.rawValue) key", role: .destructive) { accounts.forget(provider) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This disconnects the provider and removes its saved key from this Mac. The remote API key is not revoked.")
        }
    }
}

struct CloudPreview: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var accounts: CloudAccounts
    @Environment(\.dismiss) private var dismiss
    @State private var chosen = ""
    @State private var budget = 1024
    @State private var include = Set<UUID>()
    @State private var includeProjectBrief = false
    @State private var issue: String?
    @State private var confirming: CloudTurn?
    @State private var connecting = false
    @State private var images: [CloudImageAttachment] = []
    @State private var imagePicker = false
    @State private var pickerScope: ImagePickerScope?
    @State private var imageLoading: Task<Void, Never>?
    @State private var imageLoadID: UUID?

    private struct ImagePickerScope: Equatable {
        let provider: CloudProvider
        let connection: UUID
        let model: String
        let chatID: String?
        let nextEvent: Int?
        let projectID: UUID?
        let draft: String
    }

    private var currentImageScope: ImagePickerScope? {
        let provider = accounts.selected
        guard model.cloudAllowed, !model.isGenerating, let connection = accounts.connections[provider],
              connection.models.contains(where: { $0.utf8.elementsEqual(chosen.utf8) }), CloudImageCapability.supports(provider, model: chosen) else { return nil }
        return ImagePickerScope(provider: provider, connection: connection.id, model: chosen,
                                chatID: model.current?.id, nextEvent: model.current?.nextEvent, projectID: model.cloudProjectID,
                                draft: model.draftPrompt)
    }

    var body: some View {
        let provider = accounts.selected
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SheetHeading(icon: "cloud", title: "One cloud request",
                             detail: "Only the content below will be sent. No tools or automatic retries.")
                if !accounts.connections.isEmpty {
                    Button(connecting ? "Review" : "Accounts") {
                        clearImages()
                        connecting.toggle()
                    }.buttonStyle(ActionStyle(.quiet))
                }
            }
            if accounts.connections.isEmpty || connecting {
                ScrollView { CloudSettings(model: model, accounts: accounts) }
            } else {
                NetworkNotice("Cloud access")
                let connected = CloudProvider.allCases.filter { accounts.connections[$0] != nil }
                WorkspaceChoice(label: "Connected provider", icon: "cloud", values: connected, selection: $accounts.selected, title: { $0.rawValue })
                if let connection = accounts.connections[provider] {
                    settings(connection)
                    ContextBudgetCard(estimate: contextEstimate, cloud: true)
                    if contextEstimate.textBytes > CloudTurn.maximumTextBytes {
                        Text("This exceeds Chipmunk’s \(CloudTurn.maximumTextBytes.formatted())-byte text limit for one cloud request. Remove earlier messages or shorten the draft.")
                            .font(.caption).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    context
                } else {
                    Text("Choose a connected account.").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            HStack {
                Button("Close") { dismiss() }.buttonStyle(ActionStyle(.quiet)).keyboardShortcut(.cancelAction)
                Spacer()
                if !connecting, let connection = accounts.connections[provider] {
                    Button("Review cost and send…") {
                        do { confirming = try model.previewCloud(provider, modelID: chosen, include: include, budget: budget, images: images,
                                                                 includeProjectBrief: includeProjectBrief) }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(ActionStyle(.primary))
                        .disabled(!connection.models.contains(where: { $0.utf8.elementsEqual(chosen.utf8) }) || model.isGenerating || !model.cloudAllowed ||
                                  model.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  contextEstimate.textBytes > CloudTurn.maximumTextBytes ||
                                  (connection.limits[chosen]?.output.map { budget > $0 } ?? false) || imageLoadID != nil || imagePicker ||
                                  (!images.isEmpty && currentImageScope == nil))
                }
            }
        }
        .padding(22).frame(width: 606, height: 560)
        .onChange(of: accounts.selected) { _ in clearImages(); chosen = ""; issue = nil }
        .onChange(of: chosen) { _ in clearImages() }
        .onChange(of: accounts.connections[accounts.selected]?.id) { _ in clearImages() }
        .onChange(of: model.current?.id) { _ in clearImages(); dismiss() }
        .onChange(of: model.current?.nextEvent) { _ in clearImages() }
        .onChange(of: model.cloudProjectID) { _ in clearImages() }
        .onChange(of: model.projects.project(for: model.current?.id)?.instructionBrief?.revision) { _ in clearImages() }
        .onChange(of: model.draftPrompt) { _ in clearImages() }
        .onChange(of: model.cloudAllowed) { allowed in if !allowed { clearImages() } }
        .onDisappear { clearImages() }
        .fileImporter(isPresented: $imagePicker, allowedContentTypes: [.png, .jpeg], allowsMultipleSelection: true) { result in
            let scope = pickerScope
            pickerScope = nil
            if case .success(let urls) = result, let scope { loadImages(urls, scope: scope) }
        }
        .confirmationDialog("Send to \(provider.host)?", isPresented: Binding(get: { confirming != nil },
            set: { if !$0 { confirming = nil; clearImages() } }), titleVisibility: .visible, presenting: confirming) { turn in
            Button("Send once using \(turn.provider.rawValue)") {
                do { try model.confirmCloud(turn); dismiss() }
                catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) { clearImages() }
        } message: { turn in
            let cap = turn.provider == .plan ? "The plan route doesn’t support output token caps." :
                (turn.provider == .grok ? "Visible output limit of \(turn.budget) tokens; reasoning may use additional tokens." : "Requested output limit of \(turn.budget) tokens.")
            let attachmentSummary = turn.images.isEmpty ? "" :
                "\n\(turn.images.count) normalized JPEG images (\(turn.imageBytes.formatted()) bytes; " +
                turn.images.map { "\($0.width)×\($0.height)" }.joined(separator: ", ") +
                "). These exact images will be sent once to this API. Image data will not be saved or reused."
            let briefSummary = turn.projectBrief.map {
                "\nThe exact reviewed project brief (\($0.text.utf8.count.formatted()) bytes) will be sent to \(turn.provider.host)."
            } ?? ""
            let capacitySummary = turn.catalogLimits.map { limits in
                let input = limits.input.map { "input \($0.formatted()) tokens" } ?? "input maximum not advertised"
                let output = limits.output.map { "output \($0.formatted()) tokens" } ?? "output maximum not advertised"
                return "\nProvider-advertised maximum: " + input + ", " + output + ". Text estimate is not an exact token count."
            } ?? ""
            Text("\(turn.model) · \(turn.provider.billing)\n\(turn.bytes) bytes of text, including \(turn.context.count) earlier messages. \(cap)" +
                 attachmentSummary + briefSummary + capacitySummary + "\nThis exact approval is one use and expires after five minutes. Actual charges and data handling depend on the provider. No other route will be used.")
        }
    }

    private func settings(_ connection: CloudAccounts.Connection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                WorkspaceChoice(label: "Cloud model", icon: "cloud", values: connection.models, selection: $chosen,
                                title: { $0.isEmpty ? "Choose a model" : $0 })
                if accounts.selected != .plan {
                    WorkspaceChoice(label: "Maximum output", icon: "gauge", values: [512, 1024, 2048, 4096, 8192],
                                    selection: $budget, title: { "\($0) tokens" }).frame(width: 161)
                }
            }
            Text("\(connection.label) · \(accounts.selected.billing)").font(.caption).foregroundStyle(.secondary)
            if !chosen.isEmpty && !connection.models.contains(where: { $0.utf8.elementsEqual(chosen.utf8) }) {
                Text("Choose a model from the current catalog. A missing selection is not substituted.").font(.caption).foregroundStyle(Color.warmAccent)
            }
            if let limits=connection.limits[chosen] {
                if let input=limits.input {Text("Provider-advertised input maximum: \(input.formatted()) tokens. Text estimate is approximate; images add tokens.").font(.caption).foregroundStyle(.secondary)}
                if let output=limits.output {
                    Text("Provider-advertised output maximum: \(output.formatted()) tokens.")
                        .font(.caption).foregroundStyle(budget>output ? Color.orange : Color.readableSecondary)
                    if budget>output {Text("Choose a smaller output budget to review this request.").font(.caption).foregroundStyle(Color.warmAccent)}
                }
            } else if !chosen.isEmpty {
                Text("This catalog did not advertise model token maxima. The app's text estimate is approximate, not a provider limit.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var previewInstructions: String {
        let base = model.replyStyle.instructions ?? "Answer the user's request."
        let brief = includeProjectBrief ? ProjectBriefReview(project: model.projects.project(for: model.current?.id)) : nil
        return ProjectBriefReview.instructions(base: base, review: brief) ?? base
    }

    private var contextEstimate: ContextBudgetEstimate {
        let eligible = model.current?.messages.filter { $0.state == .complete } ?? []
        return ContextBudgetEstimate(instructions: previewInstructions,
                                     prompt: model.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                     selected: eligible.filter { include.contains($0.id) }, total: eligible.count,
                                     advertisedContext:accounts.connections[accounts.selected]?.limits[chosen]?.input)
    }

    private func chooseImages() {
        guard let scope = currentImageScope, images.count < CloudImageAttachment.maximumCount, imageLoadID == nil else { return }
        pickerScope = scope
        imagePicker = true
    }

    private func clearImages() {
        imageLoading?.cancel()
        imageLoading = nil; imageLoadID = nil; pickerScope = nil
        images = []; confirming = nil; includeProjectBrief = false
    }

    private func loadImages(_ urls: [URL], scope: ImagePickerScope) {
        guard currentImageScope == scope, imageLoadID == nil else { return }
        guard !urls.isEmpty, urls.count + images.count <= CloudImageAttachment.maximumCount else {
            issue = CloudImageAttachment.Issue.combinedLimit.localizedDescription
            return
        }
        let id = UUID()
        imageLoadID = id; issue = nil
        imageLoading = Task { @MainActor in
            defer { if imageLoadID == id { imageLoadID = nil; imageLoading = nil } }
            do {
                let added = try await CloudImageAttachment.load(urls)
                guard !Task.isCancelled, imageLoadID == id, currentImageScope == scope else { return }
                let combined = images + added
                try CloudImageAttachment.validate(combined)
                images = combined
            } catch {
                guard !Task.isCancelled, imageLoadID == id else { return }
                issue = (error as? CloudImageAttachment.Issue)?.localizedDescription ?? CloudImageAttachment.Issue.file.localizedDescription
            }
        }
    }

    private var context: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                ProjectBriefChoice(project: model.projects.project(for: model.current?.id),
                                   include: $includeProjectBrief, cloud: true)
                Text("Exact instructions · included").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: previewInstructions).font(.callout).textSelection(.enabled)
                Divider()
                Text("Draft · included").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: model.draftPrompt.isEmpty ? "Write a message in chat first." : model.draftPrompt)
                    .textSelection(.enabled)
                Divider()
                CloudImageReviewSection(images: images, enabled: currentImageScope != nil, loading: imageLoadID != nil,
                                        choose: chooseImages, remove: { id in images.removeAll { $0.id == id } })
                if let session = model.current, !session.messages.isEmpty {
                    Divider()
                    Text("Optional earlier messages").font(.headline)
                    ForEach(session.messages.filter { $0.state == .complete }) { message in
                        Toggle(isOn: Binding(get: { include.contains(message.id) }, set: { value in
                            if value { include.insert(message.id) } else { include.remove(message.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.role == .user ? "You" : "Assistant").font(.caption.weight(.medium))
                                Text(verbatim: message.content).font(.callout).textSelection(.enabled)
                            }
                        }.toggleStyle(.checkbox)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }.background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
}
