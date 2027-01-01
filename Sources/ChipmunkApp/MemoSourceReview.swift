import Foundation
import SwiftUI

/// Separates reading a file from accepting its text as evidence. Every
/// candidate is initially unselected; the owner explicitly chooses copies.
struct MemoSourceBatch: Identifiable, Sendable {
    struct Candidate: Identifiable, Sendable {
        let id: UUID
        let title: String
        let note: MemoSource?
        let problem: String?

        init(note: MemoSource) {
            id = UUID()
            title = note.title
            self.note = note
            problem = nil
        }

        init(title: String, problem: String) {
            id = UUID()
            self.title = title
            note = nil
            self.problem = problem
        }
    }

    enum Issue: String, LocalizedError {
        case count = "Choose no more files than the remaining source slots."
        case duplicate = "Select each source file only once."
        case invalid = "Review and include at least one available source."
        case budget = "Choose up to six distinct notes under 80 KB combined. Uncheck a source to continue."
        case changed = "Your project or source list changed. Review the files again."
        var errorDescription: String? { rawValue }
    }

    let id = UUID()
    let candidates: [Candidate]

    /// Sequential local extraction bounds concurrent PDF/OCR work and keeps
    /// source results in the order chosen. Per-file failures stay visible
    /// rather than silently dropping an intended reference.
    static func load(_ urls: [URL], remaining: Int) async throws -> Self {
        guard (1...6).contains(remaining), !urls.isEmpty, urls.count <= remaining else { throw Issue.count }
        guard Set(urls.map(\.standardizedFileURL)).count == urls.count else { throw Issue.duplicate }
        var candidates: [Candidate] = []
        for url in urls {
            try Task.checkCancellation()
            do {
                let extracted = try await ComposerReference.load(url)
                try Task.checkCancellation()
                let origin: MemoSource.Origin
                switch extracted.source {
                case .text: origin = .text
                case .pdf: origin = .pdf
                case .image: origin = .imageOCR
                }
                let note = MemoSource(title: url.lastPathComponent, text: extracted.text, origin: origin)
                candidates.append(Candidate(note: note))
            } catch {
                try Task.checkCancellation()
                candidates.append(Candidate(title: url.lastPathComponent, problem: error.localizedDescription))
            }
        }
        return Self(candidates: candidates)
    }

    func accepted(_ selected: Set<UUID>, existing: [MemoSource]) throws -> [MemoSource] {
        let chosen = candidates.filter { selected.contains($0.id) }
        guard !selected.isEmpty, chosen.count == selected.count,
              chosen.allSatisfy({ $0.note != nil }) else { throw Issue.invalid }
        let next = existing + chosen.compactMap(\.note)
        guard MemoSource.validate(next) else { throw Issue.budget }
        return next
    }
}

struct MemoSourceReviewSheet: View {
    let batch: MemoSourceBatch
    let existing: [MemoSource]
    let accept: (Set<UUID>) throws -> Void
    @State private var included = Set<UUID>()
    @State private var viewed: UUID?
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    private var current: MemoSourceBatch.Candidate? {
        batch.candidates.first { $0.id == viewed } ?? batch.candidates.first
    }

    private var acceptedNotes: [MemoSource]? { try? batch.accepted(included, existing: existing) }
    private var bytes: Int {
        MemoSource.bytes(existing + batch.candidates.filter { included.contains($0.id) }.compactMap(\.note))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "doc.text.magnifyingglass", title: "Review source copies",
                         detail: "Only explicitly included text will be saved with the memo. No original file is uploaded or passed to the model.")
            HSplitView {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(batch.candidates) { item in
                            Button {
                                viewed = item.id
                                issue = nil
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: item.note == nil ? "exclamationmark.triangle" :
                                          included.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(item.note == nil ? Color.orange : Color.readableSecondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.title).lineLimit(2).font(.callout.weight(.medium))
                                        Text(item.note.map { ByteCountFormatter.string(fromByteCount: Int64($0.text.utf8.count), countStyle: .file) } ?? "Couldn’t read")
                                            .font(.caption).foregroundStyle(Color.readableSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(8).background(current?.id == item.id ? Color.primary.opacity(0.09) : Color.clear,
                                                       in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(current?.id == item.id ? .isSelected : [])
                        }
                    }
                }.frame(minWidth: 170, idealWidth: 210)
                VStack(alignment: .leading, spacing: 9) {
                    if let current {
                        Text(verbatim: current.title).font(.headline).lineLimit(2)
                        if let note = current.note {
                            Text(note.origin?.detail ?? "Copied text").font(.caption).foregroundStyle(Color.readableSecondary)
                            ScrollView {
                                Text(verbatim: note.text).font(.system(.callout)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                            }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                            Toggle("Include this source", isOn: Binding(
                                get: { included.contains(current.id) },
                                set: { include in
                                    if include { included.insert(current.id) }
                                    else { included.remove(current.id) }
                                    issue = nil
                                }
                            )).toggleStyle(.checkbox)
                        } else {
                            Text(current.problem ?? "Couldn’t read this file.").foregroundStyle(Color.orange)
                            Spacer()
                        }
                    }
                }.padding(.leading, 8).frame(minWidth: 310, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(height: 320)
            Text("\(included.count) new · \(existing.count + included.count) of 6 sources · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) of 80 KB")
                .font(.caption).foregroundStyle(bytes > 80_000 ? Color.orange : Color.readableSecondary)
            if let issue { Text(issue).font(.caption).foregroundStyle(Color.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                Spacer()
                Button("Add included sources") {
                    do { try accept(included); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary)).disabled(acceptedNotes == nil)
            }
        }.padding(22).frame(width: 735)
    }
}
