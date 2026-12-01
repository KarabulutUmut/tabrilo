import AppKit
import ApplicationServices
import Darwin

struct CheckError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}
func waitFor<T>(_ description: String, seconds: TimeInterval = 10, _ test: () -> T?) throws -> T {
    let deadline = Date().addingTimeInterval(seconds)
    repeat {
        if let value = test() { return value }
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    } while Date() < deadline
    throw CheckError("Timed out waiting for " + description)
}
func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}
func match(_ root: AXUIElement, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
    var queue = [root], index = 0
    while index < min(queue.count, 1200) {
        let item = queue[index]
        if test(item) { return item }
        queue += attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        index += 1
    }
    return nil
}
func name(_ element: AXUIElement) -> String {
    for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
        if let value = attribute(element, key) as? String, !value.isEmpty { return value }
    }
    return ""
}
func press(_ element: AXUIElement) throws {
    let description = name(element)
    let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
    guard result == .success else { throw CheckError("Press failed for " + description + " (AX error " + String(result.rawValue) + ").") }
}
func captureOutput(_ path: String, _ arguments: [String]) throws -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}
func terminalChildren() throws -> Set<Int32> {
    guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first?.processIdentifier else { return [] }
    let rows = try captureOutput("/bin/ps", ["-axo", "pid=,ppid="]).split(separator: "\n").map {
        $0.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }
    var children: Set<Int32> = [pid], prior = 0
    while prior != children.count {
        prior = children.count
        for row in rows where row.count == 2 && children.contains(row[1]) { children.insert(row[0]) }
    }
    return children.subtracting([pid])
}

