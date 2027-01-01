import SwiftUI

/// Local organization only: labels and directional links never grant model
/// context, folder reads, plugin permissions or access on another device.
struct ArtifactMetadata: Codable, Equatable {
    static let maxTags = 12
    static let maxLinks = 12
    var tags: [String] = []
    var related: [UUID] = []

    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func tag(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 40, value.utf8.count <= 128,
              value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return value
    }

    func valid(for artifactID: UUID) -> Bool {
        tags.count <= Self.maxTags && related.count <= Self.maxLinks &&
        tags.allSatisfy { Self.tag($0) == $0 } && Set(tags.map(Self.key)).count == tags.count &&
        Set(related).count == related.count && !related.contains(artifactID)
    }

    @discardableResult mutating func addTag(_ name: String) -> Bool {
        guard tags.count < Self.maxTags, let value = Self.tag(name), !tags.contains(where: { Self.key($0) == Self.key(value) }) else { return false }
        tags.append(value)
        return true
    }

    static func availableTags(in items: [Artifact]) -> [String] {
        var labels: [String: String] = [:]
        for item in items.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            for name in item.tags where labels[key(name)] == nil { labels[key(name)] = name }
        }
        return labels.values.sorted {
            let result = $0.localizedStandardCompare($1)
            return result == .orderedSame ? $0 < $1 : result == .orderedAscending
        }
    }
}

struct ArtifactMetadataSheet: View {
    let original: Artifact
    @ObservedObject var library: ArtifactLibrary
    @State private var metadata: ArtifactMetadata
    @State private var newTag = ""
    @State private var search = ""
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(original: Artifact, library: ArtifactLibrary) {
        self.original = original
        self.library = library
        _metadata = State(initialValue: original.metadata ?? ArtifactMetadata())
    }

    private var candidates: [Artifact] {
        library.items.filter { item in
            item.id != original.id && (search.isEmpty || item.displayTitle.localizedStandardContains(search)
                                       || item.tags.contains { $0.localizedStandardContains(search) })
        }.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    private var missing: [UUID] {
        metadata.related.filter { id in !library.items.contains { $0.id == id } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "tag", title: "Organize artifact", detail: original.displayTitle)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Tags").font(.headline)
                    HStack {
                        TextField("New tag", text: $newTag).onSubmit { add() }
                        Button("Add") { add() }.disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(metadata.tags, id: \.self) { tag in
                                HStack {
                                    Image(systemName: "tag").foregroundStyle(Color.readableSecondary)
                                    Text(verbatim: tag).lineLimit(2)
                                    Spacer()
                                    Button { metadata.tags.removeAll { $0 == tag } } label: { Image(systemName: "xmark.circle.fill") }
                                        .buttonStyle(.plain).accessibilityLabel("Remove tag \(tag)")
                                }.padding(6)
                            }
                            if metadata.tags.isEmpty {
                                Text("Add labels such as Research, Draft or Review.").font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                        }
                    }.frame(maxHeight: .infinity)
                    Text("\(metadata.tags.count) of 12 · 40 characters each").font(.caption).foregroundStyle(Color.readableSecondary)
                }.frame(width: 225)
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    Text("Related artifacts").font(.headline)
                    TextField("Find by title or tag", text: $search)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(missing, id: \.self) { id in
                                HStack {
                                    Label("Removed artifact", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(Color.readableSecondary)
                                    Spacer()
                                    Button("Remove link") { metadata.related.removeAll { $0 == id } }.buttonStyle(.link)
                                }.padding(6)
                            }
                            ForEach(candidates) { item in
                                Toggle(isOn: Binding(get: { metadata.related.contains(item.id) }, set: { linked in
                                    if linked, !metadata.related.contains(item.id), metadata.related.count < ArtifactMetadata.maxLinks {
                                        metadata.related.append(item.id)
                                    } else if !linked { metadata.related.removeAll { $0 == item.id } }
                                })) {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.kind.symbol).foregroundStyle(item.kind.color)
                                        Text(verbatim: item.displayTitle).lineLimit(2)
                                    }
                                }.toggleStyle(.checkbox).padding(5)
                                    .disabled(!metadata.related.contains(item.id) && metadata.related.count >= ArtifactMetadata.maxLinks)
                            }
                            if candidates.isEmpty && missing.isEmpty {
                                Text("No other artifacts match.").font(.caption).foregroundStyle(Color.readableSecondary)
                            }
                        }
                    }.frame(maxHeight: .infinity)
                    Text("\(metadata.related.count) of 12 · directional links").font(.caption).foregroundStyle(Color.readableSecondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 270)
            Text("Organization stays in this library. Linking an item does not copy its contents, send it to a model or grant access to files.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Save organization") {
                    do { try library.organize(original, metadata: metadata); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(!metadata.valid(for: original.id) || metadata == (original.metadata ?? ArtifactMetadata()))
            }
        }.padding(22).frame(width: 670)
    }

    private func add() {
        if metadata.addTag(newTag) { newTag = ""; issue = nil }
        else { issue = "Use a unique nonempty tag up to 40 characters (128 bytes), without line breaks; maximum 12." }
    }
}
