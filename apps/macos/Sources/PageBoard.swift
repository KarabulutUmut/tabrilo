import AppKit

/// The organizer holds page references. Only visible collection items request a thumbnail.
@MainActor
final class PageCollection: NSCollectionView {
    var onCommand: ((String) -> Void)?
    var selectedPages: IndexSet { IndexSet(selectionIndexPaths.map(\.item)) }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .option && [123, 124].contains(event.keyCode) {
            onCommand?(event.keyCode == 123 ? "Up" : "Down")
        } else if flags.isEmpty && [51, 117].contains(event.keyCode) {
            onCommand?("Remove")
        } else { super.keyDown(with: event) }
    }
}

@MainActor
final class PageBoard: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let view = PageCollection()
    private static let cellID = NSUserInterfaceItemIdentifier("page-thumbnail")
    private static let dragType = NSPasteboard.PasteboardType("app.tabrilo.page-index")
    private let queue = OperationQueue()
    private let cache = NSCache<NSString, NSImage>()
    private var pages = [PageChoice]()
    private var dragged = IndexSet()
    private var selectionObservation: NSKeyValueObservation?
    var thumbnail: ((PageChoice) -> (@Sendable () throws -> CGImage)?)?
    var onSelection: (() -> Void)?
    var onMove: ((IndexSet, Int) -> Void)?

    override init() {
        super.init()
        let flow = NSCollectionViewFlowLayout()
        flow.itemSize = NSSize(width: 142, height: 164)
        flow.minimumInteritemSpacing = 8
        flow.minimumLineSpacing = 12
        flow.sectionInset = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        view.collectionViewLayout = flow
        view.dataSource = self
        view.delegate = self
        selectionObservation = view.observe(\.selectionIndexPaths) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onSelection?() }
        }
        view.isSelectable = true
        view.allowsMultipleSelection = true
        view.backgroundColors = [.underPageBackgroundColor]
        view.setAccessibilityLabel("Page order")
        view.setAccessibilityHelp("Select pages with Shift or Command. Drag to reorder, or press Option–Left or Option–Right.")
        view.register(PageCell.self, forItemWithIdentifier: Self.cellID)
        view.registerForDraggedTypes([Self.dragType])
        view.setDraggingSourceOperationMask(.move, forLocal: true)
        view.setDraggingSourceOperationMask([], forLocal: false)
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        cache.countLimit = 64
        cache.totalCostLimit = 20 * 1024 * 1024
    }
    var selectedPages: IndexSet { view.selectedPages }

    func display(_ pages: [PageChoice], selection: IndexSet) {
        dragged.removeAll()
        queue.cancelAllOperations()
        self.pages = pages
        view.reloadData()
        let paths = Set(selection.map { IndexPath(item: $0, section: 0) })
        view.selectionIndexPaths = paths
        if let first = paths.min() { view.scrollToItems(at: [first], scrollPosition: .nearestVerticalEdge) }
        onSelection?()
    }

    func stop() { queue.cancelAllOperations() }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { pages.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: Self.cellID, for: path) as! PageCell
        let page = pages[path.item]
        let key = "\(page.source.path)@\(page.page):\(page.rotation)"
        let available = cache.object(forKey: key as NSString)
        cell.configure(page, position: path.item + 1, image: available)
        if available == nil, let render = thumbnail?(page) {
            let ticket = cell.ticket
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak operation, weak self, weak cell] in
                guard operation?.isCancelled == false else { return }
                let bitmap = autoreleasepool { try? render() }
                guard operation?.isCancelled == false, let bitmap else { return }
                DispatchQueue.main.async {
                    guard let self, let cell, cell.ticket == ticket else { return }
                    let image = NSImage(cgImage: bitmap, size: .zero)
                    self.cache.setObject(image, forKey: key as NSString, cost: bitmap.bytesPerRow * bitmap.height)
                    cell.imageView?.image = image
                }
            }
            cell.pending = operation
            queue.addOperation(operation)
        }
        return cell
    }
    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) { (item as? PageCell)?.stop() }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(path.item), forType: Self.dragType)
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt paths: Set<IndexPath>) {
        dragged = IndexSet(paths.map(\.item))
    }
    func collectionView(_ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
                        proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard info.draggingSource as? PageCollection === view, !dragged.isEmpty else { return [] }
        operation.pointee = .before
        return .move
    }
    func collectionView(_ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
                        indexPath path: IndexPath, dropOperation operation: NSCollectionView.DropOperation) -> Bool {
        guard info.draggingSource as? PageCollection === view, !dragged.isEmpty,
              path.section == 0, (0...pages.count).contains(path.item) else { return false }
        onMove?(dragged, path.item)
        return true
    }
}

@MainActor
private final class PageCell: NSCollectionViewItem {
    private let position = NSTextField(labelWithString: ""), source = NSTextField(labelWithString: "")
    var pending: Operation?
    private(set) var ticket = UUID()
    override var isSelected: Bool { didSet { if isViewLoaded { updateSelection() } } }
    override func loadView() {
        view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityElement(false)
        let stack = NSStackView(views: [image, position, source])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -7),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -7),
            image.widthAnchor.constraint(equalTo: stack.widthAnchor),
            source.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor)
        ])
        image.setContentHuggingPriority(.defaultLow, for: .vertical)
        image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        position.font = .preferredFont(forTextStyle: .headline)
        source.font = .preferredFont(forTextStyle: .caption1)
        source.lineBreakMode = .byTruncatingMiddle
        source.maximumNumberOfLines = 1
        self.imageView = image
    }
    func configure(_ page: PageChoice, position index: Int, image: NSImage?) {
        _ = view
        stop()
        position.stringValue = "Page \(index)"
        source.stringValue = "\(page.source.lastPathComponent) · \(page.page)"
        let description = "\(position.stringValue), \(page.source.lastPathComponent), original page \(page.page), \(page.rotation) degrees"
        view.toolTip = description
        view.setAccessibilityLabel(description)
        imageView?.image = image
        updateSelection()
    }
    private func updateSelection() {
        view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.cgColor : NSColor.controlBackgroundColor.cgColor
        view.layer?.borderColor = isSelected ? NSColor.keyboardFocusIndicatorColor.cgColor : NSColor.separatorColor.cgColor
        view.layer?.borderWidth = isSelected ? 2 : 1
        position.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        source.textColor = isSelected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
    func stop() { pending?.cancel(); pending = nil; ticket = UUID() }
    override func prepareForReuse() { super.prepareForReuse(); stop(); imageView?.image = nil }
}
