import AppKit

/// Runs in the visible packaged desktop check with an isolated state directory.
@MainActor
enum MacShortcutCheck {
    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw FileProblem(message) }
    }

    private static func key(_ chars: String, code: UInt16, mods: NSEvent.ModifierFlags,
                            window: NSWindow, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
            keyCode: code) else { throw FileProblem("Could not construct a desktop shortcut event.") }
        return event
    }

    static func run(home: WorkspaceWindow, wheel: DragWheel, evidence: URL) throws {
        let directory = evidence.appendingPathComponent("shortcut-state", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent("preferences.json")
        let old = Data(#"{"version":2,"checkUpdatesOnStartup":true,"appearance":"Dark","wheelKey":"J","modeKeys":["Alt","Ctrl","Shift"],"exportDirectory":"/fixture-destination"}"#.utf8)
        try old.write(to: file)
        let state = MacState(root: directory)
        let registry = try MacShortcuts(catalog: CommandCatalog.bundled(), overrides: state.value.shortcuts)
        try require(registry.display(for: "wheel") == "⇧⌘J" && state.value.appearance == "Dark" &&
            state.value.modeKeys == ["Alt","Ctrl","Shift"] && state.value.exportDirectory == "/fixture-destination", "Lost a version-two preference.")
        for invalid in ["Primary+O", "Primary+Q", "Primary+Alt+non-key"] {
            do {
                try registry.assign(invalid, to: "wheel", state: state)
            } catch {
                try require(try Data(contentsOf: file) == old, "A rejected binding changed stored choices.")
                continue
            }
            throw FileProblem("Accepted a conflicting or unsupported shortcut.")
        }
        try registry.assign("Primary+Shift+K", to: "wheel", state: state)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        try require(saved?["checkUpdatesOnStartup"] == nil && saved?["version"] as? Int == 3 &&
                    MacState(root: directory).value.shortcuts["wheel"] == "Primary+Shift+K",
                    "Version-three shortcut did not persist.")

        let leaseFolder = directory.appendingPathComponent("gesture", isDirectory: true)
        let first = FinderGestureLease(directory: leaseFolder), other = FinderGestureLease(directory: leaseFolder)
        try require(first.acquire() == .owned && other.acquire() == .otherCopy, "Two instances acquired the same Finder gesture.")
        first.release()
        try require(other.acquire() == .owned, "Finder gesture did not transfer after its owner quit.")
        other.release()

        guard let shortcuts = MacShortcuts.current, let menu = NSApp.mainMenu else { throw FileProblem("No AppKit menu bindings.") }
        try shortcuts.assign("Primary+Shift+K", to: "wheel", state: home.state)
        try require(menu.performKeyEquivalent(with: key("K", code: 40, mods: [.command, .shift], window: home.panel)),
                    "The configured Open wheel menu shortcut was not handled.")
        try require(wheel.panel.isVisible && wheel.ring.center == "Convert", "The configured wheel shortcut did not open Convert.")
        NSApp.sendEvent(try key("", code: 59, mods: [.control], window: wheel.panel, type: .flagsChanged))
        try require(wheel.ring.center == "Tools", "Focused keyboard wheel did not switch to Tools.")
        NSApp.sendEvent(try key("", code: 58, mods: [.option], window: wheel.panel, type: .flagsChanged))
        try require(wheel.ring.center == "Actions", "Focused keyboard wheel did not switch to Actions.")
        wheel.panel.sendEvent(try key("\u{1b}", code: 53, mods: [], window: wheel.panel))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 250, height: 75),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Shortcut check"
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 245, height: 65))
        text.allowsUndo = true
        text.isRichText = false
        window.contentView = text
        window.makeKeyAndOrderFront(nil)
        defer { window.close(); home.show() }
        window.makeFirstResponder(text)
        try require(NSApp.keyWindow === window && window.firstResponder === text, "Typing check needs a focused AppKit text view.")
        try shortcuts.assign("Primary+Option+U", to: "undo", state: home.state)
        text.insertText("Synthetic text", replacementRange: NSRange(location: NSNotFound, length: 0))
        text.breakUndoCoalescing()
        try require(menu.performKeyEquivalent(with: key("z", code: 6, mods: [.command], window: window)) && text.string.isEmpty,
                    "Command-Z did not undo focused text after reassigning editor Undo.")
        try require(menu.performKeyEquivalent(with: key("Z", code: 6, mods: [.command, .shift], window: window)) && text.string == "Synthetic text",
                    "Command-Shift-Z did not redo focused text.")
        try shortcuts.restore(in: home.state)
        try require(shortcuts.display(for: "wheel") == "⇧⌘Space" && home.state.value.shortcuts.isEmpty, "Restore defaults failed.")
        let report: [String: Any] = [
            "migration": "v2 to v3", "conflictAndReservedBindingsRejected": true, "focusedMenuBinding": "⇧⌘K",
            "keyboardModes": ["Convert", "Tools", "Actions"], "focusedTextUndoRedo": true,
            "restoredDefaults": true, "exclusiveGestureLeaseAndHandoff": true,
            "accessibility": AXIsProcessTrusted(), "inputMonitoring": CGPreflightListenEventAccess()
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: evidence.appendingPathComponent("shortcuts.json"), options: .withoutOverwriting)
    }
}
