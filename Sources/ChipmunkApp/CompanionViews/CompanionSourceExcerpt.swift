import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Exact selected bytes, displayed with physical line numbers. Neither this
/// viewer nor its literal find/copy action opens another file or requests a
/// broader share. The current grant must still be live at copy time.
struct CompanionSourceExcerpt: View {
    let excerpt: SyncCodingSourceExcerpt
    @EnvironmentObject private var client: WorkspaceClient
    @State private var query = ""
    @State private var matchCase = false
    @State private var matchesPosition = 0
    @State private var showEndings = false
    @State private var copied = false

    private var matching: [Int] {
        let term = query
        guard !term.isEmpty, term.utf8.count <= 256, !term.contains(where: \.isNewline) else { return [] }
        return excerpt.lines.compactMap { row in
            let options: String.CompareOptions = matchCase ? .literal : [.literal, .caseInsensitive]
            return row.text.range(of: term, options: options) != nil ? row.number : nil
        }
    }

    var body: some View {
        let matches = matching
        let matchSet = Set(matches)
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Selected source · live link", systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                Text(verbatim: excerpt.path).font(.headline.monospaced()).fixedSize(horizontal: false, vertical: true)
                if let first = excerpt.firstLine, let last = excerpt.lastLine {
                    Text("Physical lines \(first)–\(last) · \(excerpt.exactText.utf8.count) UTF-8 bytes")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Available until \(excerpt.expires.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("These are exactly the source bytes reviewed on the Mac. The Mac rechecks the original file version on each delivery; no other file, edit or check is authorized.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { copy() } label: {
                    Label(copied ? "Copied exact excerpt locally" : "Copy exact excerpt locally",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(.bordered).accessibilityIdentifier("copy-shared-source")
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 9) {
                    TextField("Find within selected lines", text: $query).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("shared-source-find")
                    HStack {
                        Toggle("Match case", isOn: $matchCase).font(.caption)
                        Spacer()
                        Button {
                            guard !matches.isEmpty else { return }
                            matchesPosition = (matchesPosition + matches.count - 1) % matches.count
                            proxy.scrollTo(matches[matchesPosition], anchor: .center)
                        } label: { Image(systemName: "chevron.up").frame(minWidth: 44, minHeight: 44) }
                            .buttonStyle(.plain).disabled(matches.isEmpty).accessibilityLabel("Previous matching line")
                        Button {
                            guard !matches.isEmpty else { return }
                            matchesPosition = (matchesPosition + 1) % matches.count
                            proxy.scrollTo(matches[matchesPosition], anchor: .center)
                        } label: { Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44) }
                            .buttonStyle(.plain).disabled(matches.isEmpty).accessibilityLabel("Next matching line")
                    }
                    if !query.isEmpty {
                        Text(matches.isEmpty ? "No matching selected lines" : "\(min(matchesPosition + 1, matches.count)) of \(matches.count) matching lines")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Show physical line endings", isOn: $showEndings).font(.caption)
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(excerpt.lines) { line in
                                HStack(alignment: .top, spacing: 10) {
                                    Text(String(line.number)).font(.caption.monospaced()).foregroundStyle(.secondary)
                                        .frame(minWidth: 42, alignment: .trailing)
                                    Text(verbatim: line.text.isEmpty ? " " : line.text)
                                        .font(.system(.body, design: .monospaced)).fixedSize(horizontal: true, vertical: false)
                                    if showEndings { Text(line.ending.title).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(matchSet.contains(line.number) ?
                                            Color.companionAccent.opacity(matches.indices.contains(matchesPosition) && matches[matchesPosition] == line.number ? 0.24 : 0.10)
                                            : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .accessibilityLabel("Line \(line.number): \(line.text)")
                                .id(line.number)
                            }
                        }.padding(.vertical, 8)
                    }.frame(minHeight: 200, maxHeight: 460)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("shared-source-lines")
                }
                .onChange(of: matches) { values in
                    matchesPosition = 0
                    if let first = values.first { proxy.scrollTo(first, anchor: .center) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
        }.accessibilityIdentifier("phoneSharedSourceExcerpt")
    }

    private func copy() {
        let now = Date()
        guard client.connected, client.online, excerpt.available(at: now),
              let doc = client.document, doc.ref == excerpt.ref, doc.actions.isEmpty,
              let current = doc.sourceExcerpt, current.ref == excerpt.ref, current.available(at: now),
              current.path.utf8.elementsEqual(excerpt.path.utf8),
              current.firstLine == excerpt.firstLine, current.lastLine == excerpt.lastLine,
              current.exactText.utf8.elementsEqual(excerpt.exactText.utf8) else { return }
        #if os(iOS)
        UIPasteboard.general.setObjects([excerpt.exactText as NSString], localOnly: true, expirationDate: excerpt.expires)
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(excerpt.exactText, forType: .string)
        #endif
        copied = true
    }
}
