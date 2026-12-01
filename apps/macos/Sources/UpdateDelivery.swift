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

}
