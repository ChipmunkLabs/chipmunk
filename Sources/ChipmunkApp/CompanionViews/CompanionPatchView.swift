import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A bounded, strict unified-diff index for navigation only. All rows retain
/// their original prefix, and each old/new line number is derived from the
/// validated hunk header. Never synthesize or hide the full patch for approval.
struct CompanionPatchIndex: Equatable {
    static let maximumBytes = 256 * 1024
    static let maximumLines = 20_000
    static let maximumHunks = 1_000

    struct Row: Equatable, Identifiable {
        enum Kind: Equatable { case context, addition, removal, marker }
        let id: Int
        let kind: Kind
        let text: String
        let oldLine: Int?
        let newLine: Int?
    }
    struct Hunk: Equatable, Identifiable {
        let id: Int
        let fileLabel: String
        let header: String
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
        fileprivate(set) var rows: [Row] = []
        var additions: Int { rows.filter { $0.kind == .addition }.count }
        var removals: Int { rows.filter { $0.kind == .removal }.count }
    }
    let hunks: [Hunk]
    var additions: Int { hunks.reduce(0) { $0 + $1.additions } }
    var removals: Int { hunks.reduce(0) { $0 + $1.removals } }

    static func parse(_ patch: String) -> Self? {
        guard !patch.isEmpty, patch.utf8.count <= maximumBytes, !patch.utf8.contains(0) else { return nil }
        // LF is an ASCII byte, not a Character: CRLF can be a single Swift
        // grapheme. Normalize only the line separator for display, never the
        // original source/copy/review text.
        var chunks = patch.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let trailingLF = patch.utf8.last == 10
        if trailingLF && chunks.last?.isEmpty == true { chunks.removeLast() }
        guard chunks.count <= maximumLines else { return nil }
        var hunks: [Hunk] = []
        var remainingOld = 0, remainingNew = 0, oldCursor = 0, newCursor = 0
        var pendingOldHeader: String?
        var awaitingHunk = false
        var fileLabel = "Patch without a file header"
        var lastWasSource = false
        for (position, chunk) in chunks.enumerated() {
            var bytes = Array(chunk)
            if bytes.last == 13 && (position < chunks.count - 1 || trailingLF) { bytes.removeLast() }
            let line = String(decoding: bytes, as: UTF8.self)
            if line.hasPrefix("@@") {
                guard remainingOld == 0, remainingNew == 0, pendingOldHeader == nil,
                      hunks.count < maximumHunks, let range = hunkHeader(line) else { return nil }
                awaitingHunk = false
                hunks.append(Hunk(id: position, fileLabel: fileLabel, header: line,
                                  oldStart: range.old.0, oldCount: range.old.1,
                                  newStart: range.new.0, newCount: range.new.1))
                oldCursor = range.old.0; remainingOld = range.old.1
                newCursor = range.new.0; remainingNew = range.new.1
                lastWasSource = false
                continue
            }
            if line == "\\ No newline at end of file" {
                guard lastWasSource, !hunks.isEmpty else { return nil }
                hunks[hunks.count - 1].rows.append(.init(id: position, kind: .marker, text: line, oldLine: nil, newLine: nil))
                lastWasSource = false
                continue
            }
            if remainingOld == 0 && remainingNew == 0 {
                // A header-like line inside a declared hunk is source, not
                // metadata. Outside a hunk paired file headers are exact text.
                if line.hasPrefix("diff --git ") {
                    guard pendingOldHeader == nil, !awaitingHunk else { return nil }
                    fileLabel = "Patch without a file header"
                } else if line.hasPrefix("--- ") {
                    guard pendingOldHeader == nil, !awaitingHunk else { return nil }
                    let label = String(line.dropFirst(4)); guard !label.isEmpty else { return nil }
                    pendingOldHeader = label
                } else if line.hasPrefix("+++ ") {
                    guard let old = pendingOldHeader, !awaitingHunk else { return nil }
                    let new = String(line.dropFirst(4)); guard !new.isEmpty else { return nil }
                    fileLabel = new == "/dev/null" ? old : new
                    pendingOldHeader = nil; awaitingHunk = true
                } else {
                    guard pendingOldHeader == nil, !awaitingHunk,
                          ![Character("+"), "-", " ", "\\"].contains(line.first ?? "\n") else { return nil }
                }
                lastWasSource = false
                continue
            }
            guard !hunks.isEmpty else { return nil }
            let row: Row
            switch line.first {
            case " ":
                guard remainingOld > 0, remainingNew > 0 else { return nil }
                row = .init(id: position, kind: .context, text: line, oldLine: oldCursor, newLine: newCursor)
                remainingOld -= 1; remainingNew -= 1; oldCursor += 1; newCursor += 1
            case "-":
                guard remainingOld > 0 else { return nil }
                row = .init(id: position, kind: .removal, text: line, oldLine: oldCursor, newLine: nil)
                remainingOld -= 1; oldCursor += 1
            case "+":
                guard remainingNew > 0 else { return nil }
                row = .init(id: position, kind: .addition, text: line, oldLine: nil, newLine: newCursor)
                remainingNew -= 1; newCursor += 1
            default: return nil
            }
            hunks[hunks.count - 1].rows.append(row)
            lastWasSource = true
        }
        guard !hunks.isEmpty, remainingOld == 0, remainingNew == 0,
              pendingOldHeader == nil, !awaitingHunk else { return nil }
        return Self(hunks: hunks)
    }

