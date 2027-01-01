import SwiftUI
import ChipmunkCore

struct MiniTranscript: View {
    @ObservedObject var team: MiniChips
    @AppStorage(WorkspaceReadingSize.key) private var reading = WorkspaceReadingSize.standard
    @AppStorage(WorkspaceReadingWidth.key) private var readingWidth = WorkspaceReadingWidth.standard
    let canRetry: Bool
    let retry: () -> Void
    let savePacket: (MiniAssignment) -> Void
    let save: (MiniAssignment.Turn) -> Void
    let useInCode: (MiniAssignment.Turn) -> Void
    let followUp: (UUID, MiniChip) -> Void
    @State private var follow = ScrollFollowState()

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 28) {
                        ForEach(team.assignments) { task in
                            thread(task).id(task.id)
                        }
                        Color.clear.frame(height: 2).id("end")
                    }
                    .padding(.top, 22).frame(maxWidth: readingWidth.teamColumn).padding(.horizontal, 24)
                    .frame(maxWidth: .infinity)
                    .background {
                        GeometryReader { content in
                            let frame = content.frame(in: .named("teamTranscript"))
                            Color.clear.onChange(of: frame) { rect in
                                follow.update(contentHeight: rect.height, viewportHeight: viewport.size.height,
                                              offset: -rect.minY)
                            }
                            .onChange(of: frame.height) { _ in
                                if follow.isFollowing { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        }
                    }
                }
                .coordinateSpace(name: "teamTranscript")
                .onAppear {
                    if let id = team.focusedAssignment {
                        proxy.scrollTo(id, anchor: .top); team.clearAssignmentFocus()
                    } else { proxy.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: team.focusedAssignment) { id in
                    guard let id else { return }
                    follow.pause()
                    proxy.scrollTo(id, anchor: .top); team.clearAssignmentFocus()
                }
                .onChange(of: team.assignments.last?.id) { _ in
                    follow.reset()
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }

    private func thread(_ task: MiniAssignment) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .trailing, spacing: 6) {
                if let attempt = task.attempt, attempt > 1 { Text("Attempt \(attempt)").font(.caption).foregroundStyle(.secondary) }
                Text(task.created.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Color.readableSecondary)
                if let reference = task.reference {
                    MiniQuote(reference: reference).frame(maxWidth: 320, alignment: .trailing)
                }
                Text(verbatim: task.prompt).textSelection(.enabled)
                    .font(.system(size: reading.pointSize)).lineSpacing(reading.lineSpacing)
                    .padding(.vertical, 10).padding(.horizontal, 15)
                    .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 18))
            }
            .padding(.leading, 42).frame(maxWidth: .infinity, alignment: .trailing)
            if let plan = task.plan {
                HStack {
                    Label("Independent review · " + plan.executionLabel, systemImage: "person.2.wave.2")
                    Spacer()
                    Text("\(task.turns.filter { $0.state == .complete }.count)/\(task.turns.count) complete")
                }.font(.caption).foregroundStyle(Color.readableSecondary)
                    .help(plan.synthesizer == nil ? "Independent contributions only" : "Independent contributions followed by synthesis")
            }
            ForEach(task.turns) { turn in
                if let plan = task.plan {
                    Text(plan.phase(for: turn.memberID)).font(.caption.weight(.medium))
                        .foregroundStyle(Color.readableSecondary).padding(.leading, 45)
                }
                contribution(turn, parallel: (task.plan?.parallelLimit ?? 1) > 1)
            }
            if task.turns.contains(where: { $0.state == .complete }) &&
                !task.turns.contains(where: { $0.state == .responding || $0.state == .queued }) {
                HStack {
                    Button { MessageClipboard.copy(task.resultPacket) } label: {
                        Label("Copy task report", systemImage: "doc.on.doc")
                    }
                    Button { savePacket(task) } label: {
                        Label("Save task report", systemImage: "square.on.square")
                    }
                }.buttonStyle(WorkspaceButtonStyle()).padding(.leading, 45)
            }
            if !task.savedPriorAttempts.isEmpty {
                DisclosureGroup("Previous unsuccessful attempts (\(task.savedPriorAttempts.count))") {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(task.savedPriorAttempts) { receipt in
                            Text("Attempt \(receipt.attempt) · historical, not reused").font(.caption.weight(.medium))
                            ForEach(receipt.turns) { turn in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("@\(turn.name) · \(turn.state.rawValue) · " +
                                         (turn.dispatch == nil ? "No recorded claim" : "Request may have run"))
                                        .font(.caption)
                                    if let problem = turn.problem {
                                        Text(verbatim: problem).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if !turn.text.isEmpty {
                                        Text(verbatim: MiniAttemptPresentation.preview(turn.text))
                                            .font(.caption).textSelection(.enabled)
                                        Button("Copy full prior output") { MessageClipboard.copy(turn.text) }
                                            .buttonStyle(.link)
                                    }
                                }
                            }
                        }
                    }.padding(.vertical, 7)
                }.font(.callout).padding(.leading, 45)
            }
            if task.id == team.assignments.last?.id && task.canRetry {
                Button("Review retry…", action: retry)
                    .buttonStyle(.link).padding(.leading, 45).disabled(!canRetry || !task.canPreserveAnotherAttempt)
                if !task.canPreserveAnotherAttempt {
                    Text("Retry history is full. Start a new task; the original attempts are preserved.")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 45)
                }
            }
        }
    }

    private func contribution(_ turn: MiniAssignment.Turn, parallel: Bool) -> some View {
        let text = turn.state == .responding && !parallel ? team.liveText : turn.text
        return HStack(alignment: .top, spacing: 12) {
            MiniChipPortrait(badge: turn.badge, size: 33)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Text(turn.name).font(.system(size: 14, weight: .semibold))
                        .help(turn.profile.map { $0.role + "\n" + $0.instructions } ?? turn.name)
                    Text(turn.model).font(.caption).foregroundStyle(Color.readableSecondary).lineLimit(1)
                    Spacer(minLength: 2)
                    if !text.isEmpty {
                        Button { MessageClipboard.copy(text) } label: {
                            Image(systemName: "doc.on.doc").frame(width: 22, height: 22)
                        }.help("Copy reply").accessibilityLabel("Copy reply from \(turn.name)")
                    }
                    if turn.state == .complete, !text.isEmpty {
                        Button { useInCode(turn) } label: {
                            Image(systemName: "chevron.left.forwardslash.chevron.right").frame(width: 22, height: 22)
                        }.help("Bring into Code as feedback").accessibilityLabel("Use \(turn.name)’s feedback in Code")
                        Button { save(turn) } label: {
                            Image(systemName: "square.on.square").frame(width: 22, height: 22)
                        }.help("Save in Artifacts").accessibilityLabel("Save \(turn.name)’s reply in Artifacts")
                    }
                    if turn.state == .complete, !team.members.isEmpty {
                        if let direct = team.direct {
                            Button { followUp(turn.id, direct) } label: {
                                Image(systemName: "arrowshape.turn.up.left").frame(width: 22, height: 22)
                            }.help("Reply").accessibilityLabel("Reply to \(turn.name)")
                        } else {
                            Menu {
                                ForEach(team.members) { member in
                                    Button(member.id == turn.memberID ? "Reply to \(member.name)" : "Hand off to \(member.name)") {
                                        followUp(turn.id, member)
                                    }
                                }
                            } label: {
                                Image(systemName: "arrowshape.turn.up.left").frame(width: 22, height: 22)
                            }
                            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                            .help("Reply or hand off").accessibilityLabel("Reply to or hand off \(turn.name)’s answer")
                        }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle())
                if !text.isEmpty {
                    MarkdownView(content: text).equatable().textSelection(.enabled)
                }
                switch turn.state {
                case .queued: Text(parallel ? "Waiting for next batch" : "Waiting for handoff").font(.callout).foregroundStyle(.secondary)
                case .responding:
                    if text.isEmpty { ProgressView().controlSize(.small) }
                case .failed, .stopped:
                    Text(turn.problem ?? "Stopped").font(.callout).foregroundStyle(Color.readableSecondary)
                case .complete: EmptyView()
                }
            }
        }
    }
}

struct MiniQuote: View {
    let reference: MiniAssignment.Reference
    var body: some View {
        HStack(spacing: 8) {
            Capsule().fill(Color.warmAccent).frame(width: 3, height: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("Replying to \(reference.author)").font(.caption.weight(.semibold))
                Text(verbatim: reference.excerpt).lineLimit(1).font(.callout).foregroundStyle(Color.readableSecondary)
            }
        }
        .help(reference.excerpt)
    }
}
