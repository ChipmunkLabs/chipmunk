import SwiftUI

/// Exact model strings displayed before the one-shot working-copy request.
struct ManualSuggestionPayloadPane: View {
    let review: ManualSuggestionReview
    @State private var showInstructions = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Exact model route").font(.caption).foregroundStyle(Color.readableSecondary)
                    Text(review.request.endpoint.label + " · " + review.request.model).font(.callout.weight(.medium)).textSelection(.enabled)
                    Text(review.request.effort.map { "Requested reasoning effort: " + $0 } ?? "Reasoning effort: provider default")
                        .font(.caption).foregroundStyle(Color.readableSecondary)
                }
                Spacer()
                let budget = review.request.budget(advertised: nil)
                Text("\(budget.textBytes.formatted()) text bytes · ~\(budget.roughTokens.formatted()) tokens")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.readableSecondary)
                    .help("Rough byte estimate, not measured model usage.")
            }
            Text("One request sends the exact instructions and this source's original text only. No other files or chat history, no check or edit application.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    DisclosureGroup("Exact model instructions", isExpanded: $showInstructions) {
                        Text(verbatim: review.request.instructions).font(.caption.monospaced()).textSelection(.enabled).padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Exact user request and source").font(.caption.weight(.semibold))
                    Text(verbatim: review.request.prompt).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(8).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
        }.frame(maxHeight: .infinity, alignment: .topLeading)
    }
}
