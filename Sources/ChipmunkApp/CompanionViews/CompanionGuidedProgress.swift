import SwiftUI

struct CompanionGuidedProgress: View {
    let progress: SyncGuidedProgress
    @State private var showFullTimeline = false
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Guided checkpoint · status only", systemImage: "lock.shield")
                    .font(.caption.weight(.medium)).foregroundStyle(Color.companionAccent)
                Text(progress.phase.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let last = progress.events.last {
                    Text(last.step.title).font(.headline)
                    if let slot = last.additionalSlot { Text("Additional check \(slot + 1) of \(progress.additionalCount)").font(.caption) }
                }
                if progress.phase == .completed {
                    Text(progress.terminalKnown ? "Terminal checkpoint evidence recorded; not an overall pass claim." : "Closed checkpoint; terminal result unconfirmed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Updated \(progress.updated.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Available until \(progress.expires.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Checkpoint stages are recorded attempts, not a promise of ongoing work or a successful outcome. No task text, source, execution permission or recovery access is shared.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            VStack(alignment: .leading, spacing: 12) {
                Text("Observed check receipts").font(.headline).accessibilityAddTraits(.isHeader)
                let observed = progress.events.filter { $0.actualExit != nil }
                if observed.isEmpty {
                    Text("No completed check receipt has been recorded in this checkpoint.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(observed.reversed()) { event in
                    receipt(event)
                    if event.id != observed.first?.id { Divider() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Checkpoint timeline").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("\(progress.events.count) events").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Show all recorded steps", isOn: $showFullTimeline)
                let recent = showFullTimeline ? progress.events : Array(progress.events.suffix(7))
                ForEach(recent.reversed()) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.step.title).font(.subheadline.weight(.medium))
                        HStack(spacing: 5) {
                            Text(event.date, format: .dateTime.month().day().hour().minute())
                            if let slot = event.additionalSlot { Text("· Additional \(slot + 1)") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if event.id != recent.first?.id { Divider() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
        }.accessibilityIdentifier("phoneSharedGuidedProgress")
    }

    private func receipt(_ event: SyncGuidedProgress.Event) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(event.step.title + (event.additionalSlot.map { " · \($0 + 1)" } ?? ""))
                .font(.subheadline.weight(.medium))
            if let exit = event.actualExit {
                Label("Actual process exit \(exit)", systemImage: exit == 0 ? "terminal" : "exclamationmark.circle")
                    .font(.callout.weight(.medium))
            }
            if let execution = event.execution {
                Text(execution.title).font(.caption).foregroundStyle(.secondary)
            }
            if let count = event.observedCount {
                Text("At least \(count) tests reported by runner").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
