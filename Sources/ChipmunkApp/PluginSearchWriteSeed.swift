import Foundation

/// An inert draft target derived only from a provider's structured issue row.
/// It contains no message text or provider permission. Exact provider target
/// verification and a separate one-shot confirmation remain mandatory.
struct PluginSearchWriteTarget: Equatable, Sendable {
    let kind: PluginWriteKind
    let target: String
    let permalink: String
    let organization: String?

    private static func canonical(_ raw: String) -> (host: String, path: [String])? {
        guard (1...2048).contains(raw.utf8.count), raw.hasPrefix("https://"),
              raw.utf8.allSatisfy({ (33...126).contains($0) }), !raw.contains("%"), !raw.contains("\\"),
              let parts = URLComponents(string: raw), parts.scheme == "https", let host = parts.host,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
              host == host.lowercased(), parts.url?.absoluteString == raw else { return nil }
        var path = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard path.first == "" else { return nil }
        path.removeFirst()
        if path.last == "" { path.removeLast() }
        guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return (host, path)
    }

    private static func positiveID(_ text: String, limit: Int) -> Bool {
        (1...limit).contains(text.utf8.count) && text.first != "0"
            && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func github(permalink raw: String, number: String) -> Self? {
        guard let url = canonical(raw), url.host == "github.com", url.path.count == 4,
              url.path[2] == "issues" || url.path[2] == "pull", positiveID(number, limit: 19),
              url.path[3] == number,
              let parsed = GitHubPullRequest("\(url.path[0])/\(url.path[1])#\(number)"),
              parsed.label == "\(url.path[0])/\(url.path[1])#\(number)" else { return nil }
        return .init(kind: .githubComment, target: parsed.label, permalink: raw, organization: nil)
    }

    static func sentry(permalink raw: String, id: String) -> Self? {
        guard let url = canonical(raw), positiveID(id, limit: 32), url.path.last == id else { return nil }
        let slug: String
        if url.host == "sentry.io", url.path.count == 4,
           url.path[0] == "organizations", url.path[2] == "issues" {
            slug = url.path[1]
        } else if url.host.hasSuffix(".sentry.io"), url.path.count == 2, url.path.first == "issues" {
            slug = String(url.host.dropLast(".sentry.io".count))
        } else { return nil }
        guard (1...128).contains(slug.utf8.count), slug.first != "-", slug.last != "-",
              slug.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
        return .init(kind: .sentryComment, target: id, permalink: raw, organization: slug)
    }
}

/// In-memory evidence for one exact visible row, not a reusable capability.
struct PluginSearchWriteSeed: Equatable, Identifiable, Sendable {
    let panel: UUID
    let call: UUID
    let itemIndex: Int
    let project: UUID
    let ticket: PluginLibrary.Ticket
    let value: PluginSearchWriteTarget
    var id: UUID { call }
}
