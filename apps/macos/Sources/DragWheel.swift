import AppKit

struct WheelSpec: Decodable {
    let version: Int
    let diameter, innerRadius, outerRadius, halfGapRadians: Double
    let symbols: [String: String]
    let bindings, conversion, tools, actions: [String]

    func sector(_ point: NSPoint, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let dx = point.x - diameter / 2, dy = point.y - diameter / 2
        guard (innerRadius...outerRadius).contains(hypot(dx, dy)) else { return nil }
        let step = 2 * Double.pi / Double(max(2, count))
        let angle = (atan2(dx, dy) + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        let index = Int((angle / step).rounded()) % max(2, count)
        let gap = abs((angle + step / 2).truncatingRemainder(dividingBy: step) - step / 2)
        return index < count && gap <= step / 2 - halfGapRadians ? index : nil
    }
}

@MainActor
final class RingView: NSView {
    let spec: WheelSpec
    var labels: [String] = []
    var symbols: [String] = []
    var center = ""
    var highlight: Int? { didSet { needsDisplay = true } }
    var inspect: ((NSDraggingInfo, Int?) -> Bool)?
    var drop: ((NSDraggingInfo, Int?) -> Bool)?
    var ended: ((Int) -> Void)?
    var key: ((NSEvent) -> Void)?
    init(_ spec: WheelSpec) {
        self.spec = spec
        super.init(frame: NSRect(x: 0, y: 0, width: spec.diameter, height: spec.diameter))
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { key?(event) }
    private func slot(_ sender: NSDraggingInfo) -> Int? {
        spec.sector(convert(sender.draggingLocation, from: nil), count: labels.count)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let i = slot(sender)
        guard inspect?(sender, i) == true else { highlight = nil; return [] }
        highlight = slot(sender)
        return highlight == nil ? [] : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { highlight = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { ended?(sender.draggingSequenceNumber) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { slot(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { drop?(sender, slot(sender)) ?? false }

    override func draw(_ dirtyRect: NSRect) {
        let mid = NSPoint(x: bounds.midX, y: bounds.midY)
        NSColor(srgbRed: 0.10, green: 0.14, blue: 0.18, alpha: 1).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
        let step = 360 / CGFloat(max(2, labels.count))
        for (index, label) in labels.enumerated() {
            let angle = 90 - CGFloat(index) * step, half = step / 2 - spec.halfGapRadians * 180 / .pi
            let sector = NSBezierPath()
            sector.appendArc(withCenter: mid, radius: spec.outerRadius, startAngle: angle + half, endAngle: angle - half, clockwise: true)
            sector.appendArc(withCenter: mid, radius: spec.innerRadius, startAngle: angle - half, endAngle: angle + half, clockwise: false)
            sector.close()
            (index == highlight ? NSColor(srgbRed: 0.08, green: 0.37, blue: 0.34, alpha: 1)
                : NSColor(srgbRed: 0.15, green: 0.20, blue: 0.26, alpha: 1)).setFill()
            sector.fill()
            NSColor.lightGray.setStroke()
            sector.lineWidth = index == highlight ? 2.5 : 0.6
            sector.stroke()
            let r = (spec.innerRadius + spec.outerRadius) / 2
            drawText(symbols[index] + "\n" + label, at: NSPoint(x: mid.x + r * cos(angle * .pi / 180), y: mid.y + r * sin(angle * .pi / 180)))
        }
        drawText(center, at: mid)
    }
    private func drawText(_ text: String, at point: NSPoint) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white, .paragraphStyle: style]
        (text as NSString).draw(in: NSRect(x: point.x - 43, y: point.y - 22, width: 86, height: 32), withAttributes: attr)
    }
}


private final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class CancelDestination: NSView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

private final class SectorButton: NSAccessibilityElement {
    var activate: (() -> Bool)?
    override func accessibilityPerformPress() -> Bool { activate?() ?? false }
}

@MainActor
final class DragWheel {
    let spec: WheelSpec
    let ring: RingView
    let panel: NSPanel
    let catalog: CommandCatalog
    var dispatch: ((String, [URL]) -> Void)?
    var entries: ((Int, [URL]) -> [String])?
    var bindings: [String]
    private var monitors: [Any] = []
    private var gestureMonitors: [Any] = []
    private var shields: [NSPanel] = []
    private var timer: Timer?
    private var origin: NSPoint?
    private var files: [URL] = []
    private var commands: [String] = []
    private var sequence: Int?
    private var mode = 0
    private var previous: NSEvent.ModifierFlags = []
    private var cancelled = false
    private var released = false
    private var releaseSlot: Int?
    private var epoch = 0
    private var keyboard = false
    private var pasteboardGeneration = -1

    init(spec: WheelSpec, catalog: CommandCatalog) {
        self.spec = spec
        self.catalog = catalog
        bindings = spec.bindings
        ring = RingView(spec)
        panel = WheelPanel(contentRect: ring.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.contentView = ring
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ring.setAccessibilityElement(true)
        ring.setAccessibilityRole(.group)
        ring.inspect = { [weak self] sender, _ in self?.acquire(sender) ?? false }
        ring.drop = { [weak self] sender, slot in self?.finishDrop(sender, slot: slot) ?? false }
        ring.ended = { [weak self] number in
            guard let self, self.sequence == number else { return }
            self.latchCancellation()
        }
        ring.key = { [weak self] event in self?.key(event) }
        watch(.leftMouseDown, gesture: false) { [weak self] _ in self?.begin() }
    }

    private static var held: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
    }

    private func watch(_ mask: NSEvent.EventTypeMask, gesture: Bool, handle: @escaping (NSEvent) -> Void) {
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle)
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { event in handle(event); return event }
        let added = [global, local].compactMap { $0 }
        if gesture { gestureMonitors += added } else { monitors += added }
    }

    private func begin() {
        guard !keyboard else { return }
        reset()
        previous = NSEvent.modifierFlags
        origin = NSEvent.mouseLocation
        pasteboardGeneration = NSPasteboard(name: .drag).changeCount
        watch([.leftMouseUp, .flagsChanged], gesture: true) { [weak self] event in
            guard let self else { return }
            if event.type == .flagsChanged { self.flags(event.modifierFlags) }
            else if let point = event.cgEvent?.location, let primary = NSScreen.screens.first {
                self.release(NSPoint(x: point.x, y: primary.frame.maxY - point.y))
            }
        }
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func poll() {
        guard !keyboard, origin != nil else { return }
        if Self.held {
            flags(NSEvent.modifierFlags)
        } else if !released {
            release(NSEvent.mouseLocation)
        }
    }

    private func flags(_ flags: NSEvent.ModifierFlags) {
        let fresh = flags.subtracting(previous)
        previous = flags
        guard !cancelled, !released else { return }
        for (index, flag) in [NSEvent.ModifierFlags.shift, .control, .option].enumerated() where fresh.contains(flag) {
            guard let next = bindings.firstIndex(of: spec.bindings[index]) else { return }
            if keyboard { mode = next; rebuild(); return }
            guard let start = origin, Self.held else { return }
            let point = NSEvent.mouseLocation
            if sequence == nil {
                guard hypot(start.x - point.x, start.y - point.y) >= 4 else { return }
                let drag = NSPasteboard(name: .drag)
                guard drag.changeCount != pasteboardGeneration, drag.types?.contains(.fileURL) == true else { return }
            }
            mode = next
            if !panel.isVisible {
                // Finder must hit-test this destination before AppKit can deliver NSDraggingInfo.
                panel.alphaValue = 1
                show(at: point)
                let generation = epoch
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
                    if self?.epoch == generation && self?.sequence == nil { self?.reset() }
                }
            }
            rebuild()
            return
        }
    }

    private func acquire(_ sender: NSDraggingInfo) -> Bool {
        guard panel.isVisible, !keyboard, !cancelled, sender.draggingSourceOperationMask.contains(.copy) else { return false }
        if let sequence { return sequence == sender.draggingSequenceNumber }
        guard !released, Self.held, let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL],
            (1...200).contains(urls.count), urls.allSatisfy(\.isFileURL) else { return false }
        files = urls
        sequence = sender.draggingSequenceNumber
        for screen in NSScreen.screens {
            let shield = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            shield.setFrame(screen.frame, display: false)
            shield.collectionBehavior = panel.collectionBehavior
            shield.level = NSWindow.Level(rawValue: panel.level.rawValue - 1)
            shield.backgroundColor = .black
            // WindowServer passes drags through nearly transparent panels. A visible
            // scrim keeps Finder from receiving an outside release while we own the drag.
            shield.alphaValue = 0.12
            shield.hasShadow = false
            shield.hidesOnDeactivate = false
            let target = CancelDestination(frame: NSRect(origin: .zero, size: screen.frame.size))
            target.registerForDraggedTypes([.fileURL])
            shield.contentView = target
            shield.orderFrontRegardless()
            shields.append(shield)
        }
        // Only an acquired drag observes Escape. Finder still receives its original event.
        watch(.keyDown, gesture: true) { [weak self] event in
            if event.keyCode == 53 { self?.latchCancellation() }
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        rebuild()
        return true
    }

    private func latchCancellation() {
        cancelled = true
        panel.orderOut(nil)
        // Keep the rejection destinations over Finder until the physical release.
        if !Self.held { scheduleCleanup() }
    }

    private func release(_ point: NSPoint) {
        guard !keyboard, !released else { return }
        released = true
        releaseSlot = spec.sector(panel.convertPoint(fromScreen: point), count: commands.count)
        if sequence == nil { reset(); return }
        if releaseSlot == nil { cancelled = true }
        scheduleCleanup()
    }

    private func scheduleCleanup() {
        let generation = epoch
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.epoch == generation, !Self.held else { return }
            self.reset()
        }
    }

    private func finishDrop(_ sender: NSDraggingInfo, slot: Int?) -> Bool {
        guard !cancelled, !keyboard, let sequence, sequence == sender.draggingSequenceNumber,
              !Self.held, let slot, commands.indices.contains(slot) else { return false }
        if !released { release(NSEvent.mouseLocation) }
        guard !cancelled, releaseSlot == slot else { return false }
        let id = commands[slot], urls = files
        reset()
        DispatchQueue.main.async { self.dispatch?(id, urls) }
        return true
    }

    private func reset() {
        epoch += 1
        timer?.invalidate()
        timer = nil
        gestureMonitors.forEach(NSEvent.removeMonitor)
        gestureMonitors.removeAll()
        sequence = nil
        keyboard = false
        cancelled = false
        released = false
        releaseSlot = nil
        origin = nil
        files = []
        commands = []
        ring.highlight = nil
        panel.orderOut(nil)
        shields.forEach { $0.orderOut(nil) }
        shields.removeAll()
    }

    func stop() {
        reset()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    func openKeyboard(_ urls: [URL]) {
        guard sequence == nil, !urls.isEmpty else { return }
        reset()
        keyboard = true
        mode = 0
        files = urls
        panel.alphaValue = 1
        previous = NSEvent.modifierFlags
        show(at: NSEvent.mouseLocation)
        rebuild()
        watch(.flagsChanged, gesture: true) { [weak self] in self?.flags($0.modifierFlags) }
        panel.makeKey()
        panel.makeFirstResponder(ring)
    }

    private func select(_ index: Int) -> Bool {
        guard keyboard, commands.indices.contains(index) else { return false }
        let id = commands[index], urls = files
        reset()
        dispatch?(id, urls)
        return true
    }

    private func key(_ event: NSEvent) {
        guard keyboard else { return }
        if event.keyCode == 53 { reset(); return }
        guard !commands.isEmpty else { return }
        switch event.keyCode {
        case 123, 126: ring.highlight = ((ring.highlight ?? 0) + commands.count - 1) % commands.count
        case 124, 125, 48: ring.highlight = ((ring.highlight ?? -1) + 1) % commands.count
        case 36, 76: if let index = ring.highlight { _ = select(index) }
        default: return
        }
        if let index = ring.highlight, ring.labels.indices.contains(index) {
            NSAccessibility.post(element: ring, notification: .announcementRequested,
                                 userInfo: [.announcement: ring.labels[index], .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func show(at point: NSPoint) {
        guard let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: max(area.minX, min(area.maxX - spec.diameter, point.x - spec.diameter/2)),
                                     y: max(area.minY, min(area.maxY - spec.diameter, point.y - spec.diameter/2))))
        panel.orderFrontRegardless()
    }

    private func rebuild() {
        commands = entries?(mode, files) ?? []
        ring.labels = commands.map { id in catalog.commands.first { $0.id == id }?.label ?? id }
        ring.symbols = commands.map { spec.symbols[$0] ?? "" }
        let modeName = ["Convert", "Tools", "Actions"][mode]
        ring.center = commands.isEmpty ? "No " + ["formats", "tools", "actions"][mode] : modeName
        ring.highlight = keyboard && !commands.isEmpty ? 0 : nil
        ring.setAccessibilityLabel(modeName)
        let children = commands.indices.map { index -> SectorButton in
            let child = SectorButton()
            child.setAccessibilityRole(.button)
            child.setAccessibilityLabel(ring.labels[index])
            child.setAccessibilityParent(ring)
            child.setAccessibilityEnabled(keyboard)
            let angle = Double(index) * 2 * .pi / Double(max(2, commands.count))
            let radius = (spec.innerRadius + spec.outerRadius) / 2
            let point = panel.convertPoint(toScreen: NSPoint(x: spec.diameter / 2 + radius * sin(angle),
                                                             y: spec.diameter / 2 + radius * cos(angle)))
            child.setAccessibilityFrame(NSRect(x: point.x - 25, y: point.y - 12, width: 50, height: 24))
            child.activate = { [weak self] in self?.select(index) ?? false }
            return child
        }
        ring.setAccessibilityChildren(children)
        ring.needsDisplay = true
        NSAccessibility.post(element: ring, notification: .layoutChanged)
    }
}
