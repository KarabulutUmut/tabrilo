import AppKit
import ApplicationServices
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Check: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}
func require(_ value: @autoclosure () throws -> Bool, _ text: String) throws {
    guard try value() else { throw Check(text) }
}
let suiteDeadline = ProcessInfo.processInfo.systemUptime + 150
func wait<T>(_ name: String, seconds: Double = 4, _ action: () -> T?) throws -> T {
    let until = min(suiteDeadline, ProcessInfo.processInfo.systemUptime + seconds)
    repeat {
        if let result = action() { return result }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
    } while ProcessInfo.processInfo.systemUptime < until
    throw Check("Timed out waiting for \(name).")
}
func ax(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
    return value
}
func elements(_ el: AXUIElement, _ name: String) -> [AXUIElement] { ax(el, name) as? [AXUIElement] ?? [] }
func visit(_ el: AXUIElement, depth: Int = 0, test: (AXUIElement) -> Bool) -> AXUIElement? {
    if test(el) { return el }
    if depth < 12 && ProcessInfo.processInfo.systemUptime < suiteDeadline {
        for child in elements(el, kAXChildrenAttribute) {
            if let found = visit(child, depth: depth + 1, test: test) { return found }
        }
    }
    return nil
}
func frame(_ element: AXUIElement) -> CGRect? {
    guard let p = ax(element, kAXPositionAttribute), let s = ax(element, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}
func taskWindow(_ app: AXUIElement, _ name: String) -> AXUIElement? {
    elements(app, kAXWindowsAttribute).first { (ax($0, kAXTitleAttribute) as? String) == name }
}
func run(_ executable: String, _ arguments: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = arguments
    try p.run()
    do {
        _ = try wait("test subprocess", seconds: 8) { p.isRunning ? nil : true }
    } catch {
        if p.isRunning { _ = kill(p.processIdentifier, SIGKILL) }
        p.waitUntilExit()
        throw error
    }
    try require(p.terminationStatus == 0, executable + " exited \(p.terminationStatus)")
}
func names(_ url: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }.sorted()
}
func sha(_ url: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined() }
func makePNG(_ url: URL) throws {
    let color = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: 100, height: 70, bitsPerComponent: 8, bytesPerRow: 400,
                        space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.7, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 70))
    let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, ctx.makeImage()!, nil)
    try require(CGImageDestinationFinalize(output), "PNG fixture")
}

struct WheelWindow {
    let number: Int
    let bounds: CGRect
}
func activeWheel(_ pid: pid_t) -> WheelWindow? {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0) as? [[String: Any]] ?? []
    let ours = rows.filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(pid) }
    let display = CGDisplayBounds(CGMainDisplayID())
    guard ours.contains(where: { entry in
        guard let value = entry[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: value as CFDictionary) else { return false }
        return frame == display && (entry[kCGWindowLayer as String] as? Int ?? 0) > 0
    }) else { return nil }
    for row in ours {
        guard let value = row[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: value as CFDictionary),
              abs(bounds.width - 328) < 2, abs(bounds.height - 328) < 2,
              let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0.5,
              let number = row[kCGWindowNumber as String] as? Int else { continue }
        return WheelWindow(number: number, bounds: bounds)
    }
    return nil
}

