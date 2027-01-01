import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Full current/revision/source text is reviewable before a packet is
/// exported or imported. This preview never executes artifact code.
private struct PacketDocumentPreview: View {
    enum Mode: String, CaseIterable { case current = "Current", versions = "Versions", sources = "Sources" }
    let document: ArtifactPortableCopy
    let related: [String]
    @State private var mode = Mode.current
    @State private var version = 0
    @State private var source = 0

    private var value: String {
        switch mode {
        case .current: return document.body
        case .versions: return document.revisions.indices.contains(version) ? document.revisions[version].body : "No saved versions included."
        case .sources: return document.sources.indices.contains(source) ? document.sources[source].text : "No copied source notes included."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: document.displayTitle).font(.headline).lineLimit(2)
            Text(document.summary).font(.caption).foregroundStyle(Color.readableSecondary)
            Picker("Review", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented)
            if mode == .versions, !document.revisions.isEmpty {
                Picker("Version", selection: $version) {
                    ForEach(Array(document.revisions.enumerated()), id: \.offset) { index, item in
                        Text("\(index + 1) · \(item.label) · \(item.created.formatted(date: .abbreviated, time: .shortened))").tag(index)
                    }
                }
                if document.revisions.indices.contains(version) {
                    Text(verbatim: document.revisions[version].title).font(.caption.weight(.medium)).lineLimit(1)
                }
            }
            if mode == .sources, !document.sources.isEmpty {
                Picker("Source", selection: $source) {
                    ForEach(Array(document.sources.enumerated()), id: \.offset) { index, item in
                        Text("[\(index + 1)] \(item.title)").tag(index)
                    }
                }
                if document.sources.indices.contains(source) {
                    Text(document.sources[source].origin?.detail ?? "Copied source text").font(.caption)
                        .foregroundStyle(Color.readableSecondary)
                }
            }
            ScrollView {
                Text(verbatim: value.isEmpty ? "[Empty text]" : value)
                    .font(document.kind == .code ? .system(.callout, design: .monospaced) : .callout)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            if !related.isEmpty {
                Label("Links: " + related.joined(separator: ", "), systemImage: "link")
                    .font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(3)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ArtifactPacketExportSheet: View {
    let available: [Artifact]
    @ObservedObject var library: ArtifactLibrary
    let libraries: LibraryLocations?
    @State private var selected = Set<UUID>()
    @State private var previewID: UUID?
    @State private var includeHistory = false
    @State private var includeSources = false
    @State private var includeLinks = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    private var chosen: [Artifact] { available.filter { selected.contains($0.id) } }
    private var current: Artifact? { available.first { $0.id == previewID } ?? available.first }

    private func makePacket() throws -> ArtifactPacket {
        try ArtifactPacket(items: chosen, includeHistory: includeHistory, includeSources: includeSources, includeLinks: includeLinks)
    }

    var body: some View {
        let validPacket = try? makePacket()
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "shippingbox", title: "Export artifact packet",
                         detail: "Choose 2–20 artifacts from the current collection filters. Nothing is included until checked.")
            HSplitView {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(available) { item in
                            HStack(alignment: .top, spacing: 7) {
                                Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { chosen in
                                    if chosen, selected.count < ArtifactPacket.maximumItems { selected.insert(item.id) }
                                    else if !chosen { selected.remove(item.id) }
                                    previewID = item.id
                                    issue = nil
                                })) { EmptyView() }
                                    .toggleStyle(.checkbox)
                                    .disabled(!selected.contains(item.id) && selected.count >= ArtifactPacket.maximumItems)
                                    .accessibilityLabel("Include \(item.displayTitle)")
                                Button {
                                    previewID = item.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.displayTitle).lineLimit(2).font(.callout.weight(.medium))
                                        Text(item.kind.rawValue + " · " + ByteCountFormatter.string(fromByteCount: Int64(item.body.utf8.count), countStyle: .file))
                                            .font(.caption).foregroundStyle(Color.readableSecondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }.padding(6)
                                .background(current?.id == item.id ? Color.primary.opacity(0.09) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.frame(minWidth: 185, idealWidth: 240)
                if let current {
                    PacketDocumentPreview(document: ArtifactPortableCopy(current, includeHistory: includeHistory, includeSources: includeSources),
                                          related: includeLinks ? current.relatedIDs.compactMap { id in
                                              chosen.first(where: { $0.id == id })?.displayTitle
                                          } : [])
                        .padding(.leading, 8).frame(minWidth: 305).id(current.id)
                }
            }.frame(height: 305)
            VStack(alignment: .leading, spacing: 5) {
                Toggle("Include saved versions of checked artifacts", isOn: $includeHistory)
                Toggle("Include copied source notes of checked artifacts", isOn: $includeSources)
                Toggle("Retain links only between checked artifacts", isOn: $includeLinks)
            }.toggleStyle(.checkbox)
            Text(validPacket?.summary ?? "\(chosen.count) checked · choose 2–20 artifacts and stay under 16 MB.")
                .font(.caption.weight(.medium)).foregroundStyle(validPacket == nil && chosen.count >= 2 ? Color.orange : Color.readableSecondary)
            Label("The packet is unencrypted. Tags, pins, project links, account access and original local IDs are excluded. Save or share only with your intended recipients.", systemImage: "lock.open")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Choose export location…") { export() }.buttonStyle(ActionStyle(.primary)).disabled(validPacket == nil)
            }
        }.padding(22).frame(width: 780)
    }

    private func export() {
        do {
            let packet = try makePacket()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [ArtifactPacket.contentType]
            panel.nameFieldStringValue = "Artifact collection.chippacket"
            panel.prompt = "Export packet"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            guard !library.loadFailed, chosen.allSatisfy({ captured in
                guard let now = library.items.first(where: { $0.id == captured.id }) else { return false }
                return now == captured && now.body.utf8.elementsEqual(captured.body.utf8) &&
                    now.title.utf8.elementsEqual(captured.title.utf8)
            }) else { throw ArtifactPacket.Issue.changed }
            try libraries?.checkDestination(url)
            try packet.write(to: url)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

struct ArtifactPacketImportSheet: View {
    let packet: ArtifactPacket
    @ObservedObject var library: ArtifactLibrary
    @State private var number = 1
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            SheetHeading(icon: "shippingbox", title: "Review artifact packet",
                         detail: "Inspect every document and its included copies before importing. All items are created together or none are.")
            Text(packet.summary).font(.callout.weight(.medium))
            HSplitView {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(packet.entries) { entry in
                            Button {
                                number = entry.number
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(entry.number). \(entry.document.displayTitle)").font(.callout.weight(.medium)).lineLimit(2)
                                    Text(entry.document.kind.rawValue + " · \(entry.document.revisions.count) \(entry.document.revisions.count == 1 ? "version" : "versions") · \(entry.document.sources.count) \(entry.document.sources.count == 1 ? "source" : "sources")")
                                        .font(.caption).foregroundStyle(Color.readableSecondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(7)
                                    .background(number == entry.number ? Color.primary.opacity(0.09) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).accessibilityAddTraits(number == entry.number ? .isSelected : [])
                        }
                    }
                }.frame(minWidth: 190, idealWidth: 245)
                if let entry = packet.entries.first(where: { $0.number == number }) {
                    PacketDocumentPreview(document: entry.document, related: entry.related.compactMap { value in
                        packet.entries.first(where: { $0.number == value }).map { "\($0.number). \($0.document.displayTitle)" }
                    }).padding(.leading, 8).frame(minWidth: 305).id(entry.number)
                }
            }.frame(height: 320)
            Text("Import creates new unfiled artifacts and fresh revision/source identities. Included relationships connect only these new copies. Existing items, projects, permissions and accounts are unchanged. Treat the packet as untrusted text; nothing runs or sends.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Import all \(packet.entries.count) artifacts") {
                    do { _ = try library.importPacket(packet); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(22).frame(width: 780)
    }
}
