import AppKit
import ApplicationServices

// Observe a real packaged conversion from a separate Accessibility client on the desktop.
guard CommandLine.arguments.count == 3, AXIsProcessTrusted() else { exit(2) }
let app = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let evidence = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let worker = app.appendingPathComponent("Contents/Helpers/OfficeWorker.app").path
let command = worker + "/Contents/MacOS/TabriloOfficeCommand"
let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first!
let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &value)
    return value
}
func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}
func dockItems() -> [String: String] {
    var items = [String: String]()
    for row in children(dockElement).flatMap(children) {
        guard let title = attribute(row, kAXTitleAttribute) as? String else { continue }
        items[title] = (attribute(row, kAXURLAttribute) as? URL)?.path ?? ""
    }
    return items
}
func appChildren() throws -> [String] {
    let ps = Process(), data = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "comm="]
    ps.standardOutput = data
    try ps.run()
    let content = data.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    guard ps.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return String(decoding: content, as: UTF8.self).split(separator: "\n").map(String.init).filter {
        $0.trimmingCharacters(in: .whitespaces).hasPrefix(worker + "/")
    }
}
let baseline = dockItems()
guard !baseline.isEmpty, try appChildren().isEmpty else { exit(2) }
let job = Process()
job.executableURL = app.appendingPathComponent("Contents/MacOS/Tabrilo")
job.arguments = ["--office-check", FileManager.default.currentDirectoryPath + "/tests/fixtures",
                 evidence.appendingPathComponent("installed-exports").path]
var env = ProcessInfo.processInfo.environment
env.removeValue(forKey: "TABRILO_CHECK_OFFICE_ENGINE")
env["PATH"] = "/usr/bin:/bin"
job.environment = env
var samples = 0, commandSamples = 0, unexpected = Set<String>()
try job.run()
repeat {
    let items = dockItems()
    guard !items.isEmpty else { job.terminate(); exit(2) }
    for (name, path) in items {
        if path.hasPrefix(worker + "/") || path == worker ||
            (baseline[name] == nil && ["libreoffice", "officeworker", "officecommand"].contains { name.localizedCaseInsensitiveContains($0) }) {
            unexpected.insert(name)
        }
    }
    samples += 1
    if try appChildren().contains(where: { $0.trimmingCharacters(in: .whitespaces) == command }) { commandSamples += 1 }
    Thread.sleep(forTimeInterval: 0.1)
} while job.isRunning
job.waitUntilExit()
let after = try appChildren()
let record: [String: Any] = ["officeExit": Int(job.terminationStatus), "dockSamples": samples,
    "samplesWithRenderer": commandSamples, "unexpectedDockItems": unexpected.sorted(), "remainingProcesses": after]
try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
    .write(to: evidence.appendingPathComponent("process-and-dock.json"))
guard job.terminationStatus == 0, commandSamples > 0, after.isEmpty, unexpected.isEmpty else { exit(1) }