    private static func hunkHeader(_ line: String) -> (old: (Int, Int), new: (Int, Int))? {
        let parts = line.split(separator: " ")
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@",
              let old = range(parts[1], sign: "-"), let new = range(parts[2], sign: "+") else { return nil }
        return (old, new)
    }
    private static func range(_ token: Substring, sign: Character) -> (Int, Int)? {
        guard token.first == sign else { return nil }
        let parts = token.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let start = Int(parts[0]), start >= 0 else { return nil }
        let length: Int
        if parts.count == 1 { length = 1 }
        else { guard let count = Int(parts[1]), count >= 0 else { return nil }; length = count }
        guard (length == 0 || start > 0), start <= Int.max - length else { return nil }
        return (start, length)
    }
}

/// Retain the public contract name used by the previous phone view/tests.
struct CompanionPatchStats: Equatable {
    let hunks: Int
    let additions: Int
    let removals: Int
    let hasExactCounts: Bool
    init(_ patch: String) {
        let index = CompanionPatchIndex.parse(patch)
        hunks = index?.hunks.count ?? 0
        additions = index?.additions ?? 0
        removals = index?.removals ?? 0
        hasExactCounts = index != nil
    }
}

/// A navigator snapshot is bound to the original review document, exact
/// bytes and block. The full patch remains the only approval input.
struct CompanionPatchNavigatorSnapshot: Identifiable, Equatable {
    let id = UUID()
    let ref: SyncRef
    let revision: String
    let blockID: String
    let text: String
    let index: CompanionPatchIndex

    static func capture(document: SyncDocument, blockID: String, exactText: String,
                        online: Bool, at now: Date = Date()) -> Self? {
        guard online, !document.revision.isEmpty, !document.entry.flags.contains(.partial),
              document.ref.area == .code || document.ref.area == .reviews else { return nil }
        let matches = document.blocks.filter { $0.id == blockID }
        guard matches.count == 1, let block = matches.first, block.kind == .diff,
              !block.flags.contains(.partial), block.text.utf8.elementsEqual(exactText.utf8),
              let index = CompanionPatchIndex.parse(exactText) else { return nil }
        if document.ref.area == .code && document.activeApproval(at: now) == nil { return nil }
        return .init(ref: document.ref, revision: document.revision, blockID: blockID, text: exactText, index: index)
    }

    func available(document: SyncDocument?, connected: Bool, online: Bool, at now: Date = Date()) -> Bool {
        guard connected, online, let document, document.ref == ref, document.revision == revision,
              !document.entry.flags.contains(.partial) else { return false }
        let blocks = document.blocks.filter { $0.id == blockID }
        guard blocks.count == 1, let block = blocks.first, block.kind == .diff,
              !block.flags.contains(.partial), block.text.utf8.elementsEqual(text.utf8) else { return false }
        return ref.area != .code || document.activeApproval(at: now) != nil
    }
}

struct CompanionPatchView: View {
    let blockID: String
    let text: String
    let partial: Bool
    @EnvironmentObject private var client: WorkspaceClient
    @State private var wrapped = true
    @State private var copied = false
    @State private var navigator: CompanionPatchNavigatorSnapshot?

    private var canCopy: Bool {
        guard client.connected, client.online, let document = client.document,
              document.ref.area == .code || document.ref.area == .reviews else { return false }
        let matches = document.blocks.filter { $0.id == blockID }
        guard matches.count == 1, let block = matches.first, block.kind == .diff,
              block.text.utf8.elementsEqual(text.utf8), block.flags.contains(.partial) == partial else { return false }
        return document.ref.area != .code || document.activeApproval(at: Date()) != nil
    }

