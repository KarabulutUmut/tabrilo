import AppKit

/// Owned backgrounds keep real WindowServer composition visible without capturing personal windows.
@MainActor
private final class ReviewBackground: NSView {
    var sample = "light" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        (sample == "light" ? NSColor(white: 0.94, alpha: 1) : NSColor(white: 0.10, alpha: 1)).setFill()
        bounds.fill()
        if sample == "detailed" {
            let hues: [NSColor] = [.systemIndigo, .systemTeal, .systemOrange, .systemBlue]
            for i in -3..<11 {
                let x = CGFloat(i) * 55
                let band = NSBezierPath()
                band.move(to: NSPoint(x: x, y: 0))
                band.line(to: NSPoint(x: x + 36, y: 0))
                band.line(to: NSPoint(x: x + 175, y: bounds.maxY))
                band.line(to: NSPoint(x: x + 139, y: bounds.maxY))
                band.close()
                hues[(i + 4) % hues.count].withAlphaComponent(0.65).setFill()
                band.fill()
            }
        }
        let ink = sample == "light" ? NSColor(white: 0.72, alpha: 1) : NSColor(white: 0.68, alpha: 1)
        for i in 1...8 {
            let y = CGFloat(i) * 52
            ink.withAlphaComponent(0.6).setStroke()
            NSBezierPath.strokeLine(from: NSPoint(x: 18, y: y), to: NSPoint(x: bounds.maxX - 18, y: y))
            ("Survey \(i)   •   Field notes" as NSString).draw(at: NSPoint(x: 20, y: y + 3),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
        }
    }
}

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
            let rect = CGRect(x: box.minX, y: screen.frame.maxY - box.maxY, width: size, height: size)
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                 CGWindowID(fixture.windowNumber)) as? [[String: Any]]
            guard let rows, !rows.contains(where: { row in
                guard let pid = row[kCGWindowOwnerPID as String] as? Int, pid != ProcessInfo.processInfo.processIdentifier,
                      let raw = row[kCGWindowBounds as String] as? [String: Any],
                      let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
                return bounds.intersects(rect)
            }) else { throw FileProblem("A different window covers the synthetic material fixture.") }
            let url = evidence.appendingPathComponent("wheel-" + name + ".png")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(size)),\(Int(size))", url.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0, NSImage(contentsOf: url) != nil else { throw FileProblem("Material capture failed.") }
        }
        for (index, name) in ["convert", "tools", "actions"].enumerated() {
            let flags: [NSEvent.ModifierFlags] = [.shift, .control, .option]
            wheel.keyboardModifierChanged([])
            wheel.keyboardModifierChanged(flags[index])
            guard wheel.ring.center.lowercased() == name else { throw FileProblem("Incorrect material review mode.") }
            for sample in ["light", "dark", "detailed"] {
                background.sample = sample
                wheel.panel.appearance = NSAppearance(named: sample == "light" ? .aqua : .darkAqua)
                try await capture(name + "-" + sample)
            }
        }
        for variant in [WheelSurface.Treatment.frosted, .solid] {
            wheel.surface.reviewTreatment = variant
            try await capture(variant.rawValue)
        }
    }
}
