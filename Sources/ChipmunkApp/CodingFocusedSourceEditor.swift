import SwiftUI

/// Local-only review editor for exactly which original source lines a
/// targeted model request may see and propose anchors inside. No automatic
/// symbol selection, inference or project read is triggered by this view.
struct CodingFocusedSourceEditor: View {
    let files: [ProjectFile]
    @Binding var settings: [CodingFocusedSourceContext.Setting]
    var enabled: Bool = true
    @State private var showingPreview = true

    private var plan: Result<CodingFocusedSourceContext, Error> {
        Result { try CodingFocusedSourceContext(files: files, settings: settings) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Only these exact original lines go to the model. Omitted files and unseen lines are unavailable to its targeted edit proposals. Manual replacements still require normal full-file diff review.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(settings.indices), id: \.self) { i in
                if settings.indices.contains(i), files.indices.contains(i) {
                    HStack(spacing: 7) {
                        Toggle(isOn: Binding(get: { settings.indices.contains(i) && settings[i].included }, set: { value in
                            if settings.indices.contains(i) { settings[i].included = value }
                        })) {
                            Text(verbatim: files[i].id).lineLimit(1).truncationMode(.middle)
                        }.help(files[i].id).disabled(files[i].text.isEmpty)
                        Spacer(minLength: 4)
                        TextField("First", text: Binding(get: { settings.indices.contains(i) ? settings[i].first : "" }, set: { value in
                            if settings.indices.contains(i) { settings[i].first = value }
                        })).workspaceField().frame(width: 64).accessibilityLabel("First disclosed line in " + files[i].id)
                            .disabled(!settings[i].included)
                        Text("–").foregroundStyle(.secondary)
                        TextField("Last", text: Binding(get: { settings.indices.contains(i) ? settings[i].last : "" }, set: { value in
                            if settings.indices.contains(i) { settings[i].last = value }
                        })).workspaceField().frame(width: 64).accessibilityLabel("Last disclosed line in " + files[i].id)
                            .disabled(!settings[i].included)
                        Text("of \(CodingFocusedSourceContext.lineRanges(files[i].text).count)")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            switch plan {
            case .success(let context):
                Text("\(context.segments.count) of \(files.count) files disclosed · \(context.byteCount.formatted()) of \(CodingFocusedSourceContext.maxBytes.formatted()) source bytes")
                    .font(.caption.weight(.medium)).foregroundStyle(.green)
                DisclosureGroup("Review exact focused source text", isExpanded: $showingPreview) {
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(context.segments, id: \.selection.number) { excerpt in
                                Text(verbatim: excerpt.heading).font(.caption.weight(.semibold))
                                Text(verbatim: excerpt.text).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 150)
                }
            case .failure(let error):
                Text(error.localizedDescription).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(9).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8)).disabled(!enabled)
    }
}