do {
    guard (3...4).contains(CommandLine.arguments.count), AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
        throw CheckError("Run on an interactive Mac with Accessibility and event-posting permission.")
    }
    let fm = FileManager.default
    let bundle = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let evidence = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let dir = evidence.appendingPathComponent("Terminal Ω \(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    let inputs = ["école 日本.txt", "Report (2).txt"].map { dir.appendingPathComponent($0) }
    for url in inputs { try Data("Tabrilo fixture".utf8).write(to: url, options: .withoutOverwriting) }
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.arguments = ["--isolated-state", evidence.appendingPathComponent("state").path]
    var launched: NSRunningApplication?, launchError: Error?
    let launchStart = ProcessInfo.processInfo.systemUptime
    NSWorkspace.shared.open(inputs, withApplicationAt: bundle, configuration: config) { app, error in
        launched = app; launchError = error
    }
    let running = try waitFor("fixture application launch") { launched }
    if let launchError { throw launchError }
    defer { running.terminate() }
    let app = AXUIElementCreateApplication(running.processIdentifier)
    @discardableResult
    func route(_ title: String) throws -> AXError {
        let picker = try waitFor("enabled operation selector") {
            match(app) { name($0) == "Operation" && attribute($0, kAXRoleAttribute) as? String == kAXPopUpButtonRole &&
                         attribute($0, kAXEnabledAttribute) as? Bool == true }
        }
        try press(picker)
        let entry = try waitFor("menu action " + title) {
            match(app) { name($0) == title && attribute($0,kAXRoleAttribute) as? String == kAXMenuItemRole }
        }
        try press(entry)
        _ = try waitFor("selected " + title) { attribute(picker, kAXValueAttribute) as? String == title ? true : nil }
        let run = try waitFor("Run button") { match(app) { name($0) == "Run" && attribute($0,kAXRoleAttribute) as? String == kAXButtonRole } }
        guard attribute(run,kAXEnabledAttribute) as? Bool == true else { throw CheckError("Run is disabled for " + title) }
        let generation = NSPasteboard.general.changeCount
        let result = AXUIElementPerformAction(run, kAXPressAction as CFString)
        if title == "Copy Path", result == .success || result == .failure {
            // AppKit sometimes reports AXError.failure after completing the press. Never
            // retry this side effect. Require a new pasteboard generation and exact payload.
            _ = try waitFor("Copy Path clipboard publication after AXPress " + String(result.rawValue)) {
                NSPasteboard.general.changeCount != generation ? true : nil
            }
            guard NSPasteboard.general.string(forType: .string) == inputs.map(\.path).joined(separator: "\n") else {
                throw CheckError("External Unicode path comparison failed.")
            }
        } else if result != .success {
            throw CheckError("Run failed for " + title + " (AX error " + String(result.rawValue) + ").")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        return result
    }
    if CommandLine.arguments.last == "--measure-launch" {
        _ = try waitFor("usable Home command") { match(app) { name($0) == "Open wheel" && attribute($0, kAXRoleAttribute) as? String == kAXButtonRole } }
        let milliseconds = (ProcessInfo.processInfo.systemUptime - launchStart) * 1000
        let rss = try captureOutput("/bin/ps", ["-o", "rss=", "-p", String(running.processIdentifier)]).trimmingCharacters(in: .whitespacesAndNewlines)
        let report: [String:Any] = ["startupToHomeMilliseconds": milliseconds, "residentKiB": Int(rss) ?? 0,
            "source": Bundle(url: bundle)?.object(forInfoDictionaryKey: "TabriloSourceRevision") ?? "development"]
        running.terminate()
        _ = try waitFor("test process to quit") { running.isTerminated ? true : nil }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: evidence.appendingPathComponent("launch.json"), options: .withoutOverwriting)
    } else if CommandLine.arguments.last == "--voiceover" {
        func chord(_ code: CGKeyCode, flags: CGEventFlags) {
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                if let event = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) {
                    event.flags = flags
                    event.post(tap: .cghidEventTap)
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let ws = NSWorkspace.shared
        let initiallyOn = ws.isVoiceOverEnabled
        defer {
            if !initiallyOn {
                for reader in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.VoiceOver") { reader.terminate() }
            }
        }
        if !initiallyOn {
            let vo = URL(fileURLWithPath: "/System/Library/CoreServices/VoiceOver.app")
            _ = try captureOutput("/usr/bin/open", [vo.path])
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        // The first-use welcome panel belongs to VoiceOver. Choose Continue only in that window.
        for process in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.VoiceOver") {
            let vo = AXUIElementCreateApplication(process.processIdentifier)
            if let welcome = (attribute(vo, kAXWindowsAttribute) as? [AXUIElement])?.first(where: { name($0).contains("Welcome") }),
               let use = match(welcome, { name($0) == "Use VoiceOver" || name($0) == "Continue" }) { try press(use) }
        }
        _ = try waitFor("VoiceOver activation", seconds: 8) { ws.isVoiceOverEnabled ? true : nil }
        running.activate(options: [])
        let wheel = try waitFor("keyboard-wheel button") {
            match(app) { name($0) == "Open wheel" && attribute($0,kAXRoleAttribute) as? String == kAXButtonRole }
        }
        guard AXUIElementSetAttributeValue(wheel, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw CheckError("Cannot focus the wheel button for the VoiceOver test.")
        }
        let voKeys: CGEventFlags = [.maskControl, .maskAlternate]
        chord(118, flags: voKeys) // VO-F4 synchronizes the VoiceOver cursor with keyboard focus.
        chord(49, flags: voKeys)  // VO-Space performs VoiceOver's current action.
        _ = try waitFor("wheel shown by VoiceOver") { match(app) { name($0) == "Convert" && attribute($0,kAXRoleAttribute) as? String == kAXGroupRole } }
        let facts: [String: Any] = ["initiallyEnabled": initiallyOn, "nativeVoiceOverEnabled": ws.isVoiceOverEnabled,
            "action": "VoiceOver focused and activated Open wheel", "source": Bundle(url: bundle)?.object(forInfoDictionaryKey:"TabriloSourceRevision") ?? "development"]
        try JSONSerialization.data(withJSONObject: facts, options: [.prettyPrinted,.sortedKeys]).write(to: evidence.appendingPathComponent("voiceover.json"), options: .withoutOverwriting)
        print("VoiceOver activated the native wheel.")
    } else {
        let copyPress = try route("Copy Path")
        print("Copy Path published both Unicode paths in order. AXPress returned " + String(copyPress.rawValue) + ".")
        try route("Share")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        running.activate(options: [])
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(running.processIdentifier)
        }
        _ = try waitFor("native share cancellation") { match(app) { element in
            [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].contains {
                (attribute(element, $0) as? String)?.contains("Sharing cancelled") == true
            }
        } }
        print("Native sharing picker reported cancellation.")
        let existing = try terminalChildren()
        try route("Terminal")
        let cwdMatched: Bool = try waitFor("new Terminal shell in fixture directory", seconds: 15) {
            guard let now = try? terminalChildren() else { return nil }
            for pid in now.subtracting(existing) {
                let result = try? captureOutput("/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"])
                if result?.split(separator: "\n").contains(Substring("n" + dir.path)) == true { return true }
            }
            return nil
        }
        guard cwdMatched else { throw CheckError("Unexpected Terminal working directory.") }
        print("Terminal shell cwd matched the selected files’ parent.")
        if let terminal = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first {
            let ui = AXUIElementCreateApplication(terminal.processIdentifier)
            let windows = attribute(ui, kAXWindowsAttribute) as? [AXUIElement] ?? []
            if let owned = windows.first(where: { name($0).contains(dir.lastPathComponent) }),
               let close = attribute(owned, kAXCloseButtonAttribute) {
                try press(close as! AXUIElement)
            }
        }
        let report = ["source": Bundle(url: bundle)?.object(forInfoDictionaryKey: "TabriloSourceRevision") as? String ?? "development",
                      "copyPath": "Unicode and ordering matched after pasteboard generation changed", "copyPathAXPress": String(copyPress.rawValue),
                      "share": "cancelled", "terminal": "shell cwd matched"]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent("actions.json"), options: .withoutOverwriting)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
