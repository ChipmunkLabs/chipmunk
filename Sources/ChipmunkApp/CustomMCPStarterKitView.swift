import AppKit
import SwiftUI

/// Developer starter is an explicit local export into a new directory. It
/// never opens Terminal, launches Python, installs dependencies or imports
/// the manifest into the active workspace.
struct CustomMCPStarterKitView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = "My local plugin"
    @State private var portText = "8765"
    @State private var mode = CustomMCPProtocolMode.stateless2026
    @State private var kit: CustomMCPStarterKit?
    @State private var destination: CustomMCPStarterKit.Destination?
    @State private var exported: URL?
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(icon: "shippingbox", title: "Developer plugin starter",
                         detail: "Export three inert files. Run the trusted sample yourself if you choose.")
            Text("A disposable Python standard-library loopback server, data-only manifest and README. No program is launched, no provider is contacted and no plugin permission is granted. The example uses synthetic process-memory notes only.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if let exported {
                        completion(exported)
                    } else if let kit {
                        preview(kit)
                    } else {
                        form
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 280, maxHeight: 550)
            if let issue { Text(issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(ActionStyle(.primary))
            }
        }.padding(24).frame(width: 640)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Local definition name").font(.headline)
            TextField("My local plugin", text: $name).workspaceField()
            Text("Unprivileged loopback port").font(.headline)
            TextField("8765", text: $portText).workspaceField()
            Picker("Protocol", selection: $mode) {
                ForEach(CustomMCPProtocolMode.allCases, id: \.self) { item in Text(item.label).tag(item) }
            }.pickerStyle(.menu)
            Text("Choose an available local port (1024–65535). Chipmunk does not start or probe the port during export.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            Button("Prepare exact starter files…") {
                do {
                    guard let port = Int(portText), String(port) == portText else { throw CustomMCPStarterKit.Issue.invalid }
                    kit = try .bundled(name: name, port: port, mode: mode)
                    issue = nil
                } catch { issue = error.localizedDescription }
            }.buttonStyle(ActionStyle(.secondary)).accessibilityIdentifier("custom-mcp-prepare-starter")
        }
    }

    private func preview(_ plan: CustomMCPStarterKit) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Review exact export").font(.headline)
            Text(verbatim: plan.manifest.name).font(.callout.weight(.medium))
            Text(verbatim: plan.manifest.endpoint).font(.caption.monospaced()).textSelection(.enabled)
            Text(plan.manifest.mode.label).font(.caption)
            Text("Three new regular files, mode 0600. Manifest has no profiles, grants or credentials.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
            ForEach(plan.files) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: entry.name).font(.callout.weight(.medium))
                        Spacer()
                        Text("\(entry.bytes.count) bytes").font(.caption).foregroundStyle(Color.readableSecondary)
                    }
                    Text(verbatim: entry.fingerprint).font(.caption2.monospaced()).textSelection(.enabled)
                    DisclosureGroup("Exact file contents") {
                        ScrollView {
                            Text(verbatim: String(decoding: entry.bytes, as: UTF8.self)).font(.caption.monospaced())
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(minHeight: 65, maxHeight: 190)
                    }
                }.padding(8).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
            }
            if let destination {
                Label("Exact new folder destination", systemImage: "folder.badge.plus").font(.headline)
                Text(verbatim: destination.path).font(.callout.monospaced()).textSelection(.enabled)
                Text("The three reviewed files will be published atomically into this new folder. Existing files, directories and symlinks are never overwritten. If the selected path changes, the export stops.")
                    .font(.caption).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
                Button("Export reviewed starter to this new folder") {
                    do {
                        exported = try plan.publish(destination)
                        issue = nil
                    } catch {
                        issue = error.localizedDescription
                        self.destination = nil
                    }
                }.buttonStyle(ActionStyle(.primary)).accessibilityIdentifier("custom-mcp-publish-starter")
                Button("Choose another new folder…") { chooseDestination(plan) }.buttonStyle(ActionStyle(.quiet))
            } else {
                Button("Choose new folder…") { chooseDestination(plan) }
                    .buttonStyle(ActionStyle(.secondary)).accessibilityIdentifier("custom-mcp-starter-folder")
            }
            Button("Discard preview and edit starter") { kit = nil; destination = nil; issue = nil }
                .buttonStyle(ActionStyle(.quiet))
        }
    }

    private func chooseDestination(_ plan: CustomMCPStarterKit) {
        let panel = NSSavePanel()
        panel.title = "Choose a new folder for the developer starter"
        panel.nameFieldLabel = "New folder name:"
        panel.nameFieldStringValue = "Chipmunk-local-plugin-starter"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Review folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { destination = try plan.prepareDestination(url); issue = nil }
        catch { destination = nil; issue = error.localizedDescription }
    }

    private func completion(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Starter files exported", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            Text(verbatim: url.path).font(.callout.monospaced()).textSelection(.enabled)
            Text("Nothing is running. Open the exported README for the exact manual terminal command and import starter.chipplugin only after choosing to run the trusted sample.")
                .font(.callout).foregroundStyle(Color.readableSecondary).fixedSize(horizontal: false, vertical: true)
            if let kit {
                let command = "python3 " + CustomMCPStarterKit.serverName + " --port " + String(kit.port) + (kit.manifest.mode == .stateless2026 ? " --modern" : "")
                Text("From that folder, if you choose to run the sample yourself:").font(.caption)
                Text(verbatim: command).font(.callout.monospaced()).textSelection(.enabled)
            }
            Button("Show exported folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(ActionStyle(.secondary))
        }
    }
}
