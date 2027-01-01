import Foundation
import SwiftUI

/// Read-only, stable release metadata. Never downloads executable assets,
/// follows redirects, uses account credentials or runs on launch.
enum ReleaseUpdates {
    static let endpoint = URL(string: "https://api.github.com/repos/ChipmunkLabs/chipmunk/releases/latest")!
    static let releasePage = URL(string: "https://github.com/ChipmunkLabs/chipmunk/releases")!
    static let responseLimit = 512 * 1024

    struct Version: Comparable, Equatable {
        let major: Int
        let minor: Int
        let patch: Int

        init?(_ value: String) {
            let trimmed = value.hasPrefix("v") ? String(value.dropFirst()) : value
            guard trimmed.utf8.count <= 32 else { return nil }
            let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 3,
                  pieces.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
                      && ($0.count == 1 || $0.first != "0") }),
                  let major = Int(pieces[0]), let minor = Int(pieces[1]), let patch = Int(pieces[2])
            else { return nil }
            self.major = major; self.minor = minor; self.patch = patch
        }

        var text: String { "\(major).\(minor).\(patch)" }
        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
        }
    }

    enum Result: Equatable {
        case current(Version), newer(Version), ahead(Version)
        case noPublicRelease, rateLimited, unavailable, invalidResponse, developmentBuild
    }

    private struct Metadata: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    static func request() -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Chipmunk-Release-Check", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func evaluate(status: Int, data: Data, installed: String?) -> Result {
        guard let installed, let local = Version(installed) else { return .developmentBuild }
        switch status {
        case 404: return .noPublicRelease
        case 403, 429: return .rateLimited
        case 200: break
        default: return .unavailable
        }
        guard data.count <= responseLimit,
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              !metadata.draft, !metadata.prerelease,
              let remote = Version(metadata.tag_name) else { return .invalidResponse }
        if local < remote { return .newer(remote) }
        if remote < local { return .ahead(remote) }
        return .current(remote)
    }

    static func check(installed: String?) async -> Result {
        guard let installed, Version(installed) != nil else { return .developmentBuild }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: PluginHTTP.NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == endpoint else { return .invalidResponse }
            guard http.statusCode == 200 else {
                return evaluate(status: http.statusCode, data: Data(), installed: installed)
            }
            guard response.expectedContentLength <= responseLimit else { return .invalidResponse }
            var data = Data()
            for try await byte in bytes {
                guard data.count < responseLimit else { return .invalidResponse }
                data.append(byte)
            }
            return evaluate(status: 200, data: data, installed: installed)
        } catch { return .unavailable }
    }
}

struct ReleaseUpdatesCard: View {
    let installedVersion: String?
    @State private var result: ReleaseUpdates.Result?
    @State private var checkTask: Task<Void, Never>?
    @State private var attempt: UUID?

    var body: some View {
        SettingsCard(title: "Software updates", detail: "Check the official GitHub repository for the latest public stable release. No account or automatic download is used.") {
            if let result {
                Label(message(result), systemImage: icon(result))
                    .font(.callout).foregroundStyle(Color.readableSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if checkTask != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking GitHub…").font(.callout)
                }
            }
            HStack(spacing: 9) {
                Button(checkTask == nil ? "Check for updates" : "Cancel check") {
                    if checkTask != nil { cancel() } else { check() }
                }.buttonStyle(ActionStyle(.primary))
                Link("View releases", destination: ReleaseUpdates.releasePage)
                    .font(.callout)
            }
            Text("A newer version is not proof of signing or compatibility. Review release notes and verify the developer signature before installing.")
                .font(.caption).foregroundStyle(Color.readableSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }.onDisappear { cancel() }
    }

    private func check() {
        result = nil
        let stamp = UUID()
        attempt = stamp
        checkTask = Task { @MainActor in
            let value = await ReleaseUpdates.check(installed: installedVersion)
            guard !Task.isCancelled, attempt == stamp else { return }
            result = value; checkTask = nil; attempt = nil
        }
    }

    private func cancel() {
        attempt = nil; checkTask?.cancel(); checkTask = nil
    }

    private func message(_ result: ReleaseUpdates.Result) -> String {
        switch result {
        case .current(let version): return "Your version number matches the latest listed stable version (\(version.text))."
        case .newer(let version): return "Version \(version.text) is listed on GitHub. Review its release notes before choosing to update."
        case .ahead(let version): return "Your version is newer than the latest public stable release (\(version.text))."
        case .noPublicRelease: return "No public stable release was found, or the repository is not publicly accessible."
        case .rateLimited: return "GitHub denied or limited the check. Try again later or open releases."
        case .unavailable: return "Couldn’t check GitHub. Check your connection and try again."
        case .invalidResponse: return "GitHub returned unexpected release metadata. Review releases manually."
        case .developmentBuild: return "This development build has no comparable stable version."
        }
    }

    private func icon(_ result: ReleaseUpdates.Result) -> String {
        switch result {
        case .current: return "checkmark.circle"
        case .newer: return "arrow.up.circle"
        case .ahead, .developmentBuild, .noPublicRelease: return "info.circle"
        default: return "exclamationmark.circle"
        }
    }
}
