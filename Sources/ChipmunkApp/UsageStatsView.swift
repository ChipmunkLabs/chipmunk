import SwiftUI
import AppKit
import ChipmunkCore

/// This view reports only the metadata recorded by the active local library.
/// It never requests account billing data, estimates missing tokens, or turns
/// a user-set request cap into a provider quota.
struct UsageStatsView: View {
    @ObservedObject var model: ChatViewModel
    @ObservedObject var ledger: UsageLedger
    let back: () -> Void
    var embedded = false
    @Environment(\.runWorkspaceCommand) private var navigate
    @Environment(\.workspaceTheme) private var theme
    @State private var period: Period = .day
    @State private var capEnabled = false
    @State private var capText = "100"
    @State private var capReview: CapChange?
    @State private var confirmingRecoveryReset = false
    @State private var error: String?
    @State private var timeBudget = LocalInferenceBudget.TimeLimit.off
    @State private var outputBudget = LocalInferenceBudget.OutputLimit.off
    @State private var budgetError: String?
    @State private var reviewedUsageReport: String?
    @State private var usageReportError: String?

    private struct CapChange {
        let previous: Int?
        let proposed: Int?
    }

    enum Period: String, CaseIterable, Identifiable {
        case day = "Last 24 hours", week = "Last 7 days"
        var id: Self { self }
    }

