import SwiftUI

struct MiniEvidencePreviewList: View {
    let entries: [MiniEvidenceEntry]
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: entry.label).font(.callout.weight(.medium))
                    Text(entry.displayKind + " · first line " + String(entry.firstLine) + " · " + String(entry.excerpt.utf8.count) + " bytes")
                        .font(.caption).foregroundStyle(.secondary)
                    if entry.clipped {
                        Text("Excerpt truncated at the reviewed 4 KB limit. Only the text shown is sent.").font(.caption2).foregroundStyle(.orange)
                    }
                    Text(verbatim: entry.excerpt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
