import SwiftUI

/// Exact reviewed text byte count, intentionally only a rough local proxy
/// for tokens. This UI does not contact a provider or mutate the request.
struct CodingModelBudgetCard: View {
    let request: CodingPreparedModelRequest
    let advertised: Int?
    var body: some View {
        let estimate = request.budget(advertised: advertised)
        VStack(alignment: .leading, spacing: 4) {
            Label("\(estimate.textBytes.formatted()) exact reviewed text bytes", systemImage: "gauge.with.dots.needle.50percent")
                .font(.caption.weight(.semibold))
            Text("Rough input proxy: ~\(estimate.roughTokens.formatted()) tokens (4 bytes/token). Not a tokenizer, actual usage, or fit guarantee; code, Korean and message framing can differ substantially.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let capacity = estimate.advertisedContext {
                Text("\(request.endpoint.isOnDevice ? "System" : "Provider-advertised") context capacity: \(capacity.formatted()) tokens. Output also needs room.")
                    .font(.caption).foregroundStyle(estimate.nearAdvertisedWindow ? Color.orange : Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if estimate.nearAdvertisedWindow {
                    Text("This rough input estimate is near the advertised window. Narrow source excerpts, omit optional references or reduce test output before approval. Nothing is silently truncated to fit.")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("No context capacity was advertised by the selected runtime. No fit guarantee or automatic truncation.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}
