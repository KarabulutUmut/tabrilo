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
    var accent = NSColor.controlAccentColor
    private var receiving = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard receiving else { return }
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 3), xRadius: 9, yRadius: 9)
        accent.withAlphaComponent(0.08).setFill()
        edge.fill()
        accent.setStroke()
        edge.lineWidth = 2
        edge.stroke()
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        receiving = sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return receiving ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { receiving = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { receiving = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        receiving = false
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
    private let accent: NSColor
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
    private var removeButton: NSButton?
    private var wheelButton: NSButton?
    private var resultsButtons: [NSButton] = []
    private var retryButton: NSButton?
    private var recentRow: NSStackView?
    private var recentName: NSTextField?
    private let availability = NSTextField(labelWithString: "")
    private var restoring = false
    var selection: [URL] { table.selectedRowIndexes.compactMap { urls.indices.contains($0) ? urls[$0] : nil } }
    private var selectedInputs: [URL] = []
    var inputs: [URL] { page == .home ? selection : selectedInputs }

    init(state: MacState, jobs: MacJobs, design: WheelDesign, identity: String) {
        accent = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? design.wheel["Selected"]! : design.light["Accent"]!
        }
        self.state = state
        self.jobs = jobs
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 480),
                         styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Tabrilo"
        panel.subtitle = identity.replacingOccurrences(of: "Tabrilo ", with: "")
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
        root.spacing = design.spacing * 1.5
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        root.addArrangedSubview(tabs)
        root.addArrangedSubview(content)
        let host = DropArea()
        host.accent = accent
        host.registerForDraggedTypes([.fileURL])
        host.accept = { [weak self] urls in self?.perform?("select", urls) }
        panel.contentView = host
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -20),
            root.topAnchor.constraint(equalTo: host.topAnchor, constant: 14),
            root.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor, constant: -14),
            content.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        let col = NSTableColumn(identifier: .init("items"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .controlBackgroundColor
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 32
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
        resultsButtons = []
        retryButton = nil
        recentRow = nil
        recentName = nil
        wheelButton = nil
        removeButton = nil
        for view in content.arrangedSubviews { content.removeArrangedSubview(view); view.removeFromSuperview() }
        let heading = NSTextField(labelWithString: ["Files", "Recent results", "Jobs", "Settings"][next.rawValue])
        heading.font = .preferredFont(forTextStyle: .title2, options: [:])
        content.addArrangedSubview(heading)
        if next == .settings {
            if let view = settings?() {
                content.addArrangedSubview(view)
                view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
                view.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor, constant: -16).isActive = true
            }
            return
        }
        if next == .home {
            let remove = CommandButton("Remove selected") { [weak self] in self?.removeSelected() }
            removeButton = remove
            remove.isEnabled = !selectedInputs.isEmpty
            content.addArrangedSubview(NSStackView(views: [button("Choose files…", "open"), button("Paste", "paste"), remove]))
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        content.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalTo: panel.contentView!.heightAnchor, multiplier: next == .jobs ? 0.30 : 0.39).isActive = true
        if numberOfRows(in: table) == 0 {
            let empty = NSTextField(labelWithString: ["Drop files or folders here", "Published outputs appear here", jobs.isBusy ? "Job in progress" : "No jobs yet"][next.rawValue])
            empty.font = .preferredFont(forTextStyle: .body, options: [:])
            empty.textColor = .secondaryLabelColor
            empty.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(empty)
            NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
                                         empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)])
        }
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
            run.bezelColor = accent
            let wheel = button("Open wheel", "wheel")
            wheelButton = wheel
            menu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let operations = NSStackView(views: [menu, run, wheel])
            content.addArrangedSubview(operations)
            operations.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor).isActive = true
            availability.font = .preferredFont(forTextStyle: .callout, options: [:])
            availability.textColor = .secondaryLabelColor
            content.addArrangedSubview(availability)
            let name = NSTextField(labelWithString: "")
            name.lineBreakMode = .byTruncatingMiddle
            let row = NSStackView(views: [button("Recent results", "recent"), name])
            recentName = name
            recentRow = row
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor).isActive = true
            updateRecentOutput()
            updateChoices()
        case .recent:
            resultsButtons = [button("Reveal", "reveal"), button("Open", "open-result")]
            content.addArrangedSubview(NSStackView(views: resultsButtons + [button("Clear history", "clear-history")]))
            updateDetails()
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
            resultsButtons = [button("Reveal outputs", "reveal"), button("Open", "open-result")]
            let retry = CommandButton("Retry unfinished") { [weak self] in
                guard let self, self.jobs.completed.indices.contains(self.table.selectedRow) else { return }
                do { try self.jobs.retry(self.jobs.completed[self.table.selectedRow], at: NSEvent.mouseLocation); self.refresh() }
                catch { NSApp.presentError(error) }
            }
            retryButton = retry
            let cancel = button("Cancel active job", "cancel")
            cancel.isEnabled = jobs.isBusy
            content.addArrangedSubview(NSStackView(views: resultsButtons + [retry, cancel]))
            updateDetails()
        case .settings: break
        }
    }

    private func button(_ title: String, _ id: String) -> NSButton {
        let control = CommandButton(title) { [weak self] in
            guard let self else { return }
            if id == "open-result" {
                for url in self.resultURLs where Self.canOpenResult(url) {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path) }
                    else if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
                        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
            } else {
                self.perform?(id, id == "reveal" ? self.resultURLs : self.inputs)
            }
        }
        MacShortcuts.current?.bindTooltip(to: control, for: id)
        return control
    }

    private var resultURLs: [URL] {
        let indices = table.selectedRowIndexes
        let paths = page == .jobs
            ? indices.flatMap { jobs.completed.indices.contains($0) ? jobs.completed[$0].outputs : [] }
            : indices.compactMap { state.value.recent.indices.contains($0) ? URL(fileURLWithPath: state.value.recent[$0].path) : nil }
        return paths.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func canOpenResult(_ url: URL) -> Bool {
        let properties = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
        guard properties?.isSymbolicLink == false, properties?.isPackage != true else { return false }
        return properties?.isDirectory == true || ["pdf", "jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased())
    }

    func updateRecentOutput() {
        let path = state.value.recent.first?.path
        recentRow?.isHidden = path == nil
        recentName?.stringValue = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        recentName?.toolTip = path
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
        wheelButton?.isEnabled = !selection.isEmpty
        removeButton?.isEnabled = !selection.isEmpty
        menu.isEnabled = menu.numberOfItems > 0
        let actionsOnly = !selection.isEmpty && menu.itemArray.allSatisfy { ($0.representedObject as? String)?.hasPrefix("action.") == true }
        availability.stringValue = actionsOnly ? "File actions available. No conversion or tools for this selection." : ""
        availability.isHidden = !actionsOnly
    }

    private func updateDetails() {
        let index = table.selectedRow
        let outputs = resultURLs
        if resultsButtons.count == 2 {
            resultsButtons[0].isEnabled = !outputs.isEmpty
            resultsButtons[1].isEnabled = !outputs.isEmpty && outputs.allSatisfy(Self.canOpenResult)
        }
        retryButton?.isEnabled = jobs.completed.indices.contains(index) && jobs.canRetry(jobs.completed[index])
        jobDetails?.string = jobs.completed.indices.contains(index) ? jobs.completed[index].detail : ""
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !restoring else { return }
        if page == .home { selectedInputs = selection; updateChoices() }
        if page == .jobs || page == .recent { updateDetails() }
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
            let url = urls[row]
            let name = NSTextField(labelWithString: url.lastPathComponent)
            name.font = .preferredFont(forTextStyle: .body, options: [:])
            name.lineBreakMode = .byTruncatingMiddle
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
            icon.setAccessibilityElement(false)
            icon.widthAnchor.constraint(equalToConstant: 19).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 19).isActive = true
            let row = NSStackView(views: [icon, name])
            row.spacing = 8
            row.toolTip = url.path
            return row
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
