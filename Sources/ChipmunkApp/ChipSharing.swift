import SwiftUI

struct ChipModes: View {
    @ObservedObject var chip: ChipConversation
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: compact ? 2 : 5) {
            ForEach(ChipConversation.Mode.allCases, id: \.self) { mode in
                let picked = chip.mode == mode
                Button { chip.mode = mode } label: {
                    HStack(spacing: 6) {
                        if !compact { Image(systemName: mode.symbol) }
                        Text(mode.rawValue)
                    }
                    .font(.system(size: compact ? 12 : 13, weight: picked ? .semibold : .regular))
                    .foregroundStyle(picked ? Color.primary : Color.readableSecondary)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, compact ? 9 : 11).frame(height: 29)
                    .background {
                        if picked {
                            Capsule().fill(scheme == .dark ? Color(white: 0.27) : .white)
                                .shadow(color: .black.opacity(0.11), radius: 2, y: 1)
                        }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(radius: 15))
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.05), in: Capsule())
    }
}

struct ChipExcerptCard: View {
    let excerpt: ChipConversation.Excerpt
    var remove: (() -> Void)?
    @State private var inspecting = false

    var body: some View {
        HStack(spacing: 6) {
            Button { inspecting.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "text.quote").foregroundStyle(Color.warmAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: excerpt.title).lineLimit(1).font(.callout.weight(.medium))
                        Text(verbatim: String(excerpt.text.prefix(135))).lineLimit(1)
                            .font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }
            .buttonStyle(WorkspaceButtonStyle()).help("Preview shared text")
            .popover(isPresented: $inspecting) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: excerpt.title).font(.headline).lineLimit(1)
                    Divider()
                    ScrollView {
                        Text(verbatim: excerpt.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 265)
                }.padding(16).frame(width: 330)
            }
            if let remove {
                Button(action: remove) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).padding(8) }
                    .buttonStyle(.plain).accessibilityLabel("Remove shared text")
            }
        }.padding(3).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
    }
}

/// The selected content is staged as a removable quote. It leaves the draft
/// only when the owner sends a message to Chip.
struct AskChipButton: View {
    @ObservedObject var chip: ChipConversation
    let title: String
    let text: String
    var labeled = false
    @Environment(\.runWorkspaceCommand) private var navigate
    @State private var replace = false
    @State private var tooLarge = false

    var body: some View {
        Button {
            if chip.excerpt != nil { replace = true }
            else { share() }
        } label: {
            HStack(spacing: 5) {
                ChipmunkMark(size: 15, monochrome: true)
                if labeled { Text("Ask Chip") }
            }.frame(minWidth: 24, minHeight: 24)
        }
        .buttonStyle(WorkspaceButtonStyle())
        .accessibilityLabel("Ask Chip").help("Ask Chip about this")
        .confirmationDialog("Replace the text attached to Chip’s draft?", isPresented: $replace, titleVisibility: .visible) {
            Button("Replace and open Chip", action: share)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Choose a shorter excerpt", isPresented: $tooLarge) {
            Button("OK") {}
        } message: { Text("Copy up to 32 KB of text and use the clipboard button in Chip.") }
    }

    private func share() {
        if chip.attach(title: title, text: text) { navigate(.chip) }
        else { tooLarge = true }
    }
}
