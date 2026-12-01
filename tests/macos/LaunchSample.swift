import AppKit
import ApplicationServices

// Measure the accepted and candidate binaries identically, using disposable state.
guard CommandLine.arguments.count == 3, AXIsProcessTrusted(),
      let session = CGSessionCopyCurrentDictionary() as? [String: Any],
      session["CGSSessionScreenIsLocked"] as? Bool != true else { exit(2) }
let task = Process()
task.executableURL = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/MacOS/Tabrilo")
task.arguments = ["--isolated-state", CommandLine.arguments[2]]
let start = ProcessInfo.processInfo.systemUptime
try task.run()
defer {
    if let app = NSRunningApplication(processIdentifier: task.processIdentifier) { app.terminate() }
}
let windowOwner = AXUIElementCreateApplication(task.processIdentifier)
var ready = false
while task.isRunning && ProcessInfo.processInfo.systemUptime - start < 15 {
    var windows: CFTypeRef?
    if AXUIElementCopyAttributeValue(windowOwner, kAXWindowsAttribute as CFString, &windows) == .success,
       let elements = windows as? [AXUIElement], elements.contains(where: { window in
           var role: CFTypeRef?, title: CFTypeRef?, close: CFTypeRef?
           return AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .success &&
               role as? String == kAXWindowRole &&
               AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success &&
               (title as? String)?.hasPrefix("Tabrilo") == true &&
               AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &close) == .success
       }) { ready = true; break }
    Thread.sleep(forTimeInterval: 0.01)
}
guard ready else { task.terminate(); throw CocoaError(.featureUnsupported) }
let elapsed = ProcessInfo.processInfo.systemUptime - start
Thread.sleep(forTimeInterval: 1)
let ps = Process(), pipe = Pipe()
ps.executableURL = URL(fileURLWithPath: "/bin/ps")
ps.arguments = ["-p", String(task.processIdentifier), "-o", "rss="]
ps.standardOutput = pipe
try ps.run()
ps.waitUntilExit()
let rss = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
print("homeWindowSeconds=\(elapsed) idleRSSKiB=\(rss.trimmingCharacters(in: .whitespacesAndNewlines))")
