import Foundation
import SwiftUI

/// Exact local review details, not execution authority. The surrounding
/// pending-action sheet owns the one-shot approval and its pinned footer.
struct CodingCheckApprovalDetails: View {
    let process: ProjectProcess
    @State var showInvocation = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text("Command preview").font(.caption.weight(.semibold)).foregroundStyle(Color.readableSecondary)
                Text(verbatim: process.commandLine)
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                if let source = process.reviewedCheckSource {
                    Label("Reviewed test declaration: " + source.id, systemImage: "checkmark.shield")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let report = process.reviewedMavenReport {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(report.relativePath, systemImage: "doc.text.magnifyingglass")
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("After this check, only this exact fresh class report may be read for named test evidence; no report text is sent or retained.")
                            .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let wrapper = process.reviewedWrapper {
                    Label("Reviewed project wrapper: " + wrapper.id, systemImage: "doc.text")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Text("Java checks execute the reviewed wrapper text and request offline mode. A wrapper may still bootstrap its tool distribution; approved project scripts retain normal network and file access.")
                        .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("Exact executable and argument values", isExpanded: $showInvocation) {
                    VStack(alignment: .leading, spacing: 7) {
                        let invocation = invocation
                        argument("Executable", invocation.executable)
                        ForEach(Array(invocation.arguments.enumerated()), id: \.offset) { index, value in
                            argument("Argument \(index + 1) · \(value.utf8.count.formatted()) bytes", value)
                        }
                        if let javaHome = process.javaHome { argument("JAVA_HOME", javaHome) }
                        if process.offlineGo {
                            argument("Go environment", "GOENV=off\nGONOPROXY=none\nGOPROXY=off\nGOSUMDB=off\nGOTOOLCHAIN=local")
                        }
                    }.padding(.top, 6)
                }.font(.callout.weight(.medium))
                    .accessibilityIdentifier("coding-check-exact-invocation")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
        }.frame(minHeight: 85, maxHeight: .infinity)
            .accessibilityIdentifier("coding-check-approval-scroll")
    }

    private var invocation: (executable: String, arguments: [String]) {
        if let wrapper = process.reviewedWrapper, let interpreter = ProjectProcess.wrapperInterpreter(wrapper) {
            // Mirrors the displayed fixed wrapper adapter only. The runner
            // still independently revalidates actual source/interpreter.
            return (interpreter, ["-c", wrapper.text, "./" + wrapper.id] + process.arguments)
        }
        return (process.executable, process.arguments)
    }

    private func argument(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(Color.readableSecondary)
            Text(verbatim: value.isEmpty ? "(empty argument)" : value)
                .font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(7).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct CodingPendingCheckPanel: View {
    let process: ProjectProcess
    let rootPath: String
    let expires: Date
    let scopeBlocked: Bool
    let reading: Bool
    let validating: Bool
    let decline: () -> Void
    let approve: () -> Void
    @State var showInvocation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "play.circle", title: "Run a project check?",
                         detail: "One use · Expires " + expires.formatted(date: .omitted, time: .standard))
            Text(verbatim: rootPath).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                .truncationMode(.middle).textSelection(.enabled).help(rootPath)
            CodingCheckApprovalDetails(process: process, showInvocation: showInvocation).layoutPriority(1)
            CodingExecutionWarning()
                .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.warmAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .fixedSize(horizontal: false, vertical: true)
            if scopeBlocked {
                Label("Project indexing is paused. Decline this review and choose a supported project folder.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Color.warmAccent).fixedSize(horizontal: false, vertical: true)
            } else if reading {
                Label("Wait for the current project refresh before approving.", systemImage: "clock")
                    .font(.caption).foregroundStyle(Color.readableSecondary)
            }
            Divider()
            HStack(spacing: 8) {
                Button(validating ? "Cancel approval" : "Decline", action: decline)
                    .keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(.quiet))
                    .accessibilityIdentifier("coding-check-decline")
                Spacer(minLength: 1)
                if validating {
                    ProgressView().controlSize(.small)
                    Text("Rechecking source eligibility…").font(.caption).foregroundStyle(Color.readableSecondary)
                        .lineLimit(1).truncationMode(.tail)
                        .accessibilityLabel("Approval not started: rechecking source eligibility")
                }
                Button("Run once", action: approve).buttonStyle(ActionStyle(.primary))
                    .disabled(scopeBlocked || reading || validating)
                    .accessibilityIdentifier("coding-check-run-once")
            }
        }
    }
}
