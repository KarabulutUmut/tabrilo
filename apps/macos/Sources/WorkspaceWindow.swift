import AppKit

// Each menu, button and keyboard route carries the shared command ID.
@MainActor
final class CommandButton: NSButton {
    var run: (() -> Void)?
    init(_ title: String, action: @escaping () -> Void) {
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        self.action = #selector(clicked)
        run = action
    }
    required init?(coder: NSCoder) { nil }
    @objc private func clicked() { run?() }
}

private final class DropArea: NSView {
    var accept: (([URL]) -> Void)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        accept?(urls)
        return true
    }
}

@MainActor
final class WorkspaceWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    enum Page: Int { case home, recent, jobs, settings }
    let panel: NSWindow
    let state: MacState
    let jobs: MacJobs
    var perform: ((String, [URL]) -> Void)?
    var choices: (([URL]) -> [(String, String)])?
    var settings: (() -> NSView)?
    var closed: (() -> Void)?
    private(set) var page = Page.home
    private let root = NSStackView()
    private let content = NSStackView()
    private let tabs = NSSegmentedControl(labels: ["Home", "Recent results", "Jobs", "Settings"], trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private var urls: [URL] = []
    private var menu: NSPopUpButton?
    private var runButton: NSButton?
    private var jobDetails: NSTextView?
    private var restoring = false
    var selection: [URL] { table.selectedRowIndexes.compactMap { urls.indices.contains($0) ? urls[$0] : nil } }
    private var selectedInputs: [URL] = []
    var inputs: [URL] { page == .home ? selection : selectedInputs }

    init(state: MacState, jobs: MacJobs, identity: String) {
        self.state = state
        self.jobs = jobs
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 480),
                         styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        panel.title = identity
        panel.minSize = NSSize(width: 550, height: 400)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.setAccessibilityLabel("Navigation")
        tabs.selectedSegment = 0
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        root.addArrangedSubview(tabs)
        root.addArrangedSubview(content)
        let host = DropArea()
        host.registerForDraggedTypes([.fileURL])
        host.accept = { [weak self] urls in self?.perform?("select", urls) }
        panel.contentView = host
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -16),
            root.topAnchor.constraint(equalTo: host.topAnchor, constant: 14),
            root.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor, constant: -14),
            content.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        let col = NSTableColumn(identifier: .init("items"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
    }

    func show(_ next: Page = .home) {
        changePage(next)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func replace(_ incoming: [URL]) {
        urls = incoming
        selectedInputs = incoming
        if page == .home { refresh() }
        else { show(.home) }
    }

    func refresh() {
        if page == .settings && panel.isVisible { changePage(.settings); return }
        changePage(page)
    }

    @objc private func tabChanged() { if let next = Page(rawValue: tabs.selectedSegment) { changePage(next) } }

    private func changePage(_ next: Page) {
        restoring = true
        defer { restoring = false }
        page = next
        tabs.selectedSegment = next.rawValue
        menu = nil
        runButton = nil
        jobDetails = nil
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        if next == .settings {
            if let view = settings?() { content.addArrangedSubview(view) }
            return
        }
        if next == .home {
            content.addArrangedSubview(NSTextField(labelWithString: "Drop files or folders here"))
            content.addArrangedSubview(NSStackView(views: [
                button("Choose files…", "open"), button("Paste", "paste"),
                CommandButton("Remove selected") { [weak self] in self?.removeSelected() }
            ]))
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        content.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalTo: panel.contentView!.heightAnchor, multiplier: next == .jobs ? 0.34 : 0.47).isActive = true
        table.setAccessibilityLabel(["Selected files", "Recent results", "Job results"][next.rawValue])
        table.reloadData()
        table.deselectAll(nil)
        switch next {
        case .home:
            let selection = Set(selectedInputs)
            table.selectRowIndexes(IndexSet(urls.indices.filter { selection.contains(urls[$0]) }), byExtendingSelection: false)
            let menu = NSPopUpButton()
            menu.setAccessibilityLabel("Operation")
            self.menu = menu
            let run = CommandButton("Run") { [weak self] in
                guard let self, let id = self.menu?.selectedItem?.representedObject as? String else { return }
                self.perform?(id, self.selection)
            }
            runButton = run
            content.addArrangedSubview(NSStackView(views: [menu, run, button("Open wheel", "wheel")]))
            updateChoices()
        case .recent:
            content.addArrangedSubview(NSStackView(views: [button("Reveal", "reveal"), button("Clear history", "clear-history")]))
        case .jobs:
            jobDetails = NSTextView()
            jobDetails?.isEditable = false
            let detail = NSScrollView()
            detail.hasVerticalScroller = true
            detail.documentView = jobDetails
            content.addArrangedSubview(detail)
            detail.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
            detail.heightAnchor.constraint(equalToConstant: 74).isActive = true
            if !jobs.completed.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            updateDetails()
            content.addArrangedSubview(NSStackView(views: [button("Reveal outputs", "reveal"), button("Cancel active job", "cancel")]))
        case .settings: break
        }
    }

    private func button(_ title: String, _ id: String) -> NSButton {
        CommandButton(title) { [weak self] in
            guard let self else { return }
            var files = self.inputs
            if id == "reveal" {
                let indices = self.table.selectedRowIndexes
                files = self.page == .jobs
                    ? indices.flatMap { self.jobs.completed.indices.contains($0) ? self.jobs.completed[$0].outputs : [] }
                    : indices.compactMap { self.state.value.recent.indices.contains($0) ? URL(fileURLWithPath: self.state.value.recent[$0].path) : nil }
            }
            self.perform?(id, files)
        }
    }

    private func removeSelected() {
        let removed = Set(selection)
        urls.removeAll { removed.contains($0) }
        selectedInputs = urls
        refresh()
    }

    private func updateChoices() {
        guard let menu else { return }
        let prior = menu.selectedItem?.representedObject as? String
        menu.removeAllItems()
        for (id, title) in choices?(selection) ?? [] {
            menu.addItem(withTitle: title)
            menu.lastItem?.representedObject = id
        }
        if let prior, let index = menu.itemArray.firstIndex(where: { $0.representedObject as? String == prior }) { menu.selectItem(at: index) }
        if menu.selectedItem == nil && menu.numberOfItems > 0 { menu.selectItem(at: 0) }
        runButton?.isEnabled = menu.numberOfItems > 0
    }

    private func updateDetails() {
        let index = table.selectedRow
        jobDetails?.string = jobs.completed.indices.contains(index) ? jobs.completed[index].detail : ""
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !restoring else { return }
        if page == .home { selectedInputs = selection; updateChoices() }
        if page == .jobs { updateDetails() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch page {
        case .home: return urls.count
        case .recent: return state.value.recent.count
        case .jobs: return jobs.completed.count
        case .settings: return 0
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let text: String
        switch page {
        case .home:
            guard urls.indices.contains(row) else { return nil }
            text = urls[row].path
        case .recent:
            guard state.value.recent.indices.contains(row) else { return nil }
            let entry = state.value.recent[row]
            text = "\(entry.operation) · \(entry.path)" + (FileManager.default.fileExists(atPath: entry.path) ? "" : " · Missing")
        case .jobs:
            guard jobs.completed.indices.contains(row) else { return nil }
            let result = jobs.completed[row]
            text = "\(result.label) · \(result.summary)"
        case .settings: return nil
        }
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text
        return label
    }
    func windowWillClose(_ notification: Notification) { closed?() }
}
