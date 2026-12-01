import AppKit

/// Owned backgrounds keep real WindowServer composition visible without capturing personal windows.
@MainActor
final class ReviewBackground: NSView {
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
