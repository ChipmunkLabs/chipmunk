import Foundation
import CoreFoundation

/// Normalize just the fields that are shown in the picker. Discard provider
/// metadata and embedded resources, and never follow URLs automatically.
enum PluginResults {
    private typealias Object = [String: Any]
    private typealias Item = PluginResult.Item

    private static func text(_ object: Object, _ keys: String...) -> String {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let number = object[key] as? NSNumber { return number.stringValue }
        }
        return ""
    }

    private static func structuredID(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c", "C", "s", "S", "i", "I", "l", "L", "q", "Q"].contains(String(cString: number.objCType)) else { return nil }
        return number.stringValue
    }

    private static func joined(_ fields: [String], by separator: String = " · ") -> String {
        fields.filter { !$0.isEmpty }.joined(separator: separator)
    }

    private static func clipped(_ value: String, to limit: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.unicodeScalars.prefix(limit + 1).filter {
            !($0.properties.isBidiControl || ($0.properties.generalCategory == .control && !CharacterSet.whitespacesAndNewlines.contains($0)))
        }
        return String(String.UnicodeScalarView(safe.prefix(limit))) + (safe.count > limit ? "…" : "")
    }

    private static func link(_ raw: String, for plugin: WorkspacePlugin) -> URL? {
        guard raw.utf8.count <= 2048, !raw.contains("\\"), !raw.contains(where: \.isWhitespace),
              let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil,
              let host = parts.host?.lowercased(), host.contains("."),
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) })
        else { return nil }
        let allowed: Bool
        switch plugin {
        case .gmail: allowed = host == "mail.google.com"
        case .slack: allowed = host == "slack.com" || host.hasSuffix(".slack.com")
        case .github: allowed = host == "github.com"
        case .linear: allowed = host == "linear.app" || host.hasSuffix(".linear.app")
        case .sentry: allowed = host == "sentry.io" || host.hasSuffix(".sentry.io")
        case .context7, .brave:
            // Documentation can point at many different publishers.
            allowed = host.last?.isLetter == true && !host.hasSuffix(".local") && !host.hasSuffix(".localhost")
        }
        return allowed ? parts.url : nil
    }

    private static func item(_ plugin: WorkspacePlugin, _ title: String, _ detail: String, _ url: String) -> Item {
        let name = clipped(title, to: 180)
        return Item(title: name.isEmpty ? plugin.name : name,
                    detail: clipped(detail, to: plugin == .context7 ? 1800 : 900), link: link(url, for: plugin))
    }

    static func web(_ json: Any) throws -> PluginResult {
        guard let root = json as? Object else { throw PluginIssue.invalidResponse }
        if root["web"] == nil, root["type"] as? String == "search", root["query"] is Object {
            return PluginResult(items: [])
        }
        guard let web = root["web"] as? Object, let results = web["results"] as? [Object] else {
            throw PluginIssue.invalidResponse
        }
        let items = results.prefix(16).compactMap { row -> Item? in
            let description = joined([text(row, "age"), text(row, "description")])
            let hit = item(.brave, text(row, "title"), description, text(row, "url"))
            guard hit.link != nil else { return nil }
            return hit
        }
        if !results.isEmpty && items.isEmpty { throw PluginIssue.invalidResponse }
        return PluginResult(items: Array(items.prefix(8)))
    }

    private static func rows(_ value: Any, keys: [String]) throws -> [Object] {
        if let array = value as? [Object] { return Array(array.prefix(8)) }
        if let object = value as? Object {
            for key in keys {
                if let array = object[key] as? [Object] { return Array(array.prefix(8)) }
            }
        }
        throw PluginIssue.invalidResponse
    }

    private static func readOnlyMCPItems(_ result: PluginResult) -> [Item] {
        result.items.map { row in
            // MCP's structuredContent and JSON text are untrusted tool
            // outputs, not direct authenticated REST rows. Never derive a
            // write target from either, even when the fields resemble REST.
            var copy = row
            copy.writeTarget = nil
            return copy
        }
    }

    static func mcp(_ result: [String: Any], plugin: WorkspacePlugin) throws -> PluginResult {
        if let structured = result["structuredContent"],
           let parsed = try? parse(structured, plugin: plugin) { return .init(items: readOnlyMCPItems(parsed)) }
        guard let content = result["content"] as? [Object] else { throw PluginIssue.invalidResponse }
        var items: [Item] = []
        for block in content where block["type"] as? String == "text" {
            guard let body = block["text"] as? String, !body.isEmpty else { continue }
            if let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) {
                let parsed = try parse(json, plugin: plugin)
                items.append(contentsOf: readOnlyMCPItems(parsed))
            } else {
                // Some servers return formatted text instead of JSON. Treat
                // it as inert text and only offer a link to the named service.
                let lines = body.split(whereSeparator: \.isNewline)
                let title = String(lines.first?.prefix(120) ?? "")
                let detail = title.count < (lines.first?.count ?? 0) ? body : lines.dropFirst().joined(separator: "\n")
                let url = body.split { $0.isWhitespace || "<>|[]()\"".contains($0) }
                    .first { $0.hasPrefix("https://") && link(String($0), for: plugin) != nil }
                items.append(item(plugin, title, detail, url.map(String.init) ?? ""))
            }
            if items.count >= 8 { break }
        }
        return PluginResult(items: Array(items.prefix(8)))
    }

    private static func parse(_ json: Any, plugin: WorkspacePlugin) throws -> PluginResult {
        let root = json as? Object
        let value = root?["result"] ?? json
        switch plugin {
        case .github: return try github(value)
        case .gmail:
            if let root, root.isEmpty || text(root, "resultCountEstimate") == "0" { return PluginResult(items: []) }
            let threads = try rows(value, keys: ["threads"])
            return PluginResult(items: threads.map { thread in
                let latest = (thread["messages"] as? [Object])?.last ?? thread
                let sender = latest["sender"] as? Object
                let author = sender.map { text($0, "displayName", "emailAddress", "address") } ?? text(latest, "sender")
                let byline = joined([author, text(latest, "date")])
                let url = text(thread, "viewUrl")
                return item(.gmail, text(latest, "subject"), joined([byline, text(latest, "snippet")], by: "\n"),
                            url.isEmpty ? text(latest, "viewUrl") : url)
            })
        case .slack:
            var hits = (value as? Object)?["results"] ?? value
            if let messages = (hits as? Object)?["messages"] { hits = messages }
            let messages = try rows(hits, keys: ["matches", "items", "messages", "results"])
            return PluginResult(items: messages.map { message in
                let channel = (message["channel"] as? Object).map { text($0, "name", "id") }
                    ?? text(message, "channel_name", "channel", "channel_id")
                let author = (message["user"] as? Object).map { text($0, "real_name", "name") }
                    ?? text(message, "username", "user_name", "user")
                let name = joined([channel.isEmpty ? "" : "#\(channel)", author])
                return item(.slack, name, text(message, "text", "content", "message"), text(message, "permalink", "url"))
            })
        case .linear:
            let issues = try rows(value, keys: ["issues", "nodes", "items"])
            return PluginResult(items: issues.map { issue in
                let title = joined([text(issue, "identifier"), text(issue, "title")])
                let detail = joined([text(issue, "status"), text(issue, "description")], by: "\n")
                return item(.linear, title, detail, text(issue, "url"))
            })
        case .sentry, .context7, .brave: throw PluginIssue.invalidResponse
        }
    }

    static func github(_ json: Any) throws -> PluginResult {
        let matches = try rows(json, keys: ["items", "issues", "pull_requests", "pullRequests"])
        return PluginResult(items: matches.map { issue in
            let number = text(issue, "number")
            let url = githubLink(issue)
            let repo = link(url, for: .github)?.path.split(separator: "/").prefix(2).joined(separator: "/") ?? ""
            let title = joined([number.isEmpty ? repo : "\(repo)#\(number)", text(issue, "title")])
            let info = joined([text(issue, "state"), text(issue, "body")], by: "\n")
            var result = item(.github, title, info, url)
            // A structured row must agree with its displayed canonical link.
            if result.link?.absoluteString == url, issue["html_url"] as? String == url,
               let rowNumber = structuredID(issue["number"]),
               let candidate = PluginSearchWriteTarget.github(permalink: url, number: rowNumber),
               let repo = GitHubPullRequest(candidate.target)?.repository,
               issue["repository_url"] as? String == "https://api.github.com/repos/" + repo {
                result.writeTarget = candidate
            }
            return result
        })
    }

    // GitHub search can return an API issue URL plus a nested PR reference.
    // Only convert a validated GitHub PR path to a link for the review picker.
    private static func githubLink(_ row: Object) -> String {
        let pull = row["pull_request"] as? Object ?? row["pullRequest"] as? Object
        let candidates = [text(row, "html_url", "htmlUrl"), text(pull ?? [:], "html_url", "htmlUrl", "url"),
                          text(row, "url")]
        for candidate in candidates where !candidate.isEmpty {
            if GitHubPullRequest(candidate) != nil { return candidate }
            guard let parts = URLComponents(string: candidate), parts.scheme == "https",
                  parts.host == "api.github.com", parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.query == nil, parts.fragment == nil, !parts.percentEncodedPath.contains("%") else { continue }
            let path = parts.path.split(separator: "/", omittingEmptySubsequences: false)
            guard path.count == 6, path[0].isEmpty, path[1] == "repos",
                  path[4] == "pulls" || (path[4] == "issues" && pull != nil),
                  let pr = GitHubPullRequest("\(path[2])/\(path[3])#\(path[5])") else { continue }
            return "https://github.com/\(pr.repository)/pull/\(pr.number)"
        }
        return candidates.first { link($0, for: .github) != nil } ?? ""
    }

    static func sentry(_ json: Any) throws -> PluginResult {
        let issues = try rows(json, keys: [])
        return PluginResult(items: issues.map { issue in
            let title = joined([text(issue, "shortId"), text(issue, "title")])
            let detail = joined([text(issue, "level"), text(issue, "status"), text(issue, "culprit")])
            let raw = text(issue, "permalink")
            var result = item(.sentry, title, detail, raw)
            if result.link?.absoluteString == raw, let rowID = structuredID(issue["id"]) {
                result.writeTarget = PluginSearchWriteTarget.sentry(permalink: raw, id: rowID)
            }
            return result
        })
    }

    static func documentation(_ json: Any) throws -> PluginResult {
        guard let root = json as? Object, root["codeSnippets"] != nil || root["infoSnippets"] != nil
        else { throw PluginIssue.invalidResponse }
        let code = root["codeSnippets"] as? [Object] ?? []
        let info = root["infoSnippets"] as? [Object] ?? []
        let ranked = (code + info).sorted { ($0["rank"] as? Int ?? .max) < ($1["rank"] as? Int ?? .max) }
        return PluginResult(items: ranked.prefix(8).map { snippet in
            let name = text(snippet, "codeTitle", "pageTitle", "breadcrumb", "libraryId")
            let sample = (snippet["codeList"] as? [Object])?.first?["code"] as? String ?? ""
            let detail = joined([text(snippet, "codeDescription", "content"), sample], by: "\n")
            return item(.context7, name, detail, text(snippet, "codeId", "pageId"))
        })
    }
}