    var body: some View {
        // No synthesized diff or hidden hunks. Even a malformed/truncated
        // patch remains selectable as received, but counts are withheld.
        let stats = CompanionPatchStats(text)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Label(partial ? "Patch excerpt" : "Exact patch", systemImage: "chevron.left.forwardslash.chevron.right")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                Button {
                    guard canCopy else { return }
                    #if os(iOS)
                    UIPasteboard.general.setObjects([text as NSString], localOnly: true, expirationDate: nil)
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    #endif
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless).font(.caption)
                .accessibilityLabel(partial ? "Copy visible patch excerpt" : "Copy exact patch")
                .disabled(!canCopy)
            }
            if stats.hasExactCounts && !partial {
                HStack(spacing: 9) {
                    Text("\(stats.hunks) \(stats.hunks == 1 ? "hunk" : "hunks")").foregroundStyle(.secondary)
                    Label("\(stats.additions)", systemImage: "plus.circle").foregroundStyle(Color.green)
                        .accessibilityLabel("\(stats.additions) added lines")
                    Label("\(stats.removals)", systemImage: "minus.circle").foregroundStyle(Color.red)
                        .accessibilityLabel("\(stats.removals) removed lines")
                }.font(.caption.weight(.medium))
                Button {
                    guard let document = client.document else { return }
                    navigator = CompanionPatchNavigatorSnapshot.capture(document: document, blockID: blockID,
                                                                         exactText: text, online: client.online)
                } label: {
                    Label("Navigate files and hunks", systemImage: "list.bullet.indent")
                }.buttonStyle(.bordered).font(.caption)
                    .disabled(!client.online || client.documentCachedAt != nil)
                    .accessibilityIdentifier("phonePatchNavigator")
            } else {
                Text(partial ? "This excerpt is incomplete. Open the Mac for the full patch."
                            : "Structured hunk navigation is unavailable; inspect the exact text below.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Wrap long lines", isOn: $wrapped).toggleStyle(.switch).font(.caption)
            Group {
                if wrapped {
                    Text(verbatim: text).textSelection(.enabled)
                        .font(.system(.footnote, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView(.horizontal) {
                        Text(verbatim: text).textSelection(.enabled)
                            .font(.system(.footnote, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }.padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityIdentifier("companion-exact-patch")
        }
        .sheet(item: $navigator) { CompanionPatchNavigator(snapshot: $0, client: client) }
        .onChange(of: text) { _ in copied = false; navigator = nil }
        .onChange(of: partial) { _ in navigator = nil }
    }
}

private struct CompanionPatchNavigator: View {
    let snapshot: CompanionPatchNavigatorSnapshot
    @ObservedObject var client: WorkspaceClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selected = 0

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                if snapshot.available(document: client.document, connected: client.connected, online: client.online, at: time.date),
                   snapshot.index.hunks.indices.contains(selected) {
                    content(snapshot.index.hunks[selected])
                } else {
                    VStack(spacing: 16) {
                        CompanionEmpty(symbol: "lock", title: "Patch no longer current",
                                       hint: "Return to the item and refresh its exact revision before navigating again.")
                        Button("Close") { dismiss() }.buttonStyle(CompanionPrimary())
                    }.companionPage()
                }
            }
            .background(Color.companionPaper.ignoresSafeArea())
            .companionTitle("Patch navigator")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Full patch") { dismiss() } }
            }
        }.companionSensitiveSheetCover()
    }

    private func content(_ hunk: CompanionPatchIndex.Hunk) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    Text("One hunk at a time. Return to the complete exact patch before deciding. This navigator has no approve or edit action.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .id("hunk-top")
                    Picker("Hunk", selection: $selected) {
                        ForEach(Array(snapshot.index.hunks.enumerated()), id: \.offset) { index, hunk in
                            Text(verbatim: "\(index + 1) · \(hunk.fileLabel)").tag(index)
                        }
                    }
                    HStack(spacing: 12) {
                        Button { selected -= 1 } label: { Label("Previous", systemImage: "chevron.left") }
                            .disabled(selected == 0).buttonStyle(.bordered)
                        Spacer(minLength: 0)
                        Text("\(selected + 1) / \(snapshot.index.hunks.count)").font(.caption.monospacedDigit())
                        Spacer(minLength: 0)
                        Button { selected += 1 } label: { Label("Next", systemImage: "chevron.right") }
                            .disabled(selected + 1 >= snapshot.index.hunks.count).buttonStyle(.bordered)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: hunk.fileLabel).font(.headline).textSelection(.enabled)
                        Text(verbatim: hunk.header).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        Text("\(hunk.additions) added · \(hunk.removals) removed").font(.caption.weight(.medium))
                    }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(hunk.rows) { row in line(row) }
                    }.padding(5).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                }.companionPage()
            }
            .onChange(of: selected) { _ in proxy.scrollTo("hunk-top", anchor: .top) }
        }
    }

    private func line(_ row: CompanionPatchIndex.Row) -> some View {
        let color: Color = row.kind == .addition ? .green : row.kind == .removal ? .red : .secondary
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(alignment: .top, spacing: 7))
        return layout {
            HStack(spacing: 3) {
                Text(row.oldLine.map(String.init) ?? "–").frame(minWidth: 23, alignment: .trailing)
                Text(row.newLine.map(String.init) ?? "–").frame(minWidth: 23, alignment: .trailing)
            }.font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                .accessibilityLabel("Old line \(row.oldLine.map(String.init) ?? "none"), new line \(row.newLine.map(String.init) ?? "none")")
            Text(verbatim: row.text).font(.system(.footnote, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 5).padding(.vertical, 3)
            .background(color.opacity(row.kind == .addition || row.kind == .removal ? 0.10 : 0))
            .accessibilityElement(children: .combine)
    }
}
