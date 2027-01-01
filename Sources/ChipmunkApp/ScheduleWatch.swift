import Foundation

/// Inputs are opt-in and attached to one task. An artifact grant resolves
/// only its current title and text, never linked files or other versions.
struct ScheduleScope: Codable, Equatable {
    enum Rule: String, Codable, CaseIterable {
        case changes = "Any change"
        case blockers = "New blockers"
    }
    struct Quiet: Codable, Equatable {
        var start = 22
        var end = 8
        var valid: Bool { (0...23).contains(start) && (0...23).contains(end) && start != end }
        func contains(hour: Int) -> Bool {
            start < end ? hour >= start && hour < end : hour >= start || hour < end
        }
    }
    struct Preference: Codable, Equatable {
        var text: String
        var expires: Date
        var paused = false
    }

    var artifactID: UUID?
    var file: ProjectWatch?
    var sourceID: UUID? { file?.id ?? artifactID }
    var rule: Rule = .changes
    var quiet: Quiet?
    var preference: Preference?
    var valid: Bool {
        (artifactID == nil || file == nil) && (file?.valid ?? true) &&
        (quiet?.valid ?? true) && (preference?.text.utf8.count ?? 0) <= 1024 &&
            (preference?.expires.timeIntervalSince1970.isFinite ?? true)
    }

    func includedPreference(at date: Date) -> String? {
        guard let preference, !preference.paused, preference.expires > date, !preference.text.isEmpty else { return nil }
        return preference.text
    }

    var summary: String {
        var items: [String] = []
        if let file { items.append(file.name) }
        if sourceID != nil { items.append(rule.rawValue) }
        if quiet != nil { items.append("Quiet hours") }
        if preference != nil { items.append("Preference") }
        return items.isEmpty ? "Add a source, quiet hours or a preference" : items.joined(separator: " · ")
    }
}

struct ScheduleEvidence: Codable, Equatable {
    static let limit = 24 * 1024
    let id: UUID
    let name: String
    let text: String
    let captured: Date

    init(_ item: Artifact, at date: Date) {
        id = item.id
        name = item.displayTitle
        text = item.body
        captured = date
    }

    init(file: ProjectFile, watch: ProjectWatch, at date: Date) {
        id = watch.id
        name = String(watch.name.prefix(160))
        text = file.text
        captured = date
    }

    var valid: Bool { name.count <= 160 && text.utf8.count <= Self.limit && captured.timeIntervalSince1970.isFinite }
}

struct ScheduleChange: Codable, Equatable {
    let old: ScheduleEvidence?
    let new: ScheduleEvidence
    let rule: ScheduleScope.Rule

    var valid: Bool { new.valid && old.map { $0.id == new.id && $0.valid } ?? true }

    /// Compare line counts so a moved or duplicated issue isn't mistaken
    /// for a new blocker. Ignore resolved and checked-off items.
    var blockers: [String] {
        func marked(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline).compactMap { raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                let lower = line.lowercased()
                guard !lower.hasPrefix("- [x]"), !lower.hasPrefix("* [x]"),
                      lower.range(of: #"\b(blocked|blocker|blocking)\b"#, options: .regularExpression) != nil,
                      lower.range(of: #"\b(unblocked|resolved|fixed|no longer blocked|not blocked)\b"#,
                                  options: .regularExpression) == nil else { return nil }
                return line
            }
        }
        let before = Set(marked(old?.text ?? ""))
        var seen = before
        return marked(new.text).filter { seen.insert($0).inserted }
    }

    var skipReason: String? {
        guard let old else { return "Baseline saved. The next check will compare against this version." }
        if old.text.utf8.elementsEqual(new.text.utf8) { return "No changes since the last check." }
        if rule == .blockers && blockers.isEmpty { return "No new blockers." }
        return nil
    }

    var prompt: String {
        let label = rule == .blockers ? "New blocker lines" : "Changes since the previous check"
        let content: String
        if rule == .blockers { content = blockers.joined(separator: "\n") }
        else if let diff = try? ReviewPatch.compare(old?.text ?? "", new.text, name: "Source") {
            content = String(diff.text.prefix(48_000))
        } else {
            content = "Previous version\n\(old?.text ?? "")\nCurrent version\n\(new.text)"
        }
        return ComposerReference.quoted(name: label + " · " + new.name, content: content)
    }
}

extension ScheduledPrompt {
    func isQuiet(at date: Date) -> Bool {
        scope?.quiet?.contains(hour: calendar.component(.hour, from: date)) == true
    }

    @MainActor func sourceIssue(in model: ChatViewModel) -> String? {
        if let file = scope?.file, file.projectPath(in: model.projects) == nil {
            return "Choose the project file again in Task options."
        }
        return sourceIssue(in: model.artifacts)
    }

    @MainActor func sourceIssue(in library: ArtifactLibrary) -> String? {
        guard let id = scope?.artifactID else { return nil }
        guard !library.loadFailed, let source = library.items.first(where: { $0.id == id }) else {
            return "Source missing · Choose another artifact"
        }
        if library.unsaved { return "Waiting for saved changes" }
        if source.body.utf8.count > ScheduleEvidence.limit { return "Source exceeds 24 KB · Edit the task" }
        return nil
    }
}

extension ScheduleRun {
    var requestText: String {
        [prompt, preference.map { "Preference for this task\n\($0)" }, change?.prompt]
            .compactMap { $0 }.joined(separator: "\n\n")
    }
}
