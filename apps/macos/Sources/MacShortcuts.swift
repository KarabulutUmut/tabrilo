import AppKit

/// AppKit menu equivalents are scoped to this application and follow the focused window.
@MainActor
final class MacShortcuts: NSObject, NSMenuItemValidation {
    static var current: MacShortcuts?
    let commands: [CommandCatalog.Command]
    private let defaults: [String: String]
    private var bindings: [String: String]
    private var items: [NSMenuItem] = []
    private let tooltips = NSMapTable<NSButton, NSString>.weakToStrongObjects()
    var invoke: ((String) -> Void)?

    static let modifiers = ["Primary", "Primary+Shift", "Primary+Option", "Primary+Option+Shift"]
    static let keys = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map(String.init) + ["Space"]
    private static let modifierLabels = ["⌘", "⇧⌘", "⌥⌘", "⌥⇧⌘"]
    static let modifierTitles = ["Command", "Shift–Command", "Option–Command", "Option–Shift–Command"]

    init(catalog: CommandCatalog, overrides: [String: String]) throws {
        commands = catalog.commands.filter { ["app", "editor"].contains($0.scope) && $0.shortcut != nil }
        defaults = Dictionary(uniqueKeysWithValues: commands.map { ($0.id, $0.macShortcut ?? $0.shortcut!) })
        bindings = defaults.merging(overrides) { _, override in override }
        super.init()
        try validate(bindings)
    }

    private static func parts(_ value: String) -> (Int, String)? {
        guard let last = value.lastIndex(of: "+") else { return nil }
        let key = String(value[value.index(after: last)...])
        guard let modifier = modifiers.firstIndex(of: String(value[..<last])), keys.contains(key) else { return nil }
        return (modifier, key)
    }

    private func validate(_ values: [String: String]) throws {
        var used: [String: String] = [:]
        for (id, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let command = commands.first(where: { $0.id == id }), Self.parts(value) != nil else {
                throw FileProblem("Choose a supported Command shortcut for \(id).")
            }
            // Preserve fixed system, window and native text commands across keyboard focus changes.
            let reserved = ["Primary+Q","Primary+W","Primary+M","Primary+H","Primary+Option+H",
                            "Primary+Tab","Primary+Space","Primary+Option+Space","Primary+X","Primary+C",
                            "Primary+A","Primary+T","Primary+Shift+Q","Primary+Option+Shift+Q",
                            "Primary+Shift+3","Primary+Shift+4","Primary+Shift+5","Primary+Shift+6"]
            let textCommands = ["Primary+V":"paste", "Primary+Z":"undo", "Primary+Shift+Z":"redo"]
            if reserved.contains(value) || textCommands[value].map({ $0 != id }) == true {
                throw FileProblem("That shortcut belongs to macOS or normal text editing. Choose another combination.")
            }
            if let other = used[value] {
                throw FileProblem("\(command.label) and \(other) would use the same shortcut.")
            }
            used[value] = command.label
        }
    }

    func assign(_ value: String, to id: String, state: MacState) throws {
        var next = bindings
        next[id] = value
        try validate(next)
        try state.update { $0.shortcuts = next.filter { defaults[$0.key] != $0.value } }
        bindings = next
        updateItems()
    }

    func restore(in state: MacState) throws {
        try state.update { $0.shortcuts = [:]; $0.modeKeys = ["Shift", "Ctrl", "Alt"] }
        bindings = defaults
        updateItems()
    }

    func selection(for id: String) -> (Int, String)? {
        bindings[id].flatMap(Self.parts)
    }

    func display(for id: String) -> String? {
        guard let (index, key) = selection(for: id) else { return nil }
        return Self.modifierLabels[index] + key
    }

    func addItem(for id: String, title: String, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        items.append(item)
        update(item)
    }

