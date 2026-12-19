import AppKit
import CryptoKit

/// Visible AppKit control checks. External Finder drags and other applications run separately.
@MainActor
enum MacDesktopCheck {
    private static func require(_ truth: Bool, _ message: String) throws {
        if !truth { throw FileProblem(message) }
    }

    // Hosted checks can inspect our own AppKit views without requesting Screen Recording.
    // The full desktop driver still captures WindowServer composition on a physical Mac.
    static var hosted: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GITHUB_ACTIONS"] == "true" && env["RUNNER_ENVIRONMENT"] == "github-hosted"
    }

    static func capture(_ window: NSWindow, _ url: URL) throws {
        guard window.isVisible, window.windowNumber > 0, !FileManager.default.fileExists(atPath: url.path) else {
            throw FileProblem("Expected a visible test window and a fresh capture path.")
        }
        window.displayIfNeeded()
        print("Capturing \(url.lastPathComponent) using \(hosted ? "AppKit" : "WindowServer")")
        if hosted {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw FileProblem("Cannot allocate the visible test view's bitmap.")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]), NSImage(data: data) != nil else {
                throw FileProblem("Cannot render the visible test view.")
            }
            try data.write(to: url, options: .withoutOverwriting)
            return
        }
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

    private static func verifyRecovery(in evidence: URL) throws {
        let folder = evidence.appendingPathComponent("state-test", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let path = folder.appendingPathComponent("preferences.json")
        let broken = Data("interrupted".utf8)
        try broken.write(to: path, options: .withoutOverwriting)
        let state = MacState(root: folder)
        let recovery = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try require(state.recoveryMessage != nil && recovery.count == 1, "Damaged preferences were not preserved.")
        try require(try Data(contentsOf: recovery[0]) == broken, "Recovery copy changed.")
        let paths = (1...52).map { folder.appendingPathComponent("Result-\($0)") }
        try state.record(paths, operation: "Test")
        try require(MacState(root: folder).value.recent.count == 50, "History exceeded its limit.")
        try state.update { $0.keepHistory = false }
        try require(MacState(root: folder).value.recent.isEmpty, "Disabled history still persisted references.")
        let legacy = Data(#"{"version":1,"appearance":"Light","modeKeys":["Alt","Ctrl","Shift"],"exportDirectory":"/unexpected"}"#.utf8)
        try legacy.write(to: path, options: .atomic)
        let migrated = MacState(root: folder)
        try require(migrated.value.modeKeys == ["Alt","Ctrl","Shift"] && migrated.value.exportDirectory == nil, "Version-one migration failed.")
    }

    private static func memory() -> UInt64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { address in
            address.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.resident_size : 0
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
            try verifyRecovery(in: evidence)
            print("Isolated profile recovery passed.")
            let initialMemory = memory()
            let digest = SHA256.hash(data: try Data(contentsOf: file))
            let before = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(nanoseconds: 250_000_000)
            try capture(home.panel, evidence.appendingPathComponent("home-empty.png"))
            app.route("select", urls: [file])
            try require(home.panel.isVisible && home.inputs == [file], "Home selection was lost.")
            try capture(home.panel, evidence.appendingPathComponent("home.png"))
            try MacShortcutCheck.run(home: home, wheel: wheel, evidence: evidence)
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
            var capturedFrameMS: Double?
            while home.jobs.isBusy && Date() < deadline {
                let start = ProcessInfo.processInfo.systemUptime
                app.route("wheel", urls: [file])
                try require(wheel.panel.isVisible, "Keyboard wheel unavailable during work.")
                latencies.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                if capturedFrameMS == nil {
                    try capture(wheel.panel, evidence.appendingPathComponent("wheel-during-batch.png"))
                    capturedFrameMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
                }
                sendKey(53, to: wheel.ring)
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            if let feedback = NSApp.windows.first(where: { $0 is NSPanel && $0.title == "Tabrilo" && $0.isVisible }) {
                try capture(feedback, evidence.appendingPathComponent("feedback.png"))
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
            @MainActor func findPopup(_ label: String, in view: NSView) -> NSPopUpButton? {
                if let popup = view as? NSPopUpButton, popup.accessibilityLabel() == label { return popup }
                return view.subviews.lazy.compactMap { findPopup(label, in: $0) }.first
            }
            guard let host = home.panel.contentView, let quality = findPopup("Lossy JPEG quality", in: host) else { throw FileProblem("Missing JPEG quality control.") }
            quality.selectItem(withTitle: "70")
            _ = quality.sendAction(quality.action, to: quality.target)
            try require(home.state.value.jpegQuality == 70, "JPEG quality preference did not apply.")
            for appearance in ["Light", "Dark", "System"] {
                guard let popup = findPopup("Appearance", in: host) else { throw FileProblem("Missing appearance control.") }
                popup.selectItem(withTitle: appearance)
                _ = popup.sendAction(popup.action, to: popup.target)
                try require(home.state.value.appearance == appearance, "Theme preference did not apply.")
                try await Task.sleep(nanoseconds: 100_000_000)
                if appearance != "System" { try capture(home.panel, evidence.appendingPathComponent("settings-" + appearance + ".png")) }
            }
            func allViews(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(allViews) }
            for (i, section) in ["general", "shortcuts", "integration"].enumerated() {
                guard let nav = allViews(host).compactMap({ $0 as? NSSegmentedControl }).first(where: {
                    $0.accessibilityLabel() == "Settings category"
                }) else { throw FileProblem("Missing Settings category.") }
                nav.selectedSegment = i
                _ = nav.sendAction(nav.action, to: nav.target)
                try await Task.sleep(nanoseconds: 80_000_000)
                try capture(home.panel, evidence.appendingPathComponent("settings-" + section + ".png"))
            }
            try await WheelReviewCheck.run(app: app, wheel: wheel, file: pages[0], evidence: evidence)
            app.route("action.float", urls: [file])
            if let shelf = NSApp.windows.first(where: { $0.title == "Float" && $0.isVisible }) {
                try capture(shelf, evidence.appendingPathComponent("float.png"))
                shelf.performClose(nil)
            }
            home.show(.settings)
            let previousSize = home.panel.frame
            home.panel.setContentSize(NSSize(width: 550, height: 400))
            try capture(home.panel, evidence.appendingPathComponent("settings-narrow.png"))
            // Exercise larger native control metrics in this isolated window without changing the owner’s OS settings.
            for control in allViews(host).compactMap({ $0 as? NSControl }) {
                if let font = control.font { control.font = NSFontManager.shared.convert(font, toSize: font.pointSize * 1.25) }
            }
            host.layoutSubtreeIfNeeded()
            try capture(home.panel, evidence.appendingPathComponent("settings-larger-text-override.png"))
            home.panel.setFrame(previousSize, display: true)
            home.refresh()
            let engineDeadline = Date().addingTimeInterval(60)
            while !allViews(host).contains(where: { ($0 as? NSTextField)?.stringValue == "Included, works offline" }) {
                guard Date() < engineDeadline else { throw FileProblem("Settings did not verify the offline engine after refreshing.") }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            print("Settings verified the offline engine after repeated redraws.")
            let previousAppearance = home.panel.appearance
            for (name, fileName) in [(NSAppearance.Name.accessibilityHighContrastAqua, "high-contrast-light"),
                                     (.accessibilityHighContrastDarkAqua, "high-contrast-dark")] {
                guard let appearance = NSAppearance(named: name) else { throw FileProblem("Missing AppKit contrast appearance.") }
                home.panel.appearance = appearance
                try await Task.sleep(nanoseconds: 100_000_000)
                try capture(home.panel, evidence.appendingPathComponent(fileName + ".png"))
            }
            home.panel.appearance = previousAppearance
            try require(home.jobs.canRetry(result), "Missing retry for unpublished failed conversion.")
            try Data(contentsOf: file).write(to: invalid, options: .atomic)
            try home.jobs.retry(result, at: NSEvent.mouseLocation)
            while home.jobs.isBusy { try await Task.sleep(nanoseconds: 20_000_000) }
            guard let retried = home.jobs.completed.first, retried.items.count == 1, retried.outputs.count == 1,
                  retried.items.first?.name == invalid.lastPathComponent, retried.outputs.first != result.outputs.first,
                  !home.jobs.canRetry(result) else { throw FileProblem("Retry repeated a published item or omitted its result.") }
            let batch = try (0..<16).map { i -> URL in
                let copy = dir.appendingPathComponent("Batch-\(i).png")
                try fm.copyItem(at: pages[i % pages.count], to: copy)
                return copy
            }
            app.route("convert.jpg", urls: batch)
            try await Task.sleep(nanoseconds: 30_000_000)
            let cancelStart = ProcessInfo.processInfo.systemUptime
            app.route("cancel", urls: [])
            while home.jobs.isBusy && ProcessInfo.processInfo.systemUptime - cancelStart < 8 {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            guard let cancelled = home.jobs.completed.first, cancelled.items.count == batch.count,
                  cancelled.items.contains(where: { $0.state == .cancelled }) else { throw FileProblem("Batch cancellation failed.") }
            let cancelTime = (ProcessInfo.processInfo.systemUptime - cancelStart) * 1000
            home.panel.performClose(nil)
            try require(!home.panel.isVisible, "Closing Home failed.")
            app.route("wheel", urls: [file])
            try require(wheel.panel.isVisible, "Closing Home stopped keyboard invocation.")
            sendKey(53, to: wheel.ring)
            func cpuTime() -> Double {
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                    + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            }
            let idleStart = ProcessInfo.processInfo.systemUptime, cpuStart = cpuTime()
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let idleElapsed = ProcessInfo.processInfo.systemUptime - idleStart
            let report: [String: Any] = [
                "sourceRevision": Bundle.main.object(forInfoDictionaryKey: "TabriloSourceRevision") ?? "development",
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "sourceSHA256": digest.map { String(format: "%02x", $0) }.joined(),
                "screens": NSScreen.screens.map { ["frame": NSStringFromRect($0.frame), "scale": String(Double($0.backingScaleFactor))] },
                "nativeHighContrastAppearances": ["light", "dark"], "jpegQualityControl": home.state.value.jpegQuality,
                "systemReduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                "systemReduceTransparency": NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
                "retryPublishedOnlyCorrectedItem": true, "partialBatch": result.summary, "renderedPages": pages.count, "output": result.outputs[0].path,
                "batchCancellationMilliseconds": cancelTime, "batchAfterCancel": cancelled.summary,
                "initialResidentBytes": initialMemory, "finalResidentBytes": memory(), "preferenceRecovery": "passed",
                "idleSampleSeconds": idleElapsed, "idleProcessCPUSeconds": cpuTime() - cpuStart,
                "routedWheelToCapturedFrameDuringJobMS": capturedFrameMS as Any,
                "wheelDispatchMillisecondsDuringJob": latencies, "elapsedSeconds": ProcessInfo.processInfo.systemUptime - before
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
