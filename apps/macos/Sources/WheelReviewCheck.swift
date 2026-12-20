import AppKit

@MainActor
enum WheelReviewCheck {
    static func run(app: AppDelegate, wheel: DragWheel, file: URL, evidence: URL) async throws {
        guard let screen = NSScreen.screens.first else { throw FileProblem("No desktop for material verification.") }
        let size: CGFloat = 424
        let box = NSRect(x: floor(screen.visibleFrame.midX - size / 2), y: floor(screen.visibleFrame.midY - size / 2),
                         width: size, height: size)
        let fixture = NSPanel(contentRect: box, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let background = ReviewBackground(frame: NSRect(origin: .zero, size: box.size))
        fixture.contentView = background
        fixture.hasShadow = false
        fixture.level = .init(rawValue: wheel.panel.level.rawValue - 1)
        fixture.orderFrontRegardless()
        let previous = wheel.panel.appearance
        defer {
            fixture.orderOut(nil)
            wheel.panel.appearance = previous
            wheel.surface.reviewTreatment = nil
            if wheel.panel.isVisible, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: wheel.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: 53) { wheel.ring.keyDown(with: event) }
        }
        app.route("wheel", urls: [file])
        wheel.panel.setFrameOrigin(NSPoint(x: box.midX - wheel.spec.diameter / 2, y: box.midY - wheel.spec.diameter / 2))
        func capture(_ name: String) async throws {
            background.displayIfNeeded()
            wheel.panel.displayIfNeeded()
            try await Task.sleep(nanoseconds: 230_000_000)
            let url = evidence.appendingPathComponent("wheel-" + name + ".png")
            if MacDesktopCheck.hosted {
                try MacDesktopCheck.capture(fixture, evidence.appendingPathComponent("fixture-" + name + ".png"))
                try MacDesktopCheck.capture(wheel.panel, url)
                return
            }
            let rect = CGRect(x: box.minX, y: screen.frame.maxY - box.maxY, width: size, height: size)
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                 CGWindowID(fixture.windowNumber)) as? [[String: Any]]
            guard let rows, !rows.contains(where: { row in
                guard let pid = row[kCGWindowOwnerPID as String] as? Int, pid != ProcessInfo.processInfo.processIdentifier,
                      let raw = row[kCGWindowBounds as String] as? [String: Any],
                      let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
                return bounds.intersects(rect)
            }) else { throw FileProblem("A different window covers the synthetic material fixture.") }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(size)),\(Int(size))", url.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0, NSImage(contentsOf: url) != nil else { throw FileProblem("Material capture failed.") }
        }
        var captures: [[String: String]] = []
        for (index, name) in ["convert", "tools", "actions"].enumerated() {
            let flags: [NSEvent.ModifierFlags] = [.shift, .control, .option]
            wheel.keyboardModifierChanged([])
            wheel.keyboardModifierChanged(flags[index])
            guard wheel.ring.center.lowercased() == name else { throw FileProblem("Incorrect material review mode.") }
            for sample in ["light", "dark", "detailed"] {
                background.sample = sample
                wheel.panel.appearance = NSAppearance(named: sample == "light" ? .aqua : .darkAqua)
                try await capture(name + "-" + sample)
                captures.append(["file": "wheel-" + name + "-" + sample + ".png", "treatment": wheel.surface.treatment!.rawValue,
                                 "appearance": wheel.panel.effectiveAppearance.name.rawValue])
            }
        }
        for variant in [WheelSurface.Treatment.frosted, .solid] {
            wheel.surface.reviewTreatment = variant
            try await capture("requested-" + variant.rawValue + "-effective-" + wheel.surface.treatment!.rawValue)
        }
        let system = NSWorkspace.shared
        let evidenceInfo: [String: Any] = ["captures": captures, "bundle": Bundle.main.bundlePath,
            "capture": MacDesktopCheck.hosted ? "separate AppKit views" : "composed desktop",
            "reduceTransparency": system.accessibilityDisplayShouldReduceTransparency,
            "increaseContrast": system.accessibilityDisplayShouldIncreaseContrast]
        try JSONSerialization.data(withJSONObject: evidenceInfo, options: [.prettyPrinted, .sortedKeys])
            .write(to: evidence.appendingPathComponent("wheel-treatment.json"), options: .atomic)
    }
}
