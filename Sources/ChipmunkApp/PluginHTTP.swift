import Foundation

/// Shared by the provider adapters and OAuth token exchange. No cookies,
/// redirects, credential storage, disk caching or provider error bodies.
enum PluginHTTP {
    struct Response: Sendable {
        let data: Data
        let sessionID: String?
        /// Only populated for a direct slack.com Web API response. Never
        /// persisted, logged, or used to broaden a token's permissions.
        let slackOAuthScopes: Set<String>?
        init(data: Data, sessionID: String? = nil, slackOAuthScopes: Set<String>? = nil) {
            self.data = data; self.sessionID = sessionID; self.slackOAuthScopes = slackOAuthScopes
        }
    }

    static func slackScopes(_ raw: String?) -> Set<String>? {
        guard let raw, (1...8192).contains(raw.utf8.count) else { return nil }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...128).contains(parts.count), parts.allSatisfy({ part in
            (1...128).contains(part.utf8.count) && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [45, 58, 95, 46].contains($0) }
        }) else { return nil }
        return Set(parts)
    }

    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func request(_ url: URL, bearer: String) throws -> URLRequest {
        try LocalCredentials.validate(bearer)
        var request = URLRequest(url: url)
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func encode(_ pairs: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return pairs.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }

    static func send(_ request: URLRequest, rpcID: Int? = nil, notification: Bool = false)
        async throws -> Response {
        try Task.checkCancellation()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw PluginIssue.invalidResponse }
            switch http.statusCode {
            case 200..<300: break
            case 401: throw PluginIssue.expired
            case 403: throw PluginIssue("Access denied. Check this app’s permissions and your workspace policy.")
            case 429: throw PluginIssue("The service’s request limit was reached. Wait a moment and try again.")
            case 400, 422: throw PluginIssue("The service declined the request. Check your search syntax and plugin setup.")
            case 404: throw PluginIssue("Resource not found. Check the organization, repository and account access.")
            default: throw PluginIssue("Service unavailable (HTTP \(http.statusCode)). Try again later.")
            }
            let sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id")
            let isDirectSlack = request.url?.scheme == "https" && request.url?.host == "slack.com" && request.url?.path.hasPrefix("/api/") == true
            let scopes = isDirectSlack ? slackScopes(http.value(forHTTPHeaderField: "X-OAuth-Scopes")) : nil
            if notification { return .init(data: Data(), sessionID: sessionID, slackOAuthScopes: scopes) }

            let limit = 2 * 1024 * 1024
            guard response.expectedContentLength <= limit else { throw PluginIssue.oversized }
            let streaming = response.mimeType?.lowercased() == "text/event-stream"
            var buffer = Data()
            var event = Data()
            var count = 0
            for try await byte in bytes {
                count += 1
                guard count <= limit else { throw PluginIssue.oversized }
                if count % 4096 == 0 { try Task.checkCancellation() }
                if !streaming || byte != 10 {
                    buffer.append(byte)
                    continue
                }
                // A stream may include progress, keep-alives or several data
                // lines. Stop as soon as the matching response is complete.
                if buffer.last == 13 { buffer.removeLast() }
                if buffer.isEmpty {
                    if let rpcID, matches(event, id: rpcID) { return .init(data: event, sessionID: sessionID, slackOAuthScopes: scopes) }
                    event.removeAll(keepingCapacity: true)
                } else if buffer.starts(with: "data:".utf8) {
                    if !event.isEmpty { event.append(10) }
                    event.append(buffer.dropFirst(5))
                }
                buffer.removeAll(keepingCapacity: true)
            }
            if streaming {
                if let rpcID, matches(event, id: rpcID) { return .init(data: event, sessionID: sessionID, slackOAuthScopes: scopes) }
                throw PluginIssue.invalidResponse
            }
            return .init(data: buffer, sessionID: sessionID, slackOAuthScopes: scopes)
        } catch let issue as PluginIssue {
            throw issue
        } catch {
            try Task.checkCancellation()
            throw PluginIssue("Couldn’t reach the service. Check your network and try again.")
        }
    }

    private static func matches(_ data: Data, id: Int) -> Bool {
        guard !data.isEmpty, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return json["id"] as? Int == id && json["method"] == nil
    }
}
