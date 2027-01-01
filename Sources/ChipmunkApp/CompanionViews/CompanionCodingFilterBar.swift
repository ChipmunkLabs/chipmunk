import SwiftUI

/// Native compact filter shared by the actual Code library and synthetic
/// render fixture. Filtering only groups already-authorized catalog rows.
struct CompanionCodingFilterBar: View {
    let index: CompanionCodingIndex
    let online: Bool
    @Binding var selection: CompanionCodingIndex.Filter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented)
            }
            if online {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        countLabel
                        Spacer(minLength: 0)
                        runningLabel
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        countLabel
                        runningLabel
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Label("Reconnect for live coding activity", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var picker: some View {
        Picker("Coding activity filter", selection: $selection) {
            ForEach(CompanionCodingIndex.Filter.allCases) { item in Text(item.rawValue).tag(item) }
        }.frame(minHeight: 44).accessibilityIdentifier("phone-coding-filter")
    }
    private var countLabel: some View {
        Text("\(index.sharedCount) shared · \(index.activityCount) recorded requests")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var runningLabel: some View {
        if !index.running.isEmpty {
            Label("\(index.running.count) running", systemImage: "clock")
                .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
