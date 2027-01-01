import SwiftUI

/// Server-advertised, protocol-required mirrors of the exact parsed tool
/// arguments. Display the actual transmitted header bytes alongside JSON;
/// no secrets are saved to the audit and no header can be edited separately.
struct CustomMCPHeaderReview: View {
    let headers: [CustomMCPMirroredHeader]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Also transmitted in HTTP headers", systemImage: "exclamationmark.triangle").font(.callout.weight(.medium)).foregroundStyle(.orange)
            Text("The server's schema marks these argument values for header mirroring. Review them as part of the exact call; never include credentials or secrets. Values requiring encoding are shown in their actual Base64 wire form.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(headers) { header in
                Text(verbatim: header.name + ": " + header.value).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }
}
