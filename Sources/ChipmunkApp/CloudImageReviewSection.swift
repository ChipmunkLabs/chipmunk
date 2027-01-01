import AppKit
import SwiftUI

/// Display exactly the normalized JPEG snapshot that the selected cloud
/// provider will receive. No original path or file name is shown or retained.
struct CloudImageReviewSection: View {
    let images: [CloudImageAttachment]
    let enabled: Bool
    let loading: Bool
    let choose: () -> Void
    let remove: (UUID) -> Void

    private var combinedBytes: Int { images.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Native images · optional").font(.headline)
                Spacer()
                Button(loading ? "Preparing…" : "Choose PNG / JPEG…", action: choose)
                    .buttonStyle(ActionStyle(.secondary, compact: true))
                    .disabled(!enabled || loading || images.count >= CloudImageAttachment.maximumCount)
            }
            if !enabled && images.isEmpty {
                Text("Choose an exact cloud model with supported native image input. Unknown models, the ChatGPT plan route and local chat do not receive these attachments.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Choose up to 3 static images. Chipmunk makes metadata-free JPEG previews here (≤1600 px, transparency on white), up to 5 MiB combined. Review the visible content for secrets before sending.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                if !images.isEmpty {
                    Text("\(images.count) images · \(combinedBytes.formatted()) normalized bytes. Image tokens are not included in the text estimate. The provider's billing and data handling apply.")
                        .font(.caption.weight(.medium)).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                CloudImageReviewCard(index: index + 1, image: image, remove: { remove(image.id) })
            }
            if !images.isEmpty {
                Text("Only these normalized images are sent once, to the selected API. Original files stay unchanged; image bytes and filenames are not saved, restored from history or sent on later replies. A failed request requires a new review and image selection.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct CloudImageReviewCard: View {
    let index: Int
    let image: CloudImageAttachment
    let remove: () -> Void
    @State private var inspecting = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let native = NSImage(data: image.jpeg) {
                Button { inspecting = true } label: {
                    Image(nsImage: native).resizable().scaledToFit()
                        .frame(width: 142, height: 104)
                        .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
                    .accessibilityLabel("Inspect normalized image \(index)")
                    .help("Open a larger preview")
                    .popover(isPresented: $inspecting) {
                        VStack {
                            Text("Image \(index) · exact normalized JPEG").font(.headline)
                            Image(nsImage: native).resizable().scaledToFit()
                                .frame(maxWidth: 500, maxHeight: 340)
                                .accessibilityLabel("Normalized image, \(image.width) by \(image.height) pixels")
                            Text("\(image.width) × \(image.height) px · \(image.bytes.formatted()) bytes").font(.caption)
                            Button("Close") { inspecting = false }.buttonStyle(ActionStyle(.secondary, compact: true))
                        }.padding(12).frame(width: 520)
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Image \(index)").font(.callout.weight(.medium))
                Text("\(image.width) × \(image.height) px · JPEG").font(.caption)
                Text("\(image.bytes.formatted()) bytes").font(.caption)
                Button("Remove", role: .destructive, action: remove).buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 4)
        }.padding(8).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }
}
