import Foundation
import SwiftUI

/// Bounded line comparison for display, not a replacement or merge engine.
/// Equality compares actual UTF-8 bytes, including CRLF/LF and the last
/// newline; Swift's normally canonical-equivalent String == is insufficient.
struct CompanionTextDelta: Equatable {
    static let maximumCombinedBytes = 512 * 1024
    static let maximumLinesPerVersion = 6_000
    static let maximumCells = 900_000

    struct Line: Equatable {
        enum Ending: String { case lf = "LF", crlf = "CRLF", none = "No final newline" }
        let bytes: Data
        var ending: Ending {
            if bytes.suffix(2) == Data([13, 10]) { return .crlf }
            if bytes.last == 10 { return .lf }
            return .none
        }
        var displayText: String {
            let count = ending == .crlf ? 2 : ending == .lf ? 1 : 0
            return String(decoding: bytes.dropLast(count), as: UTF8.self)
        }
    }
    struct Row: Equatable, Identifiable {
        enum Kind: Equatable { case unchanged, removed, added }
        let id: Int
        let kind: Kind
        let line: Line
        let oldLine: Int?
        let newLine: Int?
    }
    let rows: [Row]
    var additions: Int { rows.filter { $0.kind == .added }.count }
    var removals: Int { rows.filter { $0.kind == .removed }.count }
    var unchanged: Int { rows.count - additions - removals }
    var exactMatch: Bool { additions == 0 && removals == 0 }

    static func compare(current: String, selected: String) -> Self? {
        guard current.utf8.count <= maximumCombinedBytes,
              selected.utf8.count <= maximumCombinedBytes - current.utf8.count,
              let old = lines(current), let new = lines(selected) else { return nil }
        var prefix = 0
        while prefix < old.count && prefix < new.count && old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix && suffix < new.count - prefix &&
            old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let oldMiddle = Array(old[prefix..<(old.count - suffix)])
        let newMiddle = Array(new[prefix..<(new.count - suffix)])
        let width = newMiddle.count + 1, height = oldMiddle.count + 1
        guard height <= maximumCells / width else { return nil }
        // LCS only for changed middle; fixed cell ceiling prevents a complex
        // file from monopolizing the phone. UInt16 fits the line cap.
        var table = [UInt16](repeating: 0, count: height * width)
        if !oldMiddle.isEmpty && !newMiddle.isEmpty {
            for i in stride(from: oldMiddle.count - 1, through: 0, by: -1) {
                for j in stride(from: newMiddle.count - 1, through: 0, by: -1) {
                    let cell = i * width + j
                    if oldMiddle[i] == newMiddle[j] { table[cell] = 1 + table[(i + 1) * width + j + 1] }
                    else { table[cell] = max(table[(i + 1) * width + j], table[cell + 1]) }
                }
            }
        }
        var rows: [Row] = []
        rows.reserveCapacity(old.count + new.count)
        func row(_ kind: Row.Kind, _ line: Line, old: Int?, new: Int?) {
            rows.append(.init(id: rows.count, kind: kind, line: line, oldLine: old, newLine: new))
        }
        for i in 0..<prefix { row(.unchanged, old[i], old: i + 1, new: i + 1) }
        var i = 0, j = 0
        while i < oldMiddle.count || j < newMiddle.count {
            if i < oldMiddle.count && j < newMiddle.count && oldMiddle[i] == newMiddle[j] {
                row(.unchanged, oldMiddle[i], old: prefix + i + 1, new: prefix + j + 1)
                i += 1; j += 1
            } else if i < oldMiddle.count && (j == newMiddle.count ||
                        table[(i + 1) * width + j] >= table[i * width + j + 1]) {
                row(.removed, oldMiddle[i], old: prefix + i + 1, new: nil); i += 1
            } else {
                row(.added, newMiddle[j], old: nil, new: prefix + j + 1); j += 1
            }
        }
        for k in 0..<suffix {
            let oldIndex = old.count - suffix + k, newIndex = new.count - suffix + k
            row(.unchanged, old[oldIndex], old: oldIndex + 1, new: newIndex + 1)
        }
        return .init(rows: rows)
    }

