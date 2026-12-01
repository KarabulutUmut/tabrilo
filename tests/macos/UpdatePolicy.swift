import Foundation

@main
struct UpdatePolicyCheck {
    static func main() {
        let app = "com.karabulutumut.tabrilo.core"
        let stable = UpdateDelivery(feed: URL(string: UpdateDelivery.appcast)!, identifier: app, channel: "stable")!
        let release = UpdateDelivery.repository + "/v0.2.4/Tabrilo-0.2.4-macos-arm64.zip"
        func accepts(_ value: String) -> Bool {
            stable.permits(URL(string: value)!, version: "0.2.4", build: 200, channel: "stable-core-arm64")
        }
        precondition(accepts(release))
        for (old, new) in [("https:", "http:"), ("github.com", "user@github.com"), ("tabrilo/", "another/"),
                          ("v0.2.4", "v0.2.3"), ("arm64", "x64"), (".zip", ".zip?a"), (".zip", ".zip#anchor")] {
            precondition(!accepts(release.replacingOccurrences(of: old, with: new)))
        }
        let storage = "https://release-assets.githubusercontent.com/github-production-release-asset/1459015439/abc-123?sig=value"
        func redirect(_ current: String, _ target: String) -> Bool {
            TabriloAllowsReleaseRedirect(URL(string: release)!, URL(string: current)!, URL(string: target)!)
        }
        precondition(redirect(release, storage))
        precondition(!redirect(storage, storage))
        precondition(!redirect(storage, "https://example.invalid/another-hop"))
        precondition(!accepts(storage))
        for (old, new) in [("https:", "http:"), (".com/", ".com.example/"), ("//release", "//secret@release"),
                           ("1459015439", "8"), ("/abc", "/../abc"), (".com/", ".com:8080/")] {
            precondition(!redirect(release, storage.replacingOccurrences(of: old, with: new)))
        }
        let loop = URL(string: "http://127.0.0.1:12345/feed.xml")!
        precondition(UpdateDelivery(feed: loop, identifier: app, channel: "stable") == nil)
        precondition(UpdateDelivery(feed: loop, identifier: app, channel: "rehearsal") == nil)
        let id = "com.karabulutumut.tabrilo.rehearsal.core." + UUID().uuidString.lowercased()
        precondition(UpdateDelivery(feed: loop, identifier: id, channel: "rehearsal") != nil)
        print("Verified canonical feed, repository, version, architecture, storage and rehearsal isolation.")
    }
}
