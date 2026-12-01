import AppKit

@MainActor
final class FileActions: NSObject, @preconcurrency NSSharingServicePickerDelegate {
    let shelf = FileShelf()
    var message: ((String) -> Void)?
    private var picker: NSSharingServicePicker?
    private var anchor: NSPanel?
    func perform(_ id: String, urls: [URL], origin: NSPoint) throws {
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw FileProblem("One or more selected items are missing.")
        }
        switch id {
        case "action.copy", "action.path":
            let board = NSPasteboard.general
            board.clearContents()
            let ok = id == "action.copy" ? board.writeObjects(urls as [NSURL])
                : board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            guard ok else { throw FileProblem("The pasteboard did not accept the selection.") }
            message?(id == "action.copy" ? "File references copied" : "Paths copied")
        case "action.float": try shelf.add(urls)
        case "action.share":
            let panel = NSPanel(contentRect: NSRect(x: origin.x, y: origin.y, width: 1, height: 1),
                                styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.isReleasedWhenClosed = false
            panel.orderFrontRegardless()
            let share = NSSharingServicePicker(items: urls)
            share.delegate = self
            anchor = panel
            picker = share
            if let view = panel.contentView { share.show(relativeTo: view.bounds, of: view, preferredEdge: .minY) }
        case "action.terminal":
            let parents = try urls.map { url in
                try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true ? url : url.deletingLastPathComponent()
            }
            let dirs = Array(Set(parents)).sorted { $0.path < $1.path }
            var dir = dirs[0]
            if dirs.count > 1 {
                let dialog = NSAlert()
                dialog.messageText = "Choose a Terminal directory"
                let choices = NSPopUpButton()
                choices.addItems(withTitles: dirs.map(\.path))
                dialog.accessoryView = choices
                dialog.addButton(withTitle: "Open")
                dialog.addButton(withTitle: "Cancel")
                guard dialog.runModal() == .alertFirstButtonReturn else { return }
                dir = dirs[choices.indexOfSelectedItem]
            }
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                throw FileProblem("Terminal is unavailable.")
            }
            NSWorkspace.shared.open([dir], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { Task { @MainActor in self.message?(error.localizedDescription) } }
            }
        default: throw FileProblem("Unknown file action.")
        }
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        anchor?.orderOut(nil)
        anchor = nil
        picker = nil
        message?(service == nil ? "Sharing cancelled or unavailable." : "Selection sent to \(service!.title).")
    }
}