    /// Each changed line plus no more than two neighboring unchanged rows.
    /// The full versions are still separately viewable.
    func visibleRows(showUnchanged: Bool) -> [Row] {
        if showUnchanged { return rows }
        var visible = Set<Int>()
        for index in rows.indices where rows[index].kind != .unchanged {
            for offset in max(0, index - 2)...min(rows.count - 1, index + 2) { visible.insert(offset) }
        }
        return rows.enumerated().compactMap { visible.contains($0.offset) ? $0.element : nil }
    }

    private static func lines(_ source: String) -> [Line]? {
        let bytes = Array(source.utf8)
        var output: [Line] = [], start = 0
        for index in bytes.indices where bytes[index] == 10 {
            output.append(.init(bytes: Data(bytes[start...index])))
            start = index + 1
            guard output.count <= maximumLinesPerVersion else { return nil }
        }
        if start < bytes.count { output.append(.init(bytes: Data(bytes[start...]))) }
        guard output.count <= maximumLinesPerVersion else { return nil }
        return output
    }
}

/// Historical comparison is a read-only local preview of two exact bodies.
/// It contains no restore or edit command and never swaps in later content.
struct CompanionVersionComparisonSnapshot: Equatable, Identifiable {
    enum Availability: Equatable { case live, cached, changed, unavailable }
    let id: UUID
    let ref: SyncRef
    let revision: String
    let versionID: String
    let artifactTitle: String
    let versionTitle: String
    let current: String
    let historical: String
    let capturedAt: Date

    static func canCompare(document: SyncDocument, blockID: String) -> Bool {
        bodies(document, blockID: blockID) != nil
    }

    static func capture(document: SyncDocument, blockID: String, now: Date = Date()) -> Self? {
        guard let bodies = bodies(document, blockID: blockID) else { return nil }
        return .init(id: UUID(), ref: document.ref, revision: document.revision, versionID: blockID,
                     artifactTitle: document.entry.title, versionTitle: bodies.version.title,
                     current: bodies.current.text, historical: bodies.version.text, capturedAt: now)
    }

    func availability(document: SyncDocument?, connected: Bool, online: Bool, cachedAt: Date?) -> Availability {
        guard connected, let document, document.ref == ref, let bodies = Self.bodies(document, blockID: versionID) else {
            return .unavailable
        }
        guard document.revision == revision, bodies.current.text.utf8.elementsEqual(current.utf8),
              bodies.version.text.utf8.elementsEqual(historical.utf8) else { return .changed }
        return online && cachedAt == nil ? .live : .cached
    }

    private static func bodies(_ document: SyncDocument, blockID: String) -> (current: SyncBlock, version: SyncBlock)? {
        guard document.ref.area == .artifacts, !document.revision.isEmpty,
              !document.entry.flags.contains(.partial) else { return nil }
        let current = document.blocks.filter { $0.kind == .body }
        let selected = document.blocks.filter { $0.id == blockID }
        guard current.count == 1, let body = current.first, selected.count == 1, let version = selected.first,
              version.kind == .version, !body.flags.contains(.partial), !version.flags.contains(.partial),
              !body.text.hasSuffix("\n[Excerpt truncated; open on Mac for full text.]"),
              !version.text.hasSuffix("\n[Excerpt truncated; open on Mac for full text.]"),
              body.text.utf8.count <= CompanionTextDelta.maximumCombinedBytes,
              version.text.utf8.count <= CompanionTextDelta.maximumCombinedBytes - body.text.utf8.count else { return nil }
        return (body, version)
    }
}

struct CompanionVersionComparison: View {
    let snapshot: CompanionVersionComparisonSnapshot
    @ObservedObject var client: WorkspaceClient
    @Environment(\.dismiss) private var dismiss
    private let delta: CompanionTextDelta?
    private enum Tab: String, CaseIterable, Identifiable {
        case changes = "Changes", current = "Current", version = "Saved version"
        var id: String { rawValue }
    }
    @State private var tab = Tab.changes

