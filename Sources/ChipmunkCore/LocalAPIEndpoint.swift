import Foundation

/// The API root for a local OpenAI-compatible service. A bare origin
/// means /v1. An explicit path (for example /api/v1) is used as supplied.
public struct LocalAPIEndpoint: Equatable, Sendable {
    public let url: URL

    // Only an explicit choice in the UI can create the built-in route.
    // Keep the text initializer restricted to loopback HTTP addresses.
    public static let onDevice = LocalAPIEndpoint(builtIn: URL(string: "chipmunk-local://apple")!)
    private init(builtIn: URL) { url = builtIn }
    public var isOnDevice: Bool { self == .onDevice }
    public var label: String { isOnDevice ? "Apple · On this Mac" : url.absoluteString }
    public static func stored(_ value: String) -> Self? {
        value == onDevice.url.absoluteString ? .onDevice : Self(value)
    }

    public init?(_ text: String) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: input),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.percentEncodedHost?.lowercased(),
              ["localhost", "127.0.0.1", "[::1]"].contains(host),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 80),
              input.utf8.allSatisfy({ (33...126).contains($0) && $0 != 0x5c && $0 != 0x25 }),
              parts.percentEncodedPath == parts.path
        else { return nil }

        let segments = parts.path.utf8.split(separator: 0x2f).map { String(decoding: $0, as: UTF8.self) }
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
