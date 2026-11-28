import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
final class MacSettings: NSObject {
    let state: MacState
    var changed: (() -> Void)?
    var notify: ((String) -> Void)?
    var check: (() -> Void)?
    var hasUpdateFeed: (() -> Bool)?
    var chooseDirectory: (() -> URL?)?
    private var modePickers: [NSPopUpButton] = []
    init(state: MacState) { self.state = state }

    private func update(_ edit: (inout MacPreferences) -> Void) {
        do { try state.update(edit); changed?() }
        catch { notify?(error.localizedDescription) }
    }

    func view() -> NSView {
        let value = state.value
        func popup(_ name: String, _ choices: [String], _ selected: String, _ action: Selector?) -> NSPopUpButton {
            let pick = NSPopUpButton()
            pick.addItems(withTitles: choices)
            pick.selectItem(withTitle: selected)
            pick.setAccessibilityLabel(name)
            pick.target = self
            pick.action = action
            return pick
        }
        func row(_ label: String, _ controls: [NSView]) -> [NSView] {
            [NSTextField(labelWithString: label), NSStackView(views: controls)]
        }
        func checkbox(_ label: String, _ on: Bool, _ selector: Selector) -> NSButton {
            let item = NSButton(checkboxWithTitle: label, target: self, action: selector)
            item.state = on ? .on : .off
            return item
        }
        let names = ["Convert", "Tools", "Actions"]
        let keys = ["Shift", "Control", "Option"]
        modePickers = names.enumerated().map { index, name in
            let i = ["Shift", "Ctrl", "Alt"].firstIndex(of: value.modeKeys[index]) ?? index
            return popup(name, keys, keys[i], nil)
        }
        let directory = CommandButton(value.exportDirectory == nil ? "Choose folder…" : "Change folder…") { [weak self] in
            guard let self, let url = self.chooseDirectory?() else { return }
            self.update { $0.exportDirectory = url.path }
        }
        directory.toolTip = value.exportDirectory ?? "Beside each original"
        let login = SMAppService.mainApp.status
        let loginTitle = login == .requiresApproval ? "Login item awaiting approval" : "Launch at login"
        let office: [NSView]
        if Bundle.main.object(forInfoDictionaryKey: "TabriloEdition") as? String == "office" {
            office = [NSTextField(labelWithString: "Bundled LibreOffice 26.8.3")]
        } else {
            office = [CommandButton("Choose from Applications…") { [weak self] in self?.chooseOffice() },
                      CommandButton("Clear") { [weak self] in OfficeRenderer.configuredBundlePath = nil; self?.changed?() }]
        }
        let grid = NSGridView(views: [
            row("Appearance", [popup("Appearance", ["System", "Light", "Dark"], value.appearance, #selector(theme(_:)))]),
            row("Wheel keys", [NSTextField(labelWithString: "Convert / Tools / Actions")]),
            row("", modePickers + [CommandButton("Apply") { [weak self] in self?.saveModeKeys() }]),
            row("Keyboard wheel", [NSTextField(labelWithString: "⌘⇧"), popup("Keyboard wheel shortcut", MacState.wheelKeys, value.wheelKey, #selector(shortcut(_:)))]),
            row("Exports", [directory, CommandButton("Use source folder") { [weak self] in self?.update { $0.exportDirectory = nil } }]),
            row("", [checkbox("Show WebP on Convert wheel", value.showWebP, #selector(webp(_:)))]),
            row("Image JPEG quality", [popup("Lossy JPEG quality", MacState.jpegQualities.map(String.init), String(value.jpegQuality), #selector(jpegQuality(_:))), NSTextField(labelWithString: "% · lossy")]),
            row("History", [checkbox("Keep up to 50 recent outputs", value.keepHistory, #selector(history(_:))),
                            CommandButton("Clear") { [weak self] in self?.update { $0.recent = [] } }]),
            row("Background", [checkbox("Keep Tabrilo running when Home closes", value.useTray, #selector(background(_:)))]),
            row("", [checkbox(loginTitle, login == .enabled || login == .requiresApproval, #selector(loginItem(_:)))]),
            row("Finder gesture", [CommandButton(AXIsProcessTrusted() ? "Accessibility granted" : "Allow Escape monitoring…") {
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            }]),
            row("Office engine", office),
            row("Updates", [checkbox("Check once at launch", value.checkUpdatesOnStartup, #selector(startupCheck(_:))),
                            CommandButton("Check now") { [weak self] in self?.check?() }]),
            row("", [NSTextField(labelWithString: hasUpdateFeed?() == true ? "Signed update feed configured" : "Update feed unconfigured")])
        ])
        grid.rowSpacing = 6
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        // The document view has its own height so every setting remains reachable in a small window.
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let host = NSView(frame: NSRect(origin: .zero, size: NSSize(width: grid.fittingSize.width + 16, height: grid.fittingSize.height + 12)))
        host.addSubview(grid)
        grid.frame = NSRect(origin: NSPoint(x: 2, y: 6), size: grid.fittingSize)
        scroll.documentView = host
        scroll.widthAnchor.constraint(equalToConstant: max(500, host.frame.width + 15)).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 310).isActive = true
        host.scroll(NSPoint(x: 0, y: host.frame.maxY))
        return scroll
    }

    private func saveModeKeys() {
        let values = modePickers.map { ["Shift", "Ctrl", "Alt"][$0.indexOfSelectedItem] }
        guard MacState.validKeys(values) else { notify?("Choose a different key for Convert, Tools and Actions."); return }
        update { $0.modeKeys = values }
    }
    @objc private func theme(_ sender: NSPopUpButton) { update { $0.appearance = sender.titleOfSelectedItem ?? "System" } }
    @objc private func shortcut(_ sender: NSPopUpButton) { update { $0.wheelKey = sender.titleOfSelectedItem ?? "Space" } }
    @objc private func jpegQuality(_ sender: NSPopUpButton) {
        guard let title = sender.titleOfSelectedItem, let quality = Int(title), MacState.jpegQualities.contains(quality) else { return }
        update { $0.jpegQuality = quality }
    }
    @objc private func webp(_ sender: NSButton) { update { $0.showWebP = sender.state == .on } }
    @objc private func history(_ sender: NSButton) { update { $0.keepHistory = sender.state == .on } }
    @objc private func background(_ sender: NSButton) { update { $0.useTray = sender.state == .on } }
    @objc private func startupCheck(_ sender: NSButton) { update { $0.checkUpdatesOnStartup = sender.state == .on } }
    @objc private func loginItem(_ sender: NSButton) {
        do {
            if sender.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            changed?()
        } catch { notify?(error.localizedDescription); changed?() }
    }
    private func chooseOffice() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.message = "Choose the native LibreOffice 26.8.3 application under /Applications."
        picker.prompt = "Use engine"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let old = OfficeRenderer.configuredBundlePath
        OfficeRenderer.configuredBundlePath = url.path
        guard OfficeRenderer.available else {
            OfficeRenderer.configuredBundlePath = old
            notify?("Choose LibreOffice 26.8.3 for Apple Silicon under /Applications.")
            return
        }
        notify?("Office renderer selected: " + url.lastPathComponent)
    }
}