setvbuf(stdout, nil, _IOLBF, 0)
let fm = FileManager.default
let args = CommandLine.arguments
guard args.count == 3 else { exit(2) }
let app = URL(fileURLWithPath: args[1]), runDir = URL(fileURLWithPath: args[2], isDirectory: true)
let fixture = runDir.appendingPathComponent("Source-" + runDir.lastPathComponent, isDirectory: true)
let receiving = runDir.appendingPathComponent("Receiving-" + runDir.lastPathComponent, isDirectory: true)
let input = fixture.appendingPathComponent("sample.png"), child = fixture.appendingPathComponent("Folder sample", isDirectory: true)
let appState = runDir.appendingPathComponent("state", isDirectory: true)
var createdWindows: [AXUIElement] = []
var restoredWindows: [(AXUIElement, CGRect)] = []
let width = Int(CGDisplayBounds(CGMainDisplayID()).width), height = Int(CGDisplayBounds(CGMainDisplayID()).height)
let cgSource = CGEventSource(stateID: .hidSystemState)!
let owner = Process()
var isDown = false, modifier: CGEventFlags = [], point = CGPoint.zero
let oldPoint = CGEvent(source: nil)?.location
func mouse(_ type: CGEventType, _ at: CGPoint) {
    point = at
    let event = CGEvent(mouseEventSource: cgSource, mouseType: type, mouseCursorPosition: at, mouseButton: .left)!
    event.flags = modifier
    event.setIntegerValueField(.mouseEventClickState, value: 1)
    event.post(tap: .cghidEventTap)
    if type == .leftMouseDown { isDown = true }
    if type == .leftMouseUp { isDown = false }
}
func travel(_ destination: CGPoint, steps: Int = 10) {
    let start = point
    for n in 1...steps {
        let t = Double(n) / Double(steps)
        mouse(isDown ? .leftMouseDragged : .mouseMoved,
              CGPoint(x: start.x + t * (destination.x - start.x), y: start.y + t * (destination.y - start.y)))
        usleep(23000)
    }
}
func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, change: Bool = false) {
    let event = CGEvent(keyboardEventSource: cgSource, virtualKey: code, keyDown: down)!
    if change { event.type = .flagsChanged }
    event.flags = flags
    event.post(tap: .cghidEventTap)
}
func tapMode(_ code: CGKeyCode, flag: CGEventFlags) {
    modifier = flag
    key(code, down: true, flags: flag, change: true)
    usleep(150000)
    mouse(.leftMouseDragged, CGPoint(x: point.x + 1, y: point.y))
    usleep(75000)
    modifier = []
    key(code, down: false, flags: [], change: true)
    usleep(50000)
}
// Observe the acquired panel in WindowServer while the driver posts a genuine Finder drag.
func measureAcquisition(pid: pid_t, image: URL, posting: () -> Void) throws {
    let clock = ProcessInfo.processInfo
    let start = clock.systemUptime
    let sample = DispatchWorkItem {
        let deadline = start + 2
        while clock.systemUptime < deadline {
            if let wheel = activeWheel(pid) {
                let listed = clock.systemUptime
                do {
                    try run("/usr/sbin/screencapture", ["-x", "-o", "-l", String(wheel.number), image.path])
                    guard CGImageSourceCreateWithURL(image as CFURL, nil) != nil else { return }
                    print(String(format: "Finder key post to acquired WindowServer panel %.1f ms; captured frame available %.1f ms (includes capture I/O).",
                                 (listed - start) * 1000, (clock.systemUptime - start) * 1000))
                } catch { print("Finder frame measurement unavailable: " + error.localizedDescription) }
                return
            }
            usleep(4000)
        }
    }
    DispatchQueue.global(qos: .userInitiated).async(execute: sample)
    posting()
    sample.wait()
}
func setFrame(_ window: AXUIElement, _ rect: CGRect) throws {
    var point = rect.origin, size = rect.size
    let pos = AXValueCreate(.cgPoint, &point)!, dimensions = AXValueCreate(.cgSize, &size)!
    try require(AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos) == .success &&
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions) == .success, "Position test Finder window")
}

