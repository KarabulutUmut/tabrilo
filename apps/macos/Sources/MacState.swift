import Foundation

struct RecentOutput: Codable {
    let operation: String
    let path: String
    let created: Date
}

struct MacPreferences: Codable {
    var version = 3
    var appearance = "System"
    var keepHistory = true
    var useTray = true
    var checkUpdatesOnStartup = false
    var showWebP = false
    var jpegQuality = 88
    var modeKeys = ["Shift", "Ctrl", "Alt"]
    var shortcuts: [String: String] = [:]
    var exportDirectory: String?
    var recent: [RecentOutput] = []
}

@MainActor
final class MacState {
    let file: URL
    private(set) var value = MacPreferences()
    private(set) var recoveryMessage: String?
    private var writable = true

    init(root: URL? = nil, defaults: UserDefaults = .standard) {
        let directory = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.karabulutumut.tabrilo", isDirectory: true)
        file = directory.appendingPathComponent("preferences.json")
        if root == nil {
            let old = Bundle.main.bundleIdentifier == "com.karabulutumut.tabrilo.core"
                ? defaults.persistentDomain(forName: "com.karabulutumut.tabrilo")?["wheelBindings"] as? [String] : nil
            if let keys = defaults.stringArray(forKey: "wheelBindings") ?? old, Self.validKeys(keys) { value.modeKeys = keys }
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 1_048_576 else { throw FileProblem("Preferences exceed the size limit.") }
            let data = try Data(contentsOf: file)
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = fields["version"] as? Int else { throw FileProblem("Invalid preferences.") }
            guard [1, 2, 3].contains(version) else {
                writable = false
                recoveryMessage = "These preferences belong to another version. Their file is preserved."
                return
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            value.appearance = ["Dark", "Light"].first { $0 == fields["appearance"] as? String } ?? "System"
            value.keepHistory = fields["keepHistory"] as? Bool ?? true
            value.useTray = fields["useTray"] as? Bool ?? true
            value.checkUpdatesOnStartup = fields["checkUpdatesOnStartup"] as? Bool ?? false
            value.showWebP = fields["showWebP"] as? Bool ?? false
            if let quality = fields["jpegQuality"] as? Int, Self.jpegQualities.contains(quality) { value.jpegQuality = quality }
            if let keys = fields["modeKeys"] as? [String], Self.validKeys(keys) { value.modeKeys = keys }
            if version == 3 {
                value.shortcuts = fields["shortcuts"] as? [String: String] ?? [:]
            } else if let key = fields["wheelKey"] as? String, ["Space", "W", "J", "K"].contains(key) {
                value.shortcuts["wheel"] = "Primary+Shift+" + key
            }
            if version >= 2, let path = fields["exportDirectory"] as? String, path.hasPrefix("/") {
                value.exportDirectory = path
            }
            if value.keepHistory, let rows = fields["recent"] as? [[String: Any]] {
                value.recent = rows.prefix(50).compactMap {
                    guard let bytes = try? JSONSerialization.data(withJSONObject: $0),
                          let row = try? decoder.decode(RecentOutput.self, from: bytes), row.path.hasPrefix("/") else { return nil }
                    return row
                }
            }
        } catch {
            let recovery = directory.appendingPathComponent("preferences-\(UUID().uuidString).recovery")
            do {
                try FileManager.default.moveItem(at: file, to: recovery)
                recoveryMessage = "Settings were reset. The previous file is preserved at \(recovery.path)."
            } catch {
                writable = false
                recoveryMessage = "Settings could not be recovered. The existing file is preserved."
            }
        }
    }

    static let jpegQualities = [70, 80, 88, 95]
    static func validKeys(_ keys: [String]) -> Bool {
        keys.count == 3 && Set(keys) == Set(["Shift", "Ctrl", "Alt"])
    }

    func update(_ change: (inout MacPreferences) -> Void) throws {
        guard writable else { throw FileProblem("This preferences file is read-only for this version.") }
        var next = value
        change(&next)
        next.recent = next.keepHistory ? Array(next.recent.prefix(50)) : []
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(next)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        value = next
    }

    func record(_ outputs: [URL], operation: String) throws {
        guard value.keepHistory, !outputs.isEmpty else { return }
        try update { prefs in
            let paths = Set(outputs.map(\.path))
            prefs.recent.removeAll { paths.contains($0.path) }
            prefs.recent.insert(contentsOf: outputs.prefix(50).map {
                RecentOutput(operation: operation, path: $0.path, created: Date())
            }, at: 0)
        }
    }
}