    init(snapshot: CompanionVersionComparisonSnapshot, client: WorkspaceClient) {
        self.snapshot = snapshot; self.client = client
        self.delta = CompanionTextDelta.compare(current: snapshot.current, selected: snapshot.historical)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    let availability = snapshot.availability(document: client.document, connected: client.connected,
                                                             online: client.online, cachedAt: client.documentCachedAt)
                    if availability == .unavailable {
                        CompanionEmpty(symbol: "lock", title: "Version comparison unavailable",
                                       hint: "Reconnect and open the complete current and saved versions again.")
                    } else {
                        Text(verbatim: snapshot.artifactTitle).font(.title2.bold())
                        Text(verbatim: snapshot.versionTitle.isEmpty ? "Saved version" : snapshot.versionTitle)
                            .font(.headline).foregroundStyle(.secondary)
                        switch availability {
                        case .live: Label("Exact reviewed current and saved versions", systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(Color.companionAccent)
                        case .cached: Label("Previously opened pair · not verified live", systemImage: "clock")
                            .font(.caption).foregroundStyle(.secondary)
                        case .changed: Label("Mac item changed · showing the previously reviewed pair", systemImage: "clock.badge.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                        case .unavailable: EmptyView()
                        }
                        Text("This comparison is read-only. It cannot restore or edit a document. The exact version texts remain separate.")
                            .font(.callout).foregroundStyle(.secondary)
                        Picker("Comparison", selection: $tab) {
                            ForEach(Tab.allCases) { item in Text(item.rawValue).tag(item) }
                        }.pickerStyle(.segmented)
                        switch tab {
                        case .changes:
                            if let delta { CompanionTextDeltaPreview(delta: delta) }
                            else {
                                CompanionEmpty(symbol: "exclamationmark.circle", title: "Line comparison too large or complex",
                                               hint: "Inspect each exact version separately with the tabs above. No approximate change count is shown.")
                            }
                        case .current: exactText("Current at review", snapshot.current)
                        case .version: exactText("Selected saved version", snapshot.historical)
                        }
                    }
                }.companionPage()
            }
            .background(Color.companionPaper.ignoresSafeArea())
            .companionTitle("Compare versions")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }.companionSensitiveSheetCover()
    }

    private func exactText(_ heading: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: body.isEmpty ? "(Empty version)" : body).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.companionCard()
    }
}

struct CompanionTextDeltaPreview: View {
    let delta: CompanionTextDelta
    var direction = "Current → selected version"
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showUnchanged = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: direction).font(.headline).accessibilityAddTraits(.isHeader)
            if delta.exactMatch {
                Label("Exact text bytes match", systemImage: "checkmark.circle").foregroundStyle(Color.companionAccent)
            } else {
                HStack(spacing: 12) {
                    Label("\(delta.additions) added", systemImage: "plus.circle").foregroundStyle(.green)
                    Label("\(delta.removals) removed", systemImage: "minus.circle").foregroundStyle(.red)
                }.font(.caption.weight(.medium))
                Toggle("Show all unchanged lines", isOn: $showUnchanged).font(.caption)
                let visible = delta.visibleRows(showUnchanged: showUnchanged)
                if !showUnchanged && visible.count < delta.rows.count {
                    Text("\(delta.rows.count - visible.count) unchanged lines hidden; up to two neighboring lines remain. Use version tabs for exact full text.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visible) { row in line(row) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
    }

    private func line(_ row: CompanionTextDelta.Row) -> some View {
        let changed = row.kind != .unchanged
        let color: Color = row.kind == .added ? .green : row.kind == .removed ? .red : .secondary
        let marker = row.kind == .added ? "+" : row.kind == .removed ? "−" : " "
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(alignment: .top, spacing: 7))
        return layout {
            HStack(spacing: 3) {
                Text(row.oldLine.map(String.init) ?? "–").frame(minWidth: 23, alignment: .trailing)
                Text(row.newLine.map(String.init) ?? "–").frame(minWidth: 23, alignment: .trailing)
                Text(marker).frame(minWidth: 12)
            }.font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                .accessibilityLabel("Current line \(row.oldLine.map(String.init) ?? "none"), selected line \(row.newLine.map(String.init) ?? "none")")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.line.displayText.isEmpty ? "(Empty line)" : row.line.displayText)
                    .font(.system(.footnote, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                if changed { Text(row.line.ending.rawValue).font(.caption2).foregroundStyle(.secondary) }
            }
        }.padding(.horizontal, 5).padding(.vertical, 3)
            .background(color.opacity(changed ? 0.10 : 0)).accessibilityElement(children: .combine)
    }
}
