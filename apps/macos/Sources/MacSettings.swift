import AppKit
import ApplicationServices
import ServiceManagement

private final class SettingsDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class MacSettings: NSObject {
    private let state: MacState
    private let bindings: MacShortcuts
    var changed: (() -> Void)?
    var notify: ((String) -> Void)?
    var check: (() -> Void)?
    var hasUpdateFeed: (() -> Bool)?
    var chooseDirectory: (() -> URL?)?
    var finderStatus: FinderIntegrationState? { didSet { showFinderStatus() } }
    private var category = 0
    private var selectedCommand = "wheel"
    private var modePickers: [NSPopUpButton] = []
    private weak var modifierPicker: NSPopUpButton?
    private weak var keyPicker: NSPopUpButton?
    private weak var shortcutMessage: NSTextField?
    private weak var grantLabel: NSTextField?
    private weak var integrationLabel: NSTextField?
    private var engineTask: Task<Void, Never>?

    init(state: MacState, bindings: MacShortcuts) { self.state = state; self.bindings = bindings }

    private func update(_ edit: (inout MacPreferences) -> Void) {
        do { try state.update(edit); changed?() }
        catch { notify?(error.localizedDescription) }
    }

    private func popup(_ name: String, _ choices: [String], _ selected: String, _ action: Selector? = nil) -> NSPopUpButton {
        let picker = NSPopUpButton()
        picker.addItems(withTitles: choices)
        picker.selectItem(withTitle: selected)
        picker.setAccessibilityLabel(name)
        picker.target = self
        picker.action = action
        return picker
    }

    private func checkbox(_ label: String, _ on: Bool, _ action: Selector) -> NSButton {
        let control = NSButton(checkboxWithTitle: label, target: self, action: action)
        control.state = on ? .on : .off
        return control
    }