    private var requestedCap: Int? {
        guard capEnabled else { return nil }
        let text = capText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(text), (1...100_000).contains(value) else { return nil }
        return value
    }
    private var validCap: Bool { !capEnabled || requestedCap != nil }
    private var hasEdit: Bool { validCap && requestedCap != ledger.dailyRequestCap }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                HStack {
                    BackToChat(action: back)
                    Spacer()
                    Label("Stats", systemImage: "chart.bar.xaxis").font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Color.clear.frame(width: 90, height: 28).accessibilityHidden(true)
                }.padding(.horizontal, 16).frame(height: 56)
                Divider()
            }
            TimelineView(.periodic(from: Date(), by: 60)) { context in
                let snapshot = ledger.snapshot(now: context.date)
                let totals = period == .day ? snapshot.day : snapshot.week
                if embedded {
                    usageContent(snapshot, totals: totals)
                } else {
                    ScrollView {
                        usageContent(snapshot, totals: totals)
                            .frame(maxWidth: 820, alignment: .leading).padding(24).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .onAppear { try? ledger.refreshFromDisk(); loadCap(); loadBudget() }
        .onChange(of: ledger.localBudget) { _ in loadBudget() }
        .onChange(of: ledger.dailyRequestCap) { _ in loadCap() }
        .sheet(isPresented: Binding(get: { reviewedUsageReport != nil }, set: { if !$0 { reviewedUsageReport = nil } })) {
            if let report = reviewedUsageReport { usageReportSheet(report) }
        }
        .confirmationDialog(capReview?.proposed == nil ? "Remove the Chipmunk request cap?" : "Apply daily request cap?",
                            isPresented: Binding(get: { capReview != nil }, set: { if !$0 { capReview = nil } }),
                            titleVisibility: .visible, presenting: capReview) { change in
            Button(change.proposed == nil ? "Remove cap" : "Apply cap") { saveCap(change) }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            if let proposed = change.proposed {
                Text("Chipmunk will stop starting new model requests across all inference routes once \(proposed.formatted()) requests have started within a rolling 24-hour window. Existing requests are not cancelled.")
            } else {
                Text("This removes Chipmunk’s own request cap. Device, server and provider limits still apply. Recorded usage is preserved.")
            }
        }
    }

    private func usageContent(_ snapshot: UsageSnapshot, totals: UsageTotals) -> some View {
        VStack(alignment: .leading, spacing: embedded ? 15 : 20) {
            if !embedded {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Usage & limits").font(.system(size: 27, weight: .semibold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Text("See what you’ve used and set your own request limit.")
                            .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
            if let issue = ledger.issue {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Usage history unavailable", systemImage: "exclamationmark.triangle")
                        .font(.headline).foregroundStyle(Color.warmAccent)
                    Text(issue).foregroundStyle(Color.readableSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Stats cannot confirm the saved counts or change the cap until storage is repaired.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error { Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.warmAccent) }
                    Button("Refresh usage") {
                        do {try ledger.refreshFromDisk();loadCap();loadBudget();error=nil}
                        catch {self.error=error.localizedDescription}
                    }.buttonStyle(ActionStyle(.secondary,compact:true))
                    if ledger.canRepairStorage {
                    Button("Reset local usage history…", role: .destructive) { confirmingRecoveryReset = true }
                        .buttonStyle(ActionStyle(.danger, compact: true)).disabled(model.isGenerating || model.resetting || model.changingProvider)
                        .accessibilityIdentifier("usage-recover-reset")
                        .confirmationDialog("Reset damaged local usage history?", isPresented: $confirmingRecoveryReset, titleVisibility: .visible) {
                            Button("Reset local usage history", role: .destructive) { recoverUsage() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This permanently clears this library’s recorded usage counters and Chipmunk request cap. It does not erase chats, credentials, other libraries or provider account usage. Only do this if you accept losing the local usage record.")
                        }
                    }
                }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            } else {
                if !embedded {
                    overview(totals)
                    UsageActivityTrend(activity:period == .day ? snapshot.dayActivity : snapshot.weekActivity,
                                       week:period == .week)
                    performanceSection(snapshot, totals: totals)
                }
                capSection(snapshot)
                localBudgetSection
                if !embedded { routes(snapshot) }
            }
            providerLimits
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(Color.readableSecondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Stats stores usage metadata, not prompts or responses.")
                        .font(.callout.weight(.medium))
                    Text("Usage history remains when you adjust a cap. It is normally cleared only with an explicit reset of the active library in Settings. Damaged usage history can be reset separately in Stats after confirmation. Other libraries and backups are separate.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if embedded {
                        Button("Open full Stats") { navigate(.stats) }.buttonStyle(ActionStyle(.secondary, compact: true))
                    } else {
                        Button("Open Settings") { navigate(.settings) }.buttonStyle(ActionStyle(.quiet, compact: true))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var candidateBudget: LocalInferenceBudget {
        LocalInferenceBudget(time: timeBudget, output: outputBudget)
    }
    private func loadBudget() {
        timeBudget = ledger.localBudget.time
        outputBudget = ledger.localBudget.output
        budgetError = nil
    }
    private var localBudgetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Local response limits").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(ledger.localBudget.enabled ? "On" : "Off")
                    .font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Text("Set an optional time or visible-text budget for each Apple Intelligence or local-server request, including coding and team turns. Stops preserve partial text and do not retry or switch providers.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Picker("Time per reply", selection: $timeBudget) {
                ForEach(LocalInferenceBudget.TimeLimit.allCases) { option in Text(option.label).tag(option) }
            }.accessibilityIdentifier("usage-local-time-budget")
            Picker("Visible output per reply", selection: $outputBudget) {
                ForEach(LocalInferenceBudget.OutputLimit.allCases) { option in Text(option.label).tag(option) }
            }.accessibilityIdentifier("usage-local-output-budget")
            Text("KiB counts UTF-8 text, not model tokens. A time limit requests cancellation of the active stream; a provider may take time to stop. These limits do not set cloud budgets or account quotas.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let budgetError { Label(budgetError, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Color.warmAccent) }
            HStack {
                Spacer()
                Button("Cancel changes") { loadBudget() }.buttonStyle(ActionStyle(.quiet, compact: true))
                    .disabled(candidateBudget == ledger.localBudget)
                Button("Apply local limits") {
                    guard !model.isGenerating, !model.resetting, !model.changingProvider else { return }
                    do { try ledger.setLocalBudget(candidateBudget); budgetError = nil }
                    catch { budgetError = error.localizedDescription }
                }.buttonStyle(ActionStyle(.primary, compact: true))
                    .disabled(candidateBudget == ledger.localBudget || model.isGenerating || model.resetting || model.changingProvider)
                    .accessibilityIdentifier("usage-apply-local-budget")
            }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.065)).allowsHitTesting(false))
    }

    private func performanceSection(_ snapshot: UsageSnapshot, totals: UsageTotals) -> some View {
        let value = totals.performance
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Completed request performance").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { usageReportError = nil; reviewedUsageReport = UsageSummaryReport.make(snapshot: snapshot, week: period == .week) } label: {
                    Label("Review summary…", systemImage: "doc.text")
                }.buttonStyle(ActionStyle(.secondary, compact: true)).accessibilityIdentifier("usage-review-summary")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 10)], alignment: .leading, spacing: 10) {
                metric("Median duration", value: measured(value.medianElapsed, suffix: "s"),
                       detail: "\(value.elapsedSamples) successful sample(s)", symbol: "clock")
                metric("95th percentile", value: measured(value.p95Elapsed, suffix: "s"),
                       detail: value.elapsedSamples < 10 ? "Needs ≥10 measured completions" : "\(value.elapsedSamples) successful samples", symbol: "chart.line.uptrend.xyaxis")
                metric("Median first text", value: measured(value.medianFirstVisible, suffix: "s"),
                       detail: "\(value.firstVisibleSamples) successful sample(s)", symbol: "text.bubble")
                metric("Reported output rate", value: measured(value.reportedOutputPerSecond, suffix: "tok/s"),
                       detail: "\(value.outputRateSamples) samples; end-to-end, not decode speed", symbol: "speedometer")
            }
            Text("Only completed requests with measured values contribute. Timing begins at the recorded request start; first text is the first non-whitespace delta received, not a rendering benchmark. No missing tokens or timings are estimated.")
                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func measured(_ value: Double?, suffix: String) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(2))) + " " + suffix
    }
    private func usageReportSheet(_ report: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(icon: "doc.text.magnifyingglass", title: "Review usage summary",
                         detail: "Exact historical aggregate text for optional copy. No prompts, responses, account identifiers, model names or individual request IDs.")
            ScrollView {
                Text(verbatim: report).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }.frame(minHeight: 220, maxHeight: 390)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            if let usageReportError { Label(usageReportError, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(Color.warmAccent) }
            HStack {
                Button("Close") { reviewedUsageReport = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy reviewed summary") {
                    if MessageClipboard.copy(report) { reviewedUsageReport = nil }
                    else { usageReportError = "Couldn’t copy the report. Keep the review open and try again." }
                }.buttonStyle(ActionStyle(.primary, compact: true)).accessibilityIdentifier("usage-copy-reviewed-summary")
            }
        }.padding(22).frame(width: 570)
    }

    private func overview(_ totals: UsageTotals) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("Usage overview").font(.headline).accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    periodSelector.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("Usage overview").font(.headline).accessibilityAddTraits(.isHeader)
                    periodSelector
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], alignment: .leading, spacing: 10) {
                metric("Requests", value: totals.requests.formatted(), detail: "Started inference attempts", symbol: "arrow.up.right.circle", highlighted: true)
                tokenMetric("Known input tokens", known: totals.knownInputTokens, unknown: totals.unknownInputRequests, total: totals.requests, symbol: "text.alignleft")
                tokenMetric("Known output tokens", known: totals.knownOutputTokens, unknown: totals.unknownOutputRequests, total: totals.requests, symbol: "text.alignleft")
                metric("Recorded request time", value: totals.requests == 0 ? "—" : duration(totals.elapsed),
                       detail: timingDetail(totals), symbol: "clock")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], alignment: .leading, spacing: 12) {
                state("Completed", totals.completed, symbol: "checkmark.circle")
                state("Failed", totals.failed, symbol: "xmark.circle")
                state("Cancelled", totals.cancelled, symbol: "stop.circle")
                state("Interrupted", totals.interrupted, symbol: "exclamationmark.circle")
                state("In progress", totals.inFlight, symbol: "circle.dotted")
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 11))
            Text("Each inference step counts, including attempts that fail or are cancelled. Usage outside this Chipmunk library isn’t included.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var periodSelector: some View {
        CompactWorkspaceTabs(label: "Usage period", options: Period.allCases, selection: $period, title: { $0.rawValue })
            .accessibilityIdentifier("usage-period")
    }

    private func state(_ title: String, _ count: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(Color.readableSecondary)
                .lineLimit(2)
            Text(count.formatted()).font(.headline).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func tokenMetric(_ title: String, known: Int?, unknown: Int, total: Int, symbol: String) -> some View {
        let value = if let known { known.formatted() } else if total == 0 { "—" } else { "Unknown" }
        let detail = if total == 0 { "No recorded requests" }
                     else if unknown > 0 { "\(unknown.formatted()) request\(unknown == 1 ? "" : "s") not reported" }
                     else { "Provider-reported tokens" }
        return metric(title, value: value, detail: detail, symbol: symbol)
    }

    private func metric(_ title: String, value: String, detail: String, symbol: String, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: symbol).foregroundStyle(highlighted ? theme.color : Color.readableSecondary)
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            }.font(.callout.weight(.medium))
            Text(value).font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .background(highlighted ? theme.color.opacity(0.07) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(highlighted ? theme.color.opacity(0.17) : Color.primary.opacity(0.065)).allowsHitTesting(false))
        .accessibilityElement(children: .combine)
    }

    private func capSection(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Daily Chipmunk request limit").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(snapshot.dailyRequestCap == nil ? "Off" : "On")
                    .font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            if let cap = snapshot.dailyRequestCap, let remaining = snapshot.localCapRemaining {
                let used = snapshot.day.requests
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(used.formatted())")
                        .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("of \(cap.formatted()) requests")
                        .font(.callout).foregroundStyle(Color.readableSecondary)
                    Spacer(minLength: 4)
                    Text("\(remaining.formatted()) left").font(.callout.weight(.medium))
                        .foregroundStyle(remaining == 0 ? Color.warmAccent : .secondary)
                }.accessibilityElement(children: .combine)
                ProgressView(value: min(Double(used), Double(cap)), total: Double(cap))
                    .tint(theme.color).accessibilityLabel("Chipmunk request limit used")
                    .accessibilityValue("\(used) of \(cap) requests")
                if remaining == 0, let next = snapshot.nextLocalSlotAt {
                    Label("Next Chipmunk request slot: \(next.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.warmAccent)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("usage-next-local-slot")
                    Text("Local time, based on Chipmunk’s rolling 24-hour window. This is not a provider reset time.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("No Chipmunk-imposed cap").font(.title3.weight(.semibold))
            }
            Text("Optional rolling 24-hour cap across all inference routes in this library. Each attempted model call counts, including multiple calls for one task. It is independent of any provider’s rate limit or account quota.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("Set a Chipmunk request cap", isOn: $capEnabled).accessibilityIdentifier("usage-cap-enabled")
            if capEnabled {
                HStack {
                    TextField("Requests per 24 hours", text: $capText).workspaceField().frame(maxWidth: 200)
                        .accessibilityLabel("Model requests per rolling 24 hours")
                        .accessibilityIdentifier("usage-cap-value")
                        .onSubmit { if hasEdit { reviewCap() } }
                    Text("requests / 24 h").font(.caption).foregroundStyle(.secondary)
                }
                if !validCap { Text("Enter a whole number from 1 to 100,000.").font(.caption).foregroundStyle(Color.warmAccent) }
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Color.warmAccent).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel changes") { loadCap() }.buttonStyle(ActionStyle(.quiet, compact: true)).disabled(!hasEdit && validCap)
                Button("Review change…") { reviewCap() }
                    .buttonStyle(ActionStyle(.primary, compact: true)).disabled(!hasEdit || model.resetting || model.changingProvider)
                    .accessibilityIdentifier("usage-cap-review")
            }
        }.padding(16).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.07)).allowsHitTesting(false))
    }

    private func routes(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("By provider").font(.headline).accessibilityAddTraits(.isHeader)
            if snapshot.routes.isEmpty {
                Text("No usage recorded for a provider yet.").foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.routes) { route in
                    let total = period == .day ? route.day : route.week
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Label(route.route.rawValue, systemImage: routeIcon(route)).font(.callout.weight(.semibold))
                            Spacer(minLength: 3)
                            Text("\(total.requests.formatted()) requests").monospacedDigit().font(.caption.weight(.medium))
                                .foregroundStyle(Color.readableSecondary).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Color.primary.opacity(0.055), in: Capsule())
                        }
                        Text(routeDetail(route)).foregroundStyle(Color.readableSecondary).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(alignment: .top, spacing: 16) {
                            routeTokens("Input", total.knownInputTokens, unknown: total.unknownInputRequests, total: total.requests)
                            routeTokens("Output", total.knownOutputTokens, unknown: total.unknownOutputRequests, total: total.requests)
                            Spacer(minLength: 0)
                        }.font(.caption)
                        if total.performance.elapsedSamples > 0 || total.performance.firstVisibleSamples > 0 {
                            Text("Median: \(measured(total.performance.medianElapsed, suffix: "s")) · First text: \(measured(total.performance.medianFirstVisible, suffix: "s")) · \(total.performance.elapsedSamples) timed completions")
                                .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.065)).allowsHitTesting(false))
                }
            }
        }
    }

    private func routeTokens(_ title: String, _ known: Int?, unknown: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text(known.map { $0.formatted() } ?? (total == 0 ? "—" : "Unknown")).fontWeight(.medium)
            if unknown > 0 { Text("\(unknown.formatted()) unreported").foregroundStyle(.secondary) }
        }.accessibilityElement(children: .combine)
    }

    private func routeIcon(_ route: UsageRouteSummary) -> String {
        switch route.route {
        case .apple: return "apple.logo"
        case .local: return "server.rack"
        case .openAI, .anthropic, .gemini, .grok: return "cloud"
        case .chatGPTPlan: return "person.crop.circle"
        }
    }

    private func routeDetail(_ route: UsageRouteSummary) -> String {
        switch route.route {
        case .apple: return "On this Mac · No per-request charge · No published message quota; context and device limits apply."
        case .local: return "Local server · Limits and resource usage depend on the selected model and runtime."
        case .openAI, .anthropic, .gemini, .grok: return "API route · The provider determines billing and rate limits. Chipmunk does not know your account quota."
        case .chatGPTPlan: return "Plan route · Account eligibility, quota and renewal are not inferred."
        }
    }

    private var providerLimits: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Provider limits").font(.headline).accessibilityAddTraits(.isHeader)
            Label("Apple Intelligence: no per-request charge. No published message quota; context and device limits apply.", systemImage: "apple.logo")
            if AppleOnDevice.available, let limit = AppleOnDevice.contextLimit {
                Text("System model context capacity: \(limit.formatted()) tokens. This capacity is not a daily allowance or a usage measurement.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Label("Local servers: limits depend on their runtime, selected model and available resources.", systemImage: "server.rack")
            Label("External APIs and ChatGPT plans: quota, account spend and renewal are unavailable in Stats. Check your provider for verified account limits.", systemImage: "info.circle")
        }.font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private func duration(_ elapsed: TimeInterval?) -> String {
        guard let elapsed else { return "Unknown" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = [.dropLeading]
        return formatter.string(from: max(0, elapsed)) ?? "Unknown"
    }
    private func timingDetail(_ total: UsageTotals) -> String {
        if total.requests == 0 { return "No recorded requests" }
        if total.unknownElapsedRequests > 0 { return "\(total.unknownElapsedRequests.formatted()) request timings unavailable" }
        return "Total recorded request time"
    }

    private func loadCap() {
        capEnabled = ledger.dailyRequestCap != nil
        capText = ledger.dailyRequestCap.map { String($0) } ?? "100"
        error = nil
    }
    private func reviewCap() {
        guard hasEdit, ledger.issue == nil else { return }
        capReview = CapChange(previous: ledger.dailyRequestCap, proposed: requestedCap)
    }
    private func recoverUsage() {
        guard ledger.canRepairStorage, !model.isGenerating, !model.resetting, !model.changingProvider else { return }
        do { try ledger.resetAfterStorageFailure(); loadCap() }
        catch { self.error = error.localizedDescription }
    }
    private func saveCap(_ change: CapChange) {
        guard !model.resetting && !model.changingProvider && ledger.issue == nil else { return }
        guard ledger.dailyRequestCap == change.previous else {
            loadCap(); error = "The cap changed in another window. Review it again."
            return
        }
        do { try ledger.setDailyRequestCap(change.proposed); loadCap() }
        catch { self.error = error.localizedDescription }
    }
}
