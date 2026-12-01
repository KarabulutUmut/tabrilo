import AppKit

struct WheelDesign {
    struct Material: Decodable {
        let version: Int
        let iconSize, labelSize, centerSize, focusWidth: CGFloat
        let backdropAlpha, sectorAlpha, diskAlpha, rimAlpha, selectedAlpha, transitionSeconds: CGFloat
    }
    private struct Tokens: Decodable {
        let version: Int
        let wheelDiameter, spacing: CGFloat
        let light, dark, wheel: [String: String]
        let material: Material
    }
    struct Artwork: Decodable {
        let version: Int
        let commands, labels: [String: String]
        let paths: [String: [[[CGFloat]]]]
    }
    let light, dark, wheel: [String: NSColor]
    let material: Material
    let artwork: Artwork
    let spacing: CGFloat

    init(_ spec: WheelSpec) throws {
        func read<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
                throw FileProblem("Missing \(name).json. Replace this app with a complete Tabrilo package.")
            }
            do { return try JSONDecoder().decode(type, from: Data(contentsOf: url)) }
            catch { throw FileProblem("The bundled \(name).json is unreadable. Replace this Tabrilo package.") }
        }
        let invalid = FileProblem("The bundled wheel design is incompatible. Replace this Tabrilo package.")
        let tokens = try read("tokens", as: Tokens.self)
        let art = try read("wheel-icons", as: Artwork.self)
        let m = tokens.material
        let ids = Set(spec.conversion + spec.tools + spec.actions)
        guard tokens.version == 1, m.version == 1, art.version == 1,
              tokens.wheelDiameter == spec.diameter, (4...16).contains(tokens.spacing),
              [m.backdropAlpha, m.sectorAlpha, m.diskAlpha, m.rimAlpha, m.selectedAlpha].allSatisfy({ (0...1).contains($0) }),
              (0...0.2).contains(m.transitionSeconds), (1...4).contains(m.focusWidth),
              [m.iconSize, m.labelSize, m.centerSize].allSatisfy({ (10...28).contains($0) }),
              ids.isSubset(of: Set(art.commands.keys)), Set(art.commands.values).isSubset(of: Set(art.paths.keys)),
              art.paths.values.allSatisfy({ !$0.isEmpty && $0.allSatisfy { line in line.count >= 2 &&
                  line.allSatisfy { $0.count == 2 && $0.allSatisfy { (0...24).contains($0) } } } })
        else { throw invalid }
        func colors(_ raw: [String: String], requiring keys: [String]) throws -> [String: NSColor] {
            guard Set(keys).isSubset(of: Set(raw.keys)) else { throw invalid }
            return try raw.mapValues {
                guard $0.first == "#", $0.count == 7, let rgb = UInt32($0.dropFirst(), radix: 16) else { throw invalid }
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
        let roles = ["Text", "Accent", "OnAccent", "Secondary", "Surface", "Border"]
        light = try colors(tokens.light, requiring: roles)
        dark = try colors(tokens.dark, requiring: roles)
        wheel = try colors(tokens.wheel, requiring: ["Disk", "Segment", "Selected", "Mint", "Rim", "Muted"])
        material = m
        spacing = tokens.spacing
        artwork = art
    }
}

@MainActor
final class WheelSurface: NSView {
    enum Treatment: String { case frosted, solid }
    let ring: RingView
    private var backdrop: NSView?
    private(set) var treatment: Treatment?
    var reviewTreatment: Treatment? { didSet { updateMaterial() } }

    init(ring: RingView) {
        self.ring = ring
        super.init(frame: ring.bounds)
        addSubview(ring)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }
    required init?(coder: NSCoder) { nil }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    @objc func updateMaterial() {
        let workspace = NSWorkspace.shared
        var next = reviewTreatment ?? .frosted
        if workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast { next = .solid }
        ring.needsDisplay = true
        guard next != treatment else { return }
        backdrop?.removeFromSuperview()
        backdrop = nil
        ring.solid = next == .solid
        let disk = bounds.insetBy(dx: 1, dy: 1)
        if next == .frosted {
            let effect = NSVisualEffectView(frame: disk)
            effect.material = .popover
            effect.alphaValue = ring.design.material.backdropAlpha
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.maskImage = NSImage(size: disk.size, flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(ovalIn: rect).fill()
                return true
            }
            backdrop = effect
        }
        if let backdrop {
            backdrop.setAccessibilityElement(false)
            addSubview(backdrop, positioned: .below, relativeTo: ring)
        }
        treatment = next
        ring.setAccessibilityHelp("Wheel material: " + next.rawValue)
    }
}
