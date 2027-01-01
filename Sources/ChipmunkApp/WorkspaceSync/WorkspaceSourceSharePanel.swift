#if os(macOS)
import SwiftUI

struct WorkspaceSourceSharePanel: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var coding: CodingWorkspace
    @ObservedObject var host: WorkspaceHost
    var showHeading = true
    @State private var selection: WorkspaceHost.SourceSelection?
    @State private var choose = false
    @State private var issue: String?

    private var ready: Bool {
        !model.resetting && !model.changingProvider && !coding.reading && !coding.showDiff &&
        coding.file != nil && !host.transport.devices.isEmpty
    }
    var body: some View {
        if host.transport.hosting {
            VStack(alignment: .leading, spacing: 10) {
                if showHeading {
                    Divider()
                    Label("Share a source excerpt", systemImage: "doc.text").font(.headline).accessibilityAddTraits(.isHeader)
                }
                Text("Share selected physical lines from the currently open, indexed source. Review the exact text and line endings first; the other device cannot open arbitrary files or edit this excerpt.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let grant = host.sourceGrant {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Selected source excerpt", systemImage: "lock.shield").font(.subheadline.weight(.medium))
                            let peer = host.transport.devices.first { $0.id == grant.device }
                            Text("To \(peer?.name ?? "Selected device") · \(timeline.date < grant.expires ? "Available" : "Expired")")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: grant.snapshot.path).font(.caption.monospaced())
                            if let first = grant.snapshot.firstLine, let last = grant.snapshot.lastLine {
                                Text("Physical lines \(first)–\(last)").font(.caption)
                            }
                            Text(grant.expires, style: .time).font(.caption).foregroundStyle(.secondary)
                            Button("Withdraw source excerpt", role: .destructive) { host.withdrawSource() }.buttonStyle(.bordered)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                Button("Choose current source lines…") {
                    do { selection = try host.sourceSelection(); choose = true; issue = nil }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(.bordered).disabled(!ready)
                    .accessibilityIdentifier("share-current-source-excerpt")
                if !ready {
                    Text("Open a current indexed source file (not a diff) in Code and pair a device first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
            }.sheet(isPresented: $choose, onDismiss: { selection = nil }) {
                if let selection {
                    WorkspaceSourceShareChooser(selection: selection, preferredLine: coding.line, host: host)
                }
            }
        }
    }
}

private struct WorkspaceSourceShareChooser: View {
    let selection: WorkspaceHost.SourceSelection
    @ObservedObject var host: WorkspaceHost
    @Environment(\.dismiss) private var dismiss
    @State private var first: String
    @State private var last: String
    @State private var peerID: UUID?
    @State private var review: WorkspaceHost.SourceSharePreview?
    @State private var issue: String?

    init(selection: WorkspaceHost.SourceSelection, preferredLine: Int?, host: WorkspaceHost) {
        self.selection = selection; self.host = host
        let center = max(1, min(selection.lineCount, preferredLine ?? 1))
        let first = max(1, center - 5)
        _first = State(initialValue: String(first))
        _last = State(initialValue: String(min(selection.lineCount, first + 19)))
    }
    private var peer: DeviceLinkPeer? { host.transport.devices.first { $0.id == peerID } }
    private func line(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(value),
              (1...selection.lineCount).contains(number) else { return nil }
        return number
    }
    private var range: ClosedRange<Int>? {
        guard let left = line(first), let right = line(last), right >= left,
              right - left + 1 <= SyncCodingSourceExcerpt.maximumLines else { return nil }
        return left...right
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let review {
                Label("Review exact source disclosure", systemImage: "lock.shield").font(.title2.bold())
                Text("To: " + review.peerName).font(.headline)
                Text(verbatim: review.projection.path).font(.callout.monospaced()).textSelection(.enabled)
                Text("Review every selected line below, including its ending. Source can contain private text or credentials. The device receives only this excerpt, and the Mac checks the exact file version before every delivery. No file access or write is granted.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("The share expires within 15 minutes. File version, project, session or provider changes end access. Previously viewed or copied bytes cannot be recalled.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(review.projection.lines) { row in
                            HStack(alignment: .top, spacing: 10) {
                                Text(String(row.number)).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .frame(minWidth: 40, alignment: .trailing)
                                Text(verbatim: row.text.isEmpty ? " " : row.text)
                                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(row.ending.title).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }.padding(.horizontal, 8)
                        }
                    }.padding(.vertical, 8)
                }.background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("source-excerpt-exact-preview")
                HStack {
                    Button("Back to range") { host.cancelSourceShare(review.id); self.review = nil; issue = nil }
                    Spacer()
                    Button("Share exact source excerpt") {
                        do { try host.confirmSourceShare(review.id); issue = nil; dismiss() }
                        catch { issue = error.localizedDescription; self.review = nil }
                    }.buttonStyle(.borderedProminent)
                }
            } else {
                Text("Choose physical source lines").font(.title2.bold())
                Text(verbatim: selection.path).font(.headline.monospaced()).textSelection(.enabled)
                Text("\(selection.lineCount) physical lines in the selected version (LF, CRLF or CR). Display wrapping and the trailing empty editor row do not add source lines.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("First line")
                    TextField("1", text: $first).textFieldStyle(.roundedBorder).frame(width: 90)
                    Text("Last line")
                    TextField("Last", text: $last).textFieldStyle(.roundedBorder).frame(width: 90)
                    Spacer()
                }
                Text("Up to \(SyncCodingSourceExcerpt.maximumLines) lines / 64 KB. Incomplete UTF-8, hidden controls and unusual line separators are not silently changed or truncated.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Paired device", selection: $peerID) {
                    Text("Choose a device").tag(UUID?.none)
                    ForEach(host.transport.devices) { item in Text(verbatim: item.name).tag(Optional(item.id)) }
                }
                Spacer(minLength: 0)
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Review exact selected bytes…") {
                        guard let peer, let range else { return }
                        do {
                            review = try host.prepareSourceShare(selection, first: range.lowerBound, last: range.upperBound, with: peer)
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(peer == nil || range == nil)
                }
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange) }
        }.padding(22).frame(width: 710, height: 590)
            .onDisappear { if let review { host.cancelSourceShare(review.id) } }
    }
}
#endif