    private func update(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String, let (index, key) = selection(for: id) else { return }
        item.keyEquivalent = key == "Space" ? " " : key.lowercased()
        var mask: NSEvent.ModifierFlags = .command
        if [1, 3].contains(index) { mask.insert(.shift) }
        if [2, 3].contains(index) { mask.insert(.option) }
        item.keyEquivalentModifierMask = mask
        item.toolTip = display(for: id)
    }

    func bindTooltip(to button: NSButton?, for id: String) {
        guard let button else { return }
        tooltips.setObject(id as NSString, forKey: button)
        button.toolTip = display(for: id)
    }

    private func updateItems() {
        items.forEach(update)
        for case let button as NSButton in tooltips.keyEnumerator() {
            if let id = tooltips.object(forKey: button) { button.toolTip = display(for: id as String) }
        }
    }

    private static var textEditor: NSTextView? {
        guard let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isEditable else { return nil }
        return view
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        if let text = Self.textEditor {
            switch id {
            case "undo": text.undoManager?.undo(); return
            case "redo": text.undoManager?.redo(); return
            case "paste": text.paste(nil); return
            default: break
            }
        }
        if ["undo", "redo"].contains(id) {
            _ = (NSApp.keyWindow?.windowController as? ToolWindow)?.performEditorCommand(id)
        } else {
            invoke?(id)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let id = menuItem.representedObject as? String else { return false }
        if ["undo", "redo"].contains(id) {
            if let text = Self.textEditor { return id == "undo" ? text.undoManager?.canUndo == true : text.undoManager?.canRedo == true }
            return (NSApp.keyWindow?.windowController as? ToolWindow)?.canPerformEditorCommand(id) == true
        }
        return true
    }

    func addEditItems(to menu: NSMenu) {
        addItem(for: "undo", title: "Undo", to: menu)
        addItem(for: "redo", title: "Redo", to: menu)
        menu.addItem(.separator())
        for (title, action, key) in [("Cut","cut:","x"), ("Copy","copy:","c")] {
            menu.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        addItem(for: "paste", title: "Paste", to: menu)
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    }

    /// Keep standard typing shortcuts even when the owner remaps the corresponding tool command.
    static func handleTextEquivalent(_ event: NSEvent) -> Bool {
        guard let text = textEditor,
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch (flags, key) {
        case (.command, "v"): text.paste(nil)
        case (.command, "z"): text.undoManager?.undo()
        case ([.command, .shift], "z"): text.undoManager?.redo()
        default: return false
        }
        return true
    }

    /// Some key layouts report shifted letters differently from AppKit's stored equivalent.
    /// Resolve the shared semantic binding when the standard menu did not consume the event.
    func handleMenuEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, NSApp.modalWindow == nil, NSApp.keyWindow?.isSheet != true,
              let characters = event.charactersIgnoringModifiers, characters.count == 1 else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard flags.contains(.command), !flags.contains(.control) else { return false }
        let modifier = (flags.contains(.shift) ? 1 : 0) + (flags.contains(.option) ? 2 : 0)
        let key = characters == " " ? "Space" : characters.uppercased()
        let binding = Self.modifiers[modifier] + "+" + key
        guard let id = bindings.first(where: { $0.value == binding })?.key,
              let item = items.first(where: { $0.representedObject as? String == id }), validateMenuItem(item) else { return false }
        performCommand(item)
        return true
    }

    static func installEditorMenuForCheck() throws {
        let bindings = try MacShortcuts(catalog: CommandCatalog.bundled(), overrides: [:])
        current = bindings
        let main = MacMainMenu()
        let edit = NSMenu(title: "Edit")
        let group = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        main.addItem(group)
        group.submenu = edit
        bindings.addEditItems(to: edit)
        NSApp.mainMenu = main
    }
}

@MainActor
final class MacMainMenu: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        MacShortcuts.handleTextEquivalent(event) || super.performKeyEquivalent(with: event) ||
            MacShortcuts.current?.handleMenuEquivalent(event) == true
    }
}
