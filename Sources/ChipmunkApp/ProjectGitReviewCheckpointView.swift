import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Offline checkpoint replay only. No project URL, model or mutation action
/// is provided. The user explicitly picks one bounded source packet.
struct ProjectGitReviewCheckpointView: View {
    @ObservedObject var model: ChatViewModel
    @State private var checkpoint: ProjectGitReviewCheckpoint?
    @State private var selected: String?
    @State private var fileLabel: String?
    @State private var issue: String?
    @State private var notice: String?
    @State private var loading = false
    @State private var showPatch = false
    @State private var showManifest = false
    @State private var loadTask: Task<Void, Never>?

    private var entry: ProjectGitReviewCheckpoint.Entry? { checkpoint?.entries.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SheetHeading(icon: "doc.badge.clock", title: "Offline Git review", detail: "Portable verified checkpoint")
            HStack {
                Text("Open a .chipgitreview file to replay its exact reviewed changes in a disposable local tree. The packet contains complete, unencrypted source versions. It never links a repository, grants access, or sends a model request.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Open checkpoint…") { choose() }.buttonStyle(ActionStyle(.primary)).disabled(loading)
                if loading {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { loadTask?.cancel() }.buttonStyle(ActionStyle(.quiet))
                }
            }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout).textSelection(.enabled) }
            if let checkpoint {
                checkpointDetails(checkpoint)
                HSplitView {
                    paths(checkpoint).frame(minWidth: 200, idealWidth: 245)
                    if let entry {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(verbatim: entry.path).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer()
                                Button(showPatch ? "Show source versions" : "Show exact patch") { showPatch.toggle() }.buttonStyle(ActionStyle(.secondary, compact: true))
                            }
                            if showPatch {
                                sourceScroll(checkpoint.patch.text)
                            } else {
                                HStack(alignment: .top, spacing: 12) {
                                    versionPane("Before", entry.before)
                                    Divider()
                                    versionPane("After", entry.after)
                                }
                            }
                        }.frame(minWidth: 550, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                if let notice { Label(notice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(Color.readableSecondary) }
            } else if !loading {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "doc.badge.clock").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("No review checkpoint open").font(.headline)
                    Text("Create one from Export verified patch in Working changes or Commit history.").foregroundStyle(.secondary).font(.callout)
                }.frame(maxWidth: .infinity)
                Spacer()
            } else { Spacer() }
        }.padding(20)
         .onDisappear { loadTask?.cancel(); loadTask = nil }
    }

    private func checkpointDetails(_ item: ProjectGitReviewCheckpoint) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Local replay matched exact bytes and modes", systemImage: "checkmark.seal").font(.callout.weight(.semibold))
                Spacer()
                Button("Save verified .patch…") { savePatch(item) }.buttonStyle(ActionStyle(.secondary, compact: true))
                Button("Close checkpoint") { checkpoint = nil; selected = nil; fileLabel = nil; notice = nil; issue = nil }
                    .buttonStyle(ActionStyle(.quiet, compact: true))
            }
            Text(verbatim: (fileLabel ?? "") + " · " + item.title + " · " + item.context)
                .font(.caption).textSelection(.enabled)
            Text(verbatim: "Envelope SHA-256: " + item.checksum).font(.caption2.monospaced()).textSelection(.enabled)
            Text(verbatim: "Patch SHA-256: " + item.patch.digest).font(.caption2.monospaced()).textSelection(.enabled)
            Text("Digest verification proves matching stored bytes, not who created the checkpoint or whether its source claims are true. The renderer can visually normalize line endings.")
                .font(.caption2).foregroundStyle(.secondary)
            DisclosureGroup("Recorded source summary (unverified origin)", isExpanded: $showManifest) {
                ScrollView { Text(verbatim: item.sourceSummary).font(.caption2.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 100)
            }.font(.caption)
        }.padding(10).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func paths(_ item: ProjectGitReviewCheckpoint) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Reviewed paths · " + item.entries.count.formatted()).font(.caption.weight(.semibold))
            List(item.entries, selection: $selected) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.path).lineLimit(2).font(.callout)
                    Text(row.before == nil ? "Added" : row.after == nil ? "Deleted" : "Modified").font(.caption2).foregroundStyle(.secondary)
                }.tag(row.id)
            }.listStyle(.sidebar)
        }
    }

    private func versionPane(_ title: String, _ source: ProjectGitReviewCheckpoint.Version?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            if let source {
                Text(verbatim: source.mode + " · " + source.bytes.count.formatted() + " bytes").font(.caption2)
                Text(verbatim: source.sha256).font(.caption2.monospaced()).lineLimit(2).textSelection(.enabled)
                sourceScroll(String(decoding: source.bytes, as: UTF8.self))
            } else {
                Text("Path absent").font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sourceScroll(_ text: String) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(verbatim: text.isEmpty ? "(empty file)" : text).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .topLeading).padding(8)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ProjectGitReviewCheckpoint.fileExtension) ?? .data]
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.prompt = "Open offline checkpoint"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        checkpoint = nil; selected = nil; issue = nil; notice = nil; loading = true; showPatch = false; showManifest = false
        loadTask = Task { @MainActor in
            defer { loading = false; loadTask = nil }
            do {
                let opened = try await ProjectGitReviewCheckpoint.reopen(ProjectGitReviewCheckpoint.read(from: url))
                guard !Task.isCancelled else { return }
                checkpoint = opened; selected = opened.entries.first?.id; fileLabel = url.lastPathComponent
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func savePatch(_ item: ProjectGitReviewCheckpoint) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "patch") ?? .data]
        panel.nameFieldStringValue = "Chipmunk replayed.patch"
        panel.prompt = "Export verified patch"
        guard panel.runModal() == .OK, let url = panel.url, checkpoint?.id == item.id else { return }
        do {
            try model.libraries?.checkDestination(url)
            try item.patch.writeNew(to: url)
            notice = "Saved verified patch: " + url.lastPathComponent; issue = nil
        } catch { issue = error.localizedDescription }
    }
}
