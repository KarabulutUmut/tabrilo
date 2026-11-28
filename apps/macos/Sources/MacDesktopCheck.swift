import AppKit
import CryptoKit

/// Visible AppKit control checks. External Finder drags and other applications run separately.
@MainActor
enum MacDesktopCheck {
    private static func require(_ truth: Bool, _ message: String) throws {
        if !truth { throw FileProblem(message) }
    }

    private static func capture(_ window: NSWindow, _ url: URL) throws {
        guard window.isVisible, window.windowNumber > 0, !FileManager.default.fileExists(atPath: url.path) else {
            throw FileProblem("Expected a visible test window and a fresh capture path.")
        }
        window.displayIfNeeded()
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0, NSImage(contentsOf: url) != nil else {
            throw FileProblem("Cannot capture the test window. Allow Screen Recording for the desktop driver.")
        }
    }

    private static func sendKey(_ code: UInt16, to view: NSView) {
        guard let window = view.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        window.sendEvent(event)
    }

    static func run(app: AppDelegate, home: WorkspaceWindow, wheel: DragWheel, fixture: URL, evidence: URL) async {
        do {
            // Only generated test inputs are presented to the visible windows or saved in captures.
            let fm = FileManager.default
            try fm.createDirectory(at: evidence, withIntermediateDirectories: true)
            let dir = evidence.appendingPathComponent("inputs", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let file = dir.appendingPathComponent("Navigation.pdf")
            try fm.copyItem(at: fixture, to: file)
            let digest = SHA256.hash(data: try Data(contentsOf: file))
            let before = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(nanoseconds: 250_000_000)
            app.route("select", urls: [file])
            try require(home.panel.isVisible && home.inputs == [file], "Home selection was lost.")
            try capture(home.panel, evidence.appendingPathComponent("home.png"))
            app.route("wheel", urls: home.inputs)
            try require(wheel.panel.isVisible && wheel.ring.labels.contains("PNG"), "Keyboard wheel did not present PDF targets.")
            let frame = wheel.panel.frame
            try require(NSScreen.screens.contains { $0.visibleFrame.contains(frame) }, "Wheel is outside the available screen.")
            try capture(wheel.panel, evidence.appendingPathComponent("keyboard-wheel.png"))
            sendKey(124, to: wheel.ring)
            try require(wheel.ring.highlight != nil, "Keyboard focus is missing.")
            sendKey(53, to: wheel.ring)
            try require(!wheel.panel.isVisible, "Escape failed to close keyboard wheel.")
            let invalid = dir.appendingPathComponent("Damaged.pdf")
            try Data("Test fixture".utf8).write(to: invalid, options: .withoutOverwriting)
            app.route("convert.png", urls: [file, invalid])
            let deadline = Date().addingTimeInterval(60)
            var latencies: [Double] = []
            while home.jobs.isBusy && Date() < deadline {
                let start = ProcessInfo.processInfo.systemUptime
                app.route("wheel", urls: [file])
                try require(wheel.panel.isVisible, "Keyboard wheel unavailable during work.")
                latencies.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                sendKey(53, to: wheel.ring)
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            guard let result = home.jobs.completed.first else { throw FileProblem("No native job result.") }
            try require(result.outputs.count == 1 && result.items.count == 2 && result.items.last?.state == .failed, "Mixed batch results were lost.")
            try require(home.state.value.recent.map(\.path) == result.outputs.map(\.path), "History does not match publication.")
            let pages = try fm.contentsOfDirectory(at: result.outputs[0], includingPropertiesForKeys: nil)
            try require(pages.count == 3, "Missing PDF page image.")
            try require(SHA256.hash(data: try Data(contentsOf: file)) == digest, "Source content changed.")
            for page in [WorkspaceWindow.Page.jobs, .recent, .settings] {
                home.show(page)
                try await Task.sleep(nanoseconds: 75_000_000)
                try capture(home.panel, evidence.appendingPathComponent(["home","recent","jobs","settings"][page.rawValue] + ".png"))
            }
            home.panel.performClose(nil)
            try require(!home.panel.isVisible, "Closing Home failed.")
            app.route("wheel", urls: [file])
            try require(wheel.panel.isVisible, "Closing Home stopped keyboard invocation.")
            sendKey(53, to: wheel.ring)
            let report: [String: Any] = [
                "sourceRevision": Bundle.main.object(forInfoDictionaryKey: "TabriloSourceRevision") ?? "development",
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "sourceSHA256": digest.map { String(format: "%02x", $0) }.joined(),
                "screens": NSScreen.screens.map { ["frame": NSStringFromRect($0.frame), "scale": String(Double($0.backingScaleFactor))] },
                "partialBatch": result.summary, "renderedPages": pages.count, "output": result.outputs[0].path,
                "wheelOpenMillisecondsDuringJob": latencies, "elapsedSeconds": ProcessInfo.processInfo.systemUptime - before
            ]
            let bytes = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try bytes.write(to: evidence.appendingPathComponent("desktop.json"), options: .withoutOverwriting)
            print("Visible AppKit desktop checks passed. \(evidence.path)")
            NSApp.terminate(nil)
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