    private func detail(_ string: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func row(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    private func section(_ title: String, _ views: [NSView], in stack: NSStackView) {
        let heading = NSTextField(labelWithString: title)
        heading.font = NSFont.preferredFont(forTextStyle: .headline)
        stack.addArrangedSubview(heading)
        for view in views {
            stack.addArrangedSubview(view)
            if let label = view as? NSTextField {
                label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
        if let last = views.last { stack.setCustomSpacing(16, after: last) }
    }

    func view() -> NSView {
        let tabs = NSSegmentedControl(labels: ["General", "Shortcuts", "Integration"], trackingMode: .selectOne, target: self, action: #selector(categoryChanged(_:)))
        tabs.selectedSegment = category
        tabs.setAccessibilityLabel("Settings category")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let outer = NSStackView(views: [tabs, scroll])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 12
        scroll.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        let host = SettingsDocument()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        switch category {
        case 1: shortcuts(in: stack)
        case 2: integration(in: stack)
        default: general(in: stack)
        }
        host.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        scroll.documentView = host
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 2),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -12)
        ])
        return outer
    }

    private func general(in stack: NSStackView) {
        let value = state.value
        section("Appearance", [popup("Appearance", ["System", "Light", "Dark"], value.appearance, #selector(theme(_:)))], in: stack)
        let path = value.exportDirectory ?? "Beside each original"
        let choose = CommandButton("Choose folder…") { [weak self] in
            guard let self, let dir = self.chooseDirectory?() else { return }
            self.update { $0.exportDirectory = dir.path }
        }
        let reset = CommandButton("Use source folder") { [weak self] in self?.update { $0.exportDirectory = nil } }
        reset.isEnabled = value.exportDirectory != nil
        let quality = popup("Lossy JPEG quality", MacState.jpegQualities.map(String.init), String(value.jpegQuality), #selector(jpegQuality(_:)))
        section("Exports", [detail(path), row([choose, reset]),
                           row([NSTextField(labelWithString: "JPEG quality"), quality, detail("% · lossy")]),
                           checkbox("Show WebP on the Convert wheel", value.showWebP, #selector(webp(_:)))], in: stack)
        let clear = CommandButton("Clear history") { [weak self] in self?.update { $0.recent = [] } }
        clear.isEnabled = !value.recent.isEmpty
        section("Privacy", [row([checkbox("Keep up to 50 recent outputs", value.keepHistory, #selector(history(_:))), clear])], in: stack)
        let login = SMAppService.mainApp.status
        let title = login == .requiresApproval ? "Launch at login (awaiting approval)" : "Launch at login"
        section("Background", [checkbox("Keep Tabrilo running when Home closes", value.useTray, #selector(background(_:))),
                               checkbox(title, login == .enabled || login == .requiresApproval, #selector(loginItem(_:)))], in: stack)
        section("Updates", [row([checkbox("Check once at launch", value.checkUpdatesOnStartup, #selector(startupCheck(_:))),
                                CommandButton("Check now") { [weak self] in self?.check?() }]),
                            detail(hasUpdateFeed?() == true ? "Signed update feed configured" : "Update feed unconfigured")], in: stack)
    }

    private func shortcuts(in stack: NSStackView) {
        let names = ["Convert", "Tools", "Actions"]
        let keys = ["Shift", "Control", "Option"]
        modePickers = names.enumerated().map { index, name in
            let i = ["Shift", "Ctrl", "Alt"].firstIndex(of: state.value.modeKeys[index]) ?? index
            return popup(name + " mode key", keys, keys[i])
        }
        let captions = names.map { NSTextField(labelWithString: $0) }
        let labelWidth = ceil(captions.map { $0.fittingSize.width }.max() ?? 0)
        let modeRows = captions.enumerated().map { index, caption in
            caption.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
            return row([caption, modePickers[index]])
        }
        let saveModes = CommandButton("Apply mode keys") { [weak self] in self?.saveModeKeys() }
        section("Finder drag modes", modeRows + [saveModes], in: stack)
        let namesWithScope = bindings.commands.map { "\($0.label) · \($0.scope == "app" ? "App" : "Editor")" }
        let commands = popup("Command to customize", namesWithScope, "", #selector(commandChanged(_:)))
        if let selected = bindings.commands.firstIndex(where: { $0.id == selectedCommand }) { commands.selectItem(at: selected) }
        let modifiers = popup("Command modifiers", MacShortcuts.modifierTitles, "")
        let keysMenu = popup("Shortcut key", MacShortcuts.keys, "")
        modifierPicker = modifiers
        keyPicker = keysMenu
        syncShortcut()
        let apply = CommandButton("Assign") { [weak self] in self?.assign() }
        let message = detail("")
        message.setAccessibilityLabel("Shortcut status")
        shortcutMessage = message
        let reset = CommandButton("Restore shortcut defaults") { [weak self] in
            guard let self else { return }
            do { try self.bindings.restore(in: self.state); self.changed?() }
            catch { self.validation(error.localizedDescription) }
        }
        section("Command shortcuts", [commands, row([modifiers, keysMenu, apply]), message, reset], in: stack)
    }

    private func integration(in stack: NSStackView) {
        let grants = detail("")
        let explanation = detail("")
        grantLabel = grants
        integrationLabel = explanation
        showFinderStatus()
        let allow = CommandButton("Accessibility settings…") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        section("Finder gestures", [grants, explanation, allow], in: stack)
        let edition = Bundle.main.object(forInfoDictionaryKey: "TabriloEdition") as? String ?? "core"
        let name = edition == "office" ? "Office" : "Core"
        let prefsPath = (state.file.path as NSString).abbreviatingWithTildeInPath
        let editionNote = detail("Running Tabrilo \(name). Quit this edition before opening the other. Each keeps its own preferences and recent results.")
        section("Edition", [editionNote, detail(prefsPath)], in: stack)
        var controls: [NSView] = [detail(OfficeRenderer.statusDescription)]
        if edition == "core" {
            let choose = CommandButton("Choose LibreOffice…") { [weak self] in self?.chooseOffice() }
            let clear = CommandButton("Clear") { [weak self] in OfficeRenderer.configuredBundlePath = nil; self?.changed?() }
            choose.isEnabled = engineTask == nil
            clear.isEnabled = OfficeRenderer.configuredBundlePath != nil && engineTask == nil
            let show = CommandButton("Show engine folder") { [weak self] in
                do {
                    try FileManager.default.createDirectory(at: OfficeRenderer.userEngineDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(OfficeRenderer.userEngineDirectory)
                } catch { self?.notify?(error.localizedDescription) }
            }
            let path = OfficeRenderer.configuredBundlePath ?? OfficeRenderer.userEngineDirectory.path
            controls += [row([choose, show, clear]), detail((path as NSString).abbreviatingWithTildeInPath)]
        }
        section("Office engine", controls, in: stack)
    }

    private func showFinderStatus() {
        guard let status = finderStatus else { return }
        grantLabel?.stringValue = "Accessibility \(status.accessibility ? "granted" : "off") · Input Monitoring check \(status.inputMonitoring ? "available" : "unavailable")"
        integrationLabel?.stringValue = status.explanation
    }

    @objc private func categoryChanged(_ sender: NSSegmentedControl) {
        category = sender.selectedSegment
        changed?()
    }

    @objc private func commandChanged(_ sender: NSPopUpButton) {
        guard bindings.commands.indices.contains(sender.indexOfSelectedItem) else { return }
        selectedCommand = bindings.commands[sender.indexOfSelectedItem].id
        shortcutMessage?.stringValue = ""
        syncShortcut()
    }

    private func syncShortcut() {
        guard let (index, key) = bindings.selection(for: selectedCommand) else { return }
        modifierPicker?.selectItem(at: index)
        keyPicker?.selectItem(withTitle: key)
    }

    private func validation(_ text: String) {
        shortcutMessage?.stringValue = text
        if let label = shortcutMessage {
            NSAccessibility.post(element: label, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func assign() {
        guard let index = modifierPicker?.indexOfSelectedItem, MacShortcuts.modifiers.indices.contains(index),
              let key = keyPicker?.titleOfSelectedItem else { return }
        do {
            try bindings.assign(MacShortcuts.modifiers[index] + "+" + key, to: selectedCommand, state: state)
            validation("Assigned " + (bindings.display(for: selectedCommand) ?? key))
        } catch { validation(error.localizedDescription) }
    }

    private func saveModeKeys() {
        let values = modePickers.map { ["Shift", "Ctrl", "Alt"][$0.indexOfSelectedItem] }
        guard MacState.validKeys(values) else { validation("Choose a different key for each drag mode."); return }
        update { $0.modeKeys = values }
    }

    @objc private func theme(_ sender: NSPopUpButton) { update { $0.appearance = sender.titleOfSelectedItem ?? "System" } }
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
        } catch { notify?(error.localizedDescription) }
        changed?()
    }

    private func chooseOffice() {
        guard engineTask == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        let folder = OfficeRenderer.userEngineDirectory
        picker.directoryURL = FileManager.default.fileExists(atPath: folder.path) ? folder : URL(fileURLWithPath: "/Applications", isDirectory: true)
        picker.message = "Choose The Document Foundation’s LibreOffice 26.8.3.1 for Apple Silicon from Applications or your engine folder."
        picker.prompt = "Use engine"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        engineTask = Task { [weak self] in
            do { try await Task.detached { try OfficeRenderer.selectEngine(url) }.value }
            catch { self?.notify?(error.localizedDescription) }
            self?.engineTask = nil
            self?.changed?()
        }
        changed?()
    }
}
