import SwiftUI

struct WorkspaceChoice<Value: Hashable>: View {
    let label: String
    let icon: String
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var summary: ((Value) -> String)? = nil
    var compact = false
    @State private var showing = false
    @State private var filter = ""

    private var options: [Value] {
        filter.isEmpty ? values : values.filter { title($0).localizedStandardContains(filter) }
    }

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Color.readableSecondary)
                Text(verbatim: title(selection)).lineLimit(1).truncationMode(.middle)
                if !compact { Spacer(minLength: 0) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.readableSecondary)
            }
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, compact ? 8 : 11)
            .frame(height: compact ? 30 : 34)
            .background(Color.primary.opacity(showing ? 0.09 : compact ? 0 : 0.05),
                        in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(WorkspaceButtonStyle(radius: 10)).disabled(values.isEmpty)
        .accessibilityLabel(label).accessibilityValue(title(selection)).help("\(label) · \(title(selection))")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.readableSecondary)
                    .padding(.leading, 8).padding(.top, 5)
                if values.count > 6 {
                    TextField("Filter…", text: $filter).workspaceField()
                        .onSubmit { if let first = options.first { select(first) } }
                }
                if options.isEmpty {
                    Text("No matches").foregroundStyle(.secondary).padding(9)
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(options, id: \.self) { value in
                                    let selected = selection == value
                                    Button { select(value) } label: {
                                        HStack(spacing: 9) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(verbatim: title(value)).lineLimit(1).truncationMode(.middle)
                                                if let summary {
                                                    Text(verbatim: summary(value)).font(.caption)
                                                        .lineLimit(1).foregroundStyle(Color.readableSecondary)
                                                }
                                            }
                                            Spacer(minLength: 7)
                                            if selected { Image(systemName: "checkmark").font(.caption.bold()) }
                                        }
                                        .frame(height: summary == nil ? 32 : 46)
                                        .padding(.horizontal, 9)
                                        .background(Color.primary.opacity(selected ? 0.055 : 0),
                                                    in: RoundedRectangle(cornerRadius: 9))
                                    }
                                    .id(value).buttonStyle(WorkspaceButtonStyle()).help(title(value))
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                        }
                        .frame(height: min(276, CGFloat(options.count * (summary == nil ? 34 : 48))))
                        .onAppear { reader.scrollTo(selection, anchor: .center) }
                    }
                }
            }
            .padding(10).frame(width: 290)
            .onDisappear { filter = "" }
        }
    }

    private func select(_ value: Value) {
        selection = value
        showing = false
    }
}

enum ReplyStyle: String, CaseIterable {
    case balanced = "Default", concise = "Concise", explain = "Explain", plan = "Plan", code = "Code"

    var detail: String {
        switch self {
        case .balanced: return "Use the model’s normal style"
        case .concise: return "Give a short, direct answer"
        case .explain: return "Teach with a worked example"
        case .plan: return "Break the request into steps"
        case .code: return "Prioritize code and verification"
        }
    }

    var instructions: String? {
        switch self {
        case .balanced: return nil
        case .concise: return "Lead with a direct answer. Keep the explanation brief unless the user asks for more."
        case .explain: return "Teach the underlying concept using a concrete example and plain language."
        case .plan: return "Give an actionable plan with dependencies, risks and ways to verify each step. Do not claim to have executed it."
        case .code: return "Propose focused code changes with file names, fenced code or unified diffs and practical checks. Never claim file or tool access."
        }
    }
}
