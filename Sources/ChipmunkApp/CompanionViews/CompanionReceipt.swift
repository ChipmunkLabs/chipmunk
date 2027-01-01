import SwiftUI

/// There is deliberately no workspace client, account, navigation command
/// or persistence dependency here. Only a system Paste action supplies text.
struct CompanionReceiptLauncher: View {
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Read a Code receipt offline", systemImage: "doc.text.magnifyingglass")
                .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderless).accessibilityIdentifier("read-coding-receipt")
        .sheet(isPresented: $showing) { CompanionReceiptSheet() }
    }
}

struct CompanionReceiptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var receipt: CodingPortableReceipt?
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let receipt {
                        CompanionReceiptSummary(receipt: receipt)
                        Button("Clear receipt") {
                            self.receipt = nil
                            invalid = false
                        }.frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 32, weight: .medium)).foregroundStyle(Color.companionAccent)
                            .accessibilityHidden(true)
                        Text("Review a past run").font(.system(.title, design: .serif, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("In Guided on Mac, choose Save checkpoint, then Minimal JSON and Copy. Paste the receipt here to see the checks and edits it reports.")
                        VStack(alignment: .leading, spacing: 12) {
                            PasteButton(payloadType: String.self) { strings in
                                receipt = strings.count == 1 ? strings.first.flatMap(CodingPortableReceipt.read) : nil
                                invalid = receipt == nil
                            }
                            .accessibilityIdentifier("paste-coding-receipt")
                            Text("Only Minimal JSON is supported. Leave detailed reports, pairing codes and project files out.")
                                .font(.footnote).foregroundStyle(.secondary)
                            if invalid {
                                Label("Couldn’t read this receipt. Copy one complete Minimal JSON export from Chipmunk.",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.callout).foregroundStyle(Color.companionAccent)
                                    .accessibilityIdentifier("invalid-coding-receipt")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
                        Label("No pairing required. This viewer does not save the receipt, contact a model or run a command.",
                              systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                    }
                }.companionPage()
            }
            .background(Color.companionPaper).companionTitle("Code receipt")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.tint(.companionAccent).companionSensitiveSheetCover()
            .onDisappear { receipt = nil; invalid = false }
    }
}

struct CompanionReceiptSummary: View {
    let receipt: CodingPortableReceipt

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Historical · unsigned", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.medium)).foregroundStyle(Color.companionAccent)
            Text(receipt.verificationOnly ? "Verification" : "Guided repair")
                .font(.system(.title, design: .serif, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("This export describes a past run. Its origin and the current files cannot be verified here.")
                .font(.callout).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { fileCounts }
                VStack(alignment: .leading, spacing: 5) { fileCounts }
            }
            ForEach(receipt.rounds, id: \.number) { round in
                VStack(alignment: .leading, spacing: 12) {
                    Text("Round \(round.number)").font(.headline).accessibilityAddTraits(.isHeader)
                    if let input = round.input {
                        row(input, title: round.number == 1 ? "Baseline" : "Repair input")
                    }
                    if !receipt.verificationOnly {
                        Label(writeDescription(round), systemImage: "pencil")
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    }
                    row(round.primary, title: "Primary check")
                    ForEach(round.additional.indices, id: \.self) { index in
                        row(round.additional[index], title: "Additional check \(index + 1)")
                    }
                    Divider()
                    Label(round.suiteConfirmed ? "All reviewed checks reported passing" : "No complete pass reported",
                          systemImage: round.suiteConfirmed ? "checkmark.circle" : "info.circle")
                        .font(.callout.weight(.semibold))
                }.frame(maxWidth: .infinity, alignment: .leading).companionCard()
            }
            Text("Counts are shown per run. A build or quality check alone cannot establish that tests ran.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var fileCounts: some View {
        Label("\(receipt.selectedSourceCount) selected", systemImage: "doc")
        Label("\(receipt.protectedFileCount) protected", systemImage: "lock")
    }

    private func writeDescription(_ round: CodingPortableReceipt.Round) -> String {
        if round.editObserved {
            return round.editedFileCount == 1 ? "1 write observed" : "\(round.editedFileCount) writes observed"
        }
        return round.editedFileCount == 0 ? "No edit recorded" : "Edit unconfirmed"
    }

    private func row(_ check: CodingPortableReceipt.Check, title: String) -> some View {
        let failed = check.actualExit.map { $0 != 0 } == true && check.observation != .reviewedSourceChanged
        let color = check.confirmed ? Color.green : failed ? .red : .secondary
        return VStack(alignment: .leading, spacing: 5) {
            Text(title + " · " + check.runner).font(.footnote).foregroundStyle(.secondary)
            Label(check.confirmed ? "Passed" : failed ? "Failed" : check.observation == .notRun ? "Not run" : "Unconfirmed",
                  systemImage: check.confirmed ? "checkmark.circle.fill" : failed ? "xmark.circle.fill" : "minus.circle")
                .font(.headline).symbolRenderingMode(.palette).foregroundStyle(Color.primary, color)
            Text(detail(check)).font(.callout).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }

    private func detail(_ check: CodingPortableReceipt.Check) -> String {
        let prefix = check.actualExit.map { "Exit \($0) · " } ?? ""
        let text: String
        switch check.observation {
        case .notRun: text = "No attempt recorded"
        case .receiptUnconfirmed: text = "No matched receipt"
        case .testsObserved: text = check.observedCount == 1 ? "At least 1 test" : "At least \(check.observedCount ?? 0) tests"
        case .noTests: text = "No tests ran"
        case .testCountUnconfirmed: text = "Test count unknown"
        case .buildOnly: text = "Build only"
        case .qualityOnly: text = "Quality check only"
        case .reviewedSourceChanged: text = "Selected source changed"
        }
        return prefix + text
    }
}
