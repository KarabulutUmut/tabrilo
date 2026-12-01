import AppKit

@MainActor
final class FileShelf: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private var urls: [URL] = []
    private let table = NSTableView()
    private let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:330,height:190),styleMask:[.titled,.closable,.utilityWindow],backing:.buffered,defer:false)
    override init() {
        super.init()
        panel.title = "Float"
        panel.level = .floating
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.center()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 28
        table.allowsMultipleSelection = true
        table.setAccessibilityLabel("Files on Float")
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeRows))
        let clear = NSButton(title: "Clear", target: self, action: #selector(clear))
        let hint = NSTextField(labelWithString: "Drag files out to use them")
        hint.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [remove, clear])
        let stack = NSStackView(views: [hint, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        guard let host = panel.contentView else { return }
        host.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: host.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -8),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }
    func add(_ files: [URL]) throws {
        let added = files.filter { !urls.contains($0) }
        guard urls.count + added.count <= 64 else { throw FileProblem("Float holds up to 64 items.") }
        urls += added
        table.reloadData()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }
    @objc private func removeRows() { for row in table.selectedRowIndexes.reversed() { urls.remove(at:row) }; table.reloadData() }
    @objc private func clear() { urls = []; table.reloadData() }
    func windowWillClose(_ notification: Notification) { clear() }
    func numberOfRows(in tableView: NSTableView) -> Int { urls.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let url = urls[row]
        let label = NSTextField(labelWithString: url.lastPathComponent + (FileManager.default.fileExists(atPath: url.path) ? "" : " · Missing"))
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = url.path
        return label
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { FileManager.default.fileExists(atPath: urls[row].path) ? urls[row] as NSURL : nil }
}
