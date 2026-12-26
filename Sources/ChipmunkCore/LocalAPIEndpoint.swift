import Foundation

/// The API root for a local OpenAI-compatible service. A bare origin
/// means /v1. An explicit path (for example /api/v1) is used as supplied.
public struct LocalAPIEndpoint: Equatable, Sendable {
    public let url: URL

    public init?(_ text: String) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.percentEncodedHost?.lowercased(),
              ["localhost", "127.0.0.1", "[::1]"].contains(host),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 80),
              !input.contains("\\"), !input.contains("%"), !input.contains(where: \.isWhitespace)
        else { return nil }

        let segments = parts.path.split(separator: "/")
        guard !segments.contains("."), !segments.contains(".."),
              segments.last != "models", segments.last != "completions" else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.path = segments.isEmpty ? "/v1" : "/" + segments.joined(separator: "/")
        guard let url = parts.url else { return nil }
        self.url = url
    }
}

/// Never forward a local model request or its conversation to another URL.
final class LocalRedirectPolicy: NSObject, URLSessionTaskDelegate {
    static let shared = LocalRedirectPolicy()

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