func finder(_ action: String) throws {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { throw Check("Finder unavailable") }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    func raise(_ folder: URL) throws -> AXUIElement {
        let window = try wait("fixture Finder window") { taskWindow(root, folder.lastPathComponent) }
        _ = app.activate(options: [.activateAllWindows])
        try require(AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success, "Raise test Finder window")
        _ = try wait("fixture Finder focus") {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  let focused = ax(root, kAXFocusedWindowAttribute),
                  ax(focused as! AXUIElement, kAXTitleAttribute) as? String == folder.lastPathComponent else { return nil as Bool? }
            return true
        }
        return window
    }
    switch action {
    case "open":
        let originals = elements(root, kAXWindowsAttribute).compactMap { el in frame(el).map { (el, $0) } }
        let division = Double(width) * 0.42
        for (folder, rect) in [(fixture, CGRect(x: 10, y: 65, width: division - 10, height: Double(height) - 140)),
                               (receiving, CGRect(x: division + 2, y: 65, width: Double(width) - division - 12, height: Double(height) - 140))] {
            try require(NSWorkspace.shared.open(folder), "Open synthetic Finder folder")
            let win = try raise(folder)
            if let old = originals.first(where: { CFEqual($0.0, win) }) { restoredWindows.append(old) }
            else { createdWindows.append(win) }
            try setFrame(win, rect)
            key(55, down: true, flags: .maskCommand, change: true)
            key(18, down: true, flags: .maskCommand); key(18, down: false, flags: .maskCommand)
            key(55, down: false, flags: [], change: true)
            usleep(250000)
        }
        try require(taskWindow(root, fixture.lastPathComponent) != nil && taskWindow(root, receiving.lastPathComponent) != nil,
                    "Open Source and Receiving in separate Finder windows to run the drag test.")
    case "select", "select-both":
        NSWorkspace.shared.activateFileViewerSelecting(action == "select" ? [input] : [input, child])
        _ = try raise(fixture)
        usleep(180000)
    case "receive": _ = try raise(receiving)
    case "close":
        for window in createdWindows {
            guard let title = ax(window, kAXTitleAttribute) as? String,
                  [fixture.lastPathComponent, receiving.lastPathComponent].contains(title),
                  let button = ax(window, kAXCloseButtonAttribute) else { continue }
            _ = AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
        for (window, rect) in restoredWindows { try? setFrame(window, rect) }
    default: throw Check("Invalid Finder setup action")
    }
}
func icon(_ finderAX: AXUIElement) throws -> CGPoint {
    let sourceWindow = try wait("fixture Finder source window") { taskWindow(finderAX, fixture.lastPathComponent) }
    let node = try wait("fixture icon") {
        visit(sourceWindow) { element in
            let title = ax(element, kAXTitleAttribute) as? String
            let desc = ax(element, kAXDescriptionAttribute) as? String
            let displayed = ax(element, kAXValueAttribute) as? String
            let url = ax(element, kAXURLAttribute) as? URL
            return (title == "sample.png" || title == "sample" || displayed == "sample.png" ||
                    desc == "sample.png" || url?.standardizedFileURL == input.standardizedFileURL) && (frame(element)?.height ?? 0) > 5
        }
    }
    let rect = frame(node)!
    return CGPoint(x: rect.midX, y: rect.minY + min(25, rect.height / 2))
}
func confirmWheelMode(_ pid: pid_t, _ mode: String) throws {
    let appAX = AXUIElementCreateApplication(pid)
    _ = try wait(mode + " accessible sector group", seconds: 1.5) {
        elements(appAX, kAXWindowsAttribute).compactMap { window in
            visit(window) { el in
                [kAXDescriptionAttribute, kAXTitleAttribute].contains { (ax(el, $0) as? String) == mode }
            }
        }.first
    }
}
func pasteReferences(_ finderAX: AXUIElement) throws {
    let paths = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
    try require(Set(paths.map { $0.standardizedFileURL.path }) == Set([input.path, child.path]), "Native clipboard must contain exactly the two test references")
    try finder("receive")
    let focused = ax(finderAX, kAXFocusedWindowAttribute)
    try require(focused != nil && (ax(focused as! AXUIElement, kAXTitleAttribute) as? String) == receiving.lastPathComponent,
                "Refusing to paste outside the disposable Finder destination")
    key(55, down: true, flags: .maskCommand, change: true)
    key(9, down: true, flags: .maskCommand)
    key(9, down: false, flags: .maskCommand)
    key(55, down: false, flags: [], change: true)
    // Finder publishes the containing folder before finishing its child copy.
    let expectedHash = try sha(input)
    _ = try wait("Finder to finish copying file and folder contents", seconds: 8) {
        guard (try? names(receiving)) == ["Folder sample", "sample.png"],
              (try? sha(receiving.appendingPathComponent("sample.png"))) == expectedHash,
              (try? Data(contentsOf: receiving.appendingPathComponent("Folder sample/note"))) == Data("shelf fixture".utf8) else {
            return nil as Bool?
        }
        return true
    }
    try require(try sha(receiving.appendingPathComponent("sample.png")) == sha(input), "Finder pasted file hash")
    try require(try Data(contentsOf: receiving.appendingPathComponent("Folder sample/note")) == Data("shelf fixture".utf8), "Finder pasted folder content")
}

func test() throws {
    _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.5)
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), let finderApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
        throw Check("Allow Accessibility for the test driver, then retry.")
    }
    let finderAX = AXUIElementCreateApplication(finderApp.processIdentifier)
    try fm.createDirectory(at: child, withIntermediateDirectories: true)
    try Data("shelf fixture".utf8).write(to: child.appendingPathComponent("note"))
    try fm.createDirectory(at: receiving, withIntermediateDirectories: false)
    try makePNG(input)
    let hash = try sha(input)
    let executable = app.appendingPathComponent("Contents/MacOS/Tabrilo")
    print("App \(app.path) executable SHA-256 \(try sha(executable))")
    print("Generated mouse/key events; Finder is the native drag source. Main display \(width) × \(height) points. Source SHA-256 \(hash).")
    owner.executableURL = executable
    owner.arguments = ["--isolated-state", appState.path]
    let running: NSRunningApplication
    if ProcessInfo.processInfo.environment["TABRILO_FINDER_LAUNCH_SERVICES"] == "1" {
        let id = try Bundle(url: app)?.bundleIdentifier ?? { throw Check("Missing bundle identity") }()
        try require(NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty, "Quit the existing instance before the Finder test")
        try run("/usr/bin/open", ["-n", app.path, "--args", "--isolated-state", appState.path])
        running = try wait("Launch Services to start the exact bundle") {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0.bundleURL?.path == app.path }
        }
    } else {
        try owner.run()
        do {
            running = try wait("AppKit process registration") { NSRunningApplication(processIdentifier: owner.processIdentifier) }
        } catch {
            if owner.isRunning { owner.terminate() }
            throw error
        }
    }
    defer { if !running.isTerminated { running.terminate() } }
    let appAX = AXUIElementCreateApplication(running.processIdentifier)
    let home = try wait("Home window", seconds: 8) {
        elements(appAX, kAXWindowsAttribute).first { (ax($0, kAXTitleAttribute) as? String)?.hasPrefix("Tabrilo") == true &&
            ax($0, kAXCloseButtonAttribute) != nil }
    }
    defer { try? finder("close") }
    try finder("open")
    defer {
        if isDown {
            key(53, down: true, flags: []); key(53, down: false, flags: [])
            usleep(200000); mouse(.leftMouseUp, point)
        }
        if let oldPoint { mouse(.mouseMoved, oldPoint) }
    }
    let destinationWindow = try wait("fixture receiving window") { taskWindow(finderAX, receiving.lastPathComponent) }
    let target = frame(destinationWindow)!
    let normalAnchor = CGPoint(x: target.midX - 30, y: target.midY)
    var anchor = normalAnchor
    let outside = CGPoint(x: target.maxX - 55, y: target.midY + 115)
    func start(_ both: Bool = false) throws {
        try require(ProcessInfo.processInfo.systemUptime < suiteDeadline, "Finder suite exceeded its 150-second limit.")
        try finder(both ? "select-both" : "select")
        try require(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder", "Finder must own the foreground")
        let beforeDrag = NSPasteboard(name: .drag).changeCount
        let at = try icon(finderAX)
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        guard AXUIElementCopyElementAtPosition(system, Float(at.x), Float(at.y), &hit) == .success,
              let hit, let containing = ax(hit, kAXWindowAttribute),
              ax(containing as! AXUIElement, kAXTitleAttribute) as? String == fixture.lastPathComponent else {
            throw Check("Fixture icon is obscured. Leave the synthetic Source and Receiving windows in front.")
        }
        mouse(.mouseMoved, at); usleep(80000); mouse(.leftMouseDown, at); usleep(120000)
        travel(CGPoint(x: at.x + 26, y: at.y + 6), steps: 6)
        usleep(180000)
        travel(anchor, steps: 15)
        let drag = NSPasteboard(name: .drag)
        try require(drag.changeCount != beforeDrag && drag.types?.contains(.fileURL) == true,
                    "Finder did not start a fresh native file drag at the fixture icon (\(Int(at.x)), \(Int(at.y))).")
        let selection = drag.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        try require(Set(selection.map { $0.standardizedFileURL.path }) == Set((both ? [input, child] : [input]).map(\.path)),
                    "Finder drag must carry exactly the owned fixture selection.")
    }
    // First prove this exact receiver accepts a Finder drop when no wheel acquired it.
    try start()
    mouse(.leftMouseUp, anchor)
    _ = try wait("ordinary Finder drop") { fm.fileExists(atPath: receiving.appendingPathComponent("sample.png").path) ? true : nil }
    try require(try sha(receiving.appendingPathComponent("sample.png")) == hash, "Ordinary Finder file hash")
    if fm.fileExists(atPath: input.path) { try fm.removeItem(at: receiving.appendingPathComponent("sample.png")) }
    else { try fm.moveItem(at: receiving.appendingPathComponent("sample.png"), to: input) }
    usleep(350000)
    print("Ordinary Finder drop reached Receiving.")
    let phase = ProcessInfo.processInfo.environment["TABRILO_FINDER_PHASE"] ?? "full"
    try require(["full", "background", "actions"].contains(phase), "Unknown Finder test phase")
    for background in phase == "actions" ? [] : phase == "background" ? [true] : [false, true] {
        if background {
            guard let close = ax(home, kAXCloseButtonAttribute) else { throw Check("Missing Home close button") }
            try require(AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) == .success, "Home close")
            usleep(250000)
            try require(!running.isTerminated, "Background mode must keep Tabrilo available")
        }
        for scenario in ["outside", "center", "gap", "escape", "edge", "return"] {
            anchor = scenario == "edge" ? CGPoint(x: target.maxX - 12, y: target.midY) : normalAnchor
            print("Starting \(background ? "background" : "Home") \(scenario).")
            try start()
            if !background, scenario == "outside", CGPreflightScreenCaptureAccess() {
                try measureAcquisition(pid: running.processIdentifier, image: runDir.appendingPathComponent("first-acquired-frame.png")) {
                    tapMode(56, flag: .maskShift)
                }
            } else { tapMode(56, flag: .maskShift) }
            for step in 1...4 {
                mouse(.leftMouseDragged, CGPoint(x: anchor.x + Double(step), y: anchor.y))
                usleep(50000)
            }
            let window = try wait("acquired Finder wheel") { activeWheel(running.processIdentifier) }
            let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
            if !background, scenario == "outside", CGPreflightScreenCaptureAccess() {
                try MainActor.assumeIsolated {
                    let box = window.bounds.insetBy(dx: -35, dy: -35)
                    let fixture = NSPanel(contentRect: NSRect(x: box.minX, y: CGFloat(height) - box.maxY,
                        width: box.width, height: box.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                    let backdrop = ReviewBackground(frame: NSRect(origin: .zero, size: box.size))
                    fixture.contentView = backdrop
                    fixture.ignoresMouseEvents = true
                    fixture.hasShadow = false
                    fixture.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue - 2)
                    fixture.orderFrontRegardless()
                    defer { fixture.orderOut(nil) }
                    for sample in ["light", "dark", "detailed"] {
                        backdrop.sample = sample
                        fixture.displayIfNeeded()
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                        try require(activeWheel(running.processIdentifier)?.number == window.number, "Lost held Finder wheel")
                        try run("/usr/sbin/screencapture", ["-x", "-R\(Int(box.minX)),\(Int(box.minY)),\(Int(box.width)),\(Int(box.height))",
                            runDir.appendingPathComponent("held-" + sample + ".png").path])
                    }
                    let group = visit(appAX) { (ax($0, kAXHelpAttribute) as? String)?.hasPrefix("Wheel material:") == true }
                    print(group.flatMap { ax($0, kAXHelpAttribute) as? String } ?? "Wheel material unavailable in this build")
                    let system = NSWorkspace.shared
                    print("Held wheel PID \(running.processIdentifier), Reduce Transparency \(system.accessibilityDisplayShouldReduceTransparency), Increase Contrast \(system.accessibilityDisplayShouldIncreaseContrast)")
                }
            }
            if scenario == "outside" {
                try confirmWheelMode(running.processIdentifier, "Convert")
                tapMode(59, flag: .maskControl); try confirmWheelMode(running.processIdentifier, "Tools")
                tapMode(58, flag: .maskAlternate); try confirmWheelMode(running.processIdentifier, "Actions")
                tapMode(56, flag: .maskShift); try confirmWheelMode(running.processIdentifier, "Convert")
                try require(activeWheel(running.processIdentifier)?.bounds == window.bounds, "Wheel moved during mode switch")
                if !background && CGPreflightScreenCaptureAccess() {
                    try run("/usr/sbin/screencapture", ["-x", "-o", "-l", String(window.number), runDir.appendingPathComponent("finder-wheel.png").path])
                }
            }
            let valid = CGPoint(x: center.x, y: center.y - 105)
            let release: CGPoint
            switch scenario {
            case "outside": release = outside
            case "center": release = center
            case "edge":
                try require(CGDisplayBounds(CGMainDisplayID()).contains(window.bounds) &&
                            window.bounds.maxX >= Double(width) - 10 && anchor.x - center.x > 100,
                            "Native edge invocation must clamp the wheel on the attached display")
                release = center
            case "gap": release = CGPoint(x: center.x + 110, y: center.y)
            case "escape":
                travel(valid)
                key(53, down: true, flags: []); usleep(60000); key(53, down: false, flags: [])
                travel(outside)
                release = outside
            default:
                travel(outside); usleep(100000); release = valid
            }
            travel(release); usleep(130000); mouse(.leftMouseUp, release)
            _ = try wait("wheel dismissal") { activeWheel(running.processIdentifier) == nil ? true : nil }
            usleep(350000)
            if scenario == "return" {
                _ = try wait("one adjacent JPG") { (try? names(fixture).filter { $0.hasSuffix(".jpg") }.count) == 1 ? true : nil }
                let jpg = try names(fixture).first { $0.hasSuffix(".jpg") }!
                let file = fixture.appendingPathComponent(jpg)
                guard let image = CGImageSourceCreateWithURL(file as CFURL, nil), let decoded = CGImageSourceCreateImageAtIndex(image, 0, nil),
                      CGImageSourceGetType(image) as String? == UTType.jpeg.identifier, decoded.width == 100, decoded.height == 70 else {
                    throw Check("Invalid adjacent JPEG")
                }
                try fm.moveItem(at: file, to: runDir.appendingPathComponent(background ? "background.jpg" : "home.jpg"))
            }
            try require(try sha(input) == hash && names(receiving).isEmpty && names(fixture) == ["Folder sample", "sample.png"],
                        "Unexpected Finder publish, source modification or underlying transfer in " + scenario)
            let receivedNames = try fm.contentsOfDirectory(atPath: receiving.path).sorted()
            print("\(background ? "Background" : "Home") \(scenario): source hash \(hash); exact Receiving entries \(receivedNames).")
        }
    }
    // A real table-row drag must carry the file reference to the Finder destination.
    try start()
    tapMode(58, flag: .maskAlternate)
    mouse(.leftMouseDragged, CGPoint(x: anchor.x + 3, y: anchor.y))
    let floatWheel = try wait("Float action wheel") { activeWheel(running.processIdentifier) }
    try confirmWheelMode(running.processIdentifier, "Actions")
    let floatSlot = CGPoint(x: floatWheel.bounds.midX + 94, y: floatWheel.bounds.midY - 54)
    travel(floatSlot); usleep(100000); mouse(.leftMouseUp, floatSlot)
    let shelf = try wait("Float shelf") { taskWindow(appAX, "Float") }
    let shelfRow = try wait("Float's source row") {
        visit(shelf) { element in
            (ax(element, kAXRoleAttribute) as? String) == kAXRowRole && (frame(element)?.height ?? 0) > 0
        }
    }
    let row = frame(shelfRow)!
    let rowPoint = CGPoint(x: row.minX + min(45, row.width / 2), y: row.midY)
    mouse(.mouseMoved, rowPoint); usleep(90000); mouse(.leftMouseDown, rowPoint); usleep(100000)
    travel(CGPoint(x: rowPoint.x + 25, y: rowPoint.y), steps: 8)
    travel(anchor, steps: 18); usleep(100000); mouse(.leftMouseUp, anchor)
    let shelfCopy = receiving.appendingPathComponent("sample.png")
    _ = try wait("Float file pasted into Finder") { fm.fileExists(atPath: shelfCopy.path) ? true : nil }
    try require(try sha(shelfCopy) == hash && sha(input) == hash, "Float drag preserved source and copied bytes")
    try fm.moveItem(at: shelfCopy, to: runDir.appendingPathComponent("float-copy.png"))
    if let close = ax(shelf, kAXCloseButtonAttribute) {
        _ = AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
    }
    print("Float's native row drag copied one file into Receiving. Both SHA-256 hashes matched.")

    guard ProcessInfo.processInfo.environment["TABRILO_TEST_CLIPBOARD"] == "1" else {
        print("Clipboard test skipped. Pass --replace-test-clipboard to include Finder paste.")
        return
    }
    // Explicit opt-in replaces the general clipboard with these disposable references.
    let clipboardGeneration = NSPasteboard.general.changeCount
    try start(true)
    tapMode(58, flag: .maskAlternate)
    mouse(.leftMouseDragged, CGPoint(x: anchor.x + 3, y: anchor.y))
    let actions = try wait("Actions wheel") { activeWheel(running.processIdentifier) }
    try confirmWheelMode(running.processIdentifier, "Actions")
    let copy = CGPoint(x: actions.bounds.midX + 94, y: actions.bounds.midY + 54)
    travel(copy); mouse(.leftMouseUp, copy); usleep(250000)
    try require(NSPasteboard.general.changeCount != clipboardGeneration, "Copy did not publish new fixture references")
    try pasteReferences(finderAX)
    print("Finder pasted the exact file and folder references. File hash and folder contents matched.")
}
do { try test() } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
