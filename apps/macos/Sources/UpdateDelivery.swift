import Foundation

struct UpdateDelivery {
    let feed: URL
    let rehearsal: Bool
    static let repository = "https://github.com/KarabulutUmut/tabrilo/releases/download"
    static let appcast = "https://karabulutumut.github.io/tabrilo/updates/macos-arm64.xml"

    init?(feed: URL, identifier: String, channel: String) {
        rehearsal = channel == "rehearsal"
        if rehearsal {
            guard identifier.range(of: #"^com\.karabulutumut\.tabrilo\.rehearsal\.core\.[a-f0-9-]{36}$"#, options: .regularExpression) != nil,
                  let port = feed.port, (1...65535).contains(port),
                  feed.absoluteString == "http://127.0.0.1:\(port)/feed.xml" else { return nil }
        } else {
            guard identifier == "com.karabulutumut.tabrilo.core", channel == "stable",
                  feed.absoluteString == Self.appcast else { return nil }
        }
        self.feed = feed
    }

    func permits(_ url: URL, version: String, build: Int, channel: String) -> Bool {
        guard build > 0, version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              channel == (rehearsal ? "rehearsal-core-arm64" : "stable-core-arm64") else { return false }
        let expected = rehearsal
            ? feed.deletingLastPathComponent().appendingPathComponent("Tabrilo-\(channel)-\(build).zip").absoluteString
            : Self.repository + "/v\(version)/Tabrilo-\(version)-macos-arm64.zip"
        return url.absoluteString == expected
    }

    // Only the canonical release URL may supply the time-limited storage URL.
    static func permitsStorage(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "release-assets.githubusercontent.com", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath.range(of: #"^/github-production-release-asset/1459015439/[A-Za-z0-9-]+$"#,
                                            options: .regularExpression) != nil else { return false }
        return true
    }
}

final class ReleaseAssetLocation: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func resolve(_ enclosure: URL) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: enclosure)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, [301, 302, 303, 307, 308].contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"), let target = URL(string: location),
              UpdateDelivery.permitsStorage(target) else {
            throw URLError(.redirectToNonExistentLocation, userInfo: [NSLocalizedDescriptionKey: "GitHub did not provide a compatible release download."])
        }
        return target
    }
}
