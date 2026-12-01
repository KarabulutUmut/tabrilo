import AppKit
import CoreGraphics
import PDFKit

@MainActor
final class PageEditor: ToolWindow, NSTableViewDataSource, NSTableViewDelegate {
    let id: String, urls: [URL], destination: URL?, submit: EditorSubmit
    private let discardInitial = NSButton(checkboxWithTitle:"Allow removal of the document opening destination",target:nil,action:nil)
    private let table = NSTableView(), preview = NSImageView(), controls = NSStackView()
    private let mode = NSPopUpButton(), format = NSPopUpButton(), orientation = NSPopUpButton(), fit = NSPopUpButton()
    private let value = NSTextField(string:""), author = NSTextField(string:""), dpi = NSTextField(string:"150")
    private let board = PageBoard()
    private var usesBoard: Bool { ["pdf.organize", "pdf.merge", "image.pdf"].contains(id) }
    private var selection: IndexSet { usesBoard ? board.selectedPages : table.selectedRowIndexes }
    private var editingButtons = [String: NSButton]()
    private var pages = [PageChoice]()
    private struct Arrangement { let pages: [PageChoice]; let selection: IndexSet }
    private var undo = [Arrangement](), redo = [Arrangement]()
    private var loadTask: Task<Void,Never>?, loaded = false
    private var pdfInputs: PDFWork.Inputs
    private var thumbnails = NSCache<NSString,NSImage>(), thumbnailJobs = [Int:Task<Void,Never>]()
    private let titleForID: [String:String] = ["pdf.split":"Split PDF","pdf.organize":"Organize pages","pdf.merge":"Merge PDFs","pdf.images":"Export pages","pdf.metadata":"PDF properties","image.pdf":"Images to PDF","pdf.optimize":"Compress PDF","qr.pages":"Scan PDF pages"]
    init(id: String, urls: [URL], destination: URL?, submit: @escaping EditorSubmit, pdfInputs: PDFWork.Inputs = .init()) {
        self.pdfInputs = pdfInputs
        self.id = id; self.urls = urls; self.destination = destination; self.submit = submit
        super.init((titleForID[id] ?? "Pages")+" · "+urls[0].lastPathComponent)
        thumbnails.countLimit = 64
    }
    required init?(coder: NSCoder) { nil }
    func start() {
        controls.orientation = .vertical
        controls.alignment = .leading
        if usesBoard {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .bezelBorder
            scroll.documentView = board.view
            board.view.autoresizingMask = [.width]
            board.onSelection = { [weak self] in self?.updateControls() }
            board.onMove = { [weak self] rows, index in self?.move(rows, before: index) }
            board.view.onCommand = { [weak self] in self?.edit($0) }
            board.thumbnail = { [weak self] choice in
                guard let self else { return nil }
                let imageMode = self.id == "image.pdf", input = self.pdfInputs[choice.source]
                return { try Self.bitmap(choice, image: imageMode, input: input, edge: 236) }
            }
            flexible(scroll)
        } else {
            let name = NSTableColumn(identifier:.init("page")); name.title = "Page order"
            table.addTableColumn(name); table.headerView = nil; table.rowHeight = 52; table.dataSource = self; table.delegate = self
            table.allowsMultipleSelection = true; table.setAccessibilityLabel("Pages")
            let list = NSScrollView(); list.documentView = table; list.hasVerticalScroller = true
            let content = NSStackView(views:[list,preview]); content.alignment = .centerY
            list.widthAnchor.constraint(equalTo:content.widthAnchor,multiplier:0.45).isActive = true
            list.heightAnchor.constraint(equalTo:content.heightAnchor).isActive = true
            preview.heightAnchor.constraint(equalTo:content.heightAnchor).isActive = true
            preview.imageScaling = .scaleProportionallyUpOrDown; preview.setAccessibilityLabel("Selected page preview")
            flexible(content)
        }
        root.addArrangedSubview(controls)
        if usesBoard {
            let row = NSStackView()
            let reorder = [("Up", "Earlier"), ("Down", "Later"), ("Duplicate", "Duplicate"),
                           ("Remove", "Remove"), ("Insert…", "Insert…")]
            let actions = id == "image.pdf" ? reorder : reorder + [("Rotate", "Rotate 90°")]
            for (command, label) in actions + [("Undo", "Undo"), ("Redo", "Redo")] {
                let button = EditorButton(label) { [weak self] in self?.edit(command) }
                editingButtons[command] = button
                if ["Undo", "Redo"].contains(command) { footer.addArrangedSubview(button) }
                else { row.addArrangedSubview(button) }
            }
            editingButtons["Up"]?.toolTip = "Move the selected pages earlier (⌥←)"
            editingButtons["Down"]?.toolTip = "Move the selected pages later (⌥→)"
            editingButtons["Remove"]?.toolTip = "Remove selected pages (Delete)"
            MacShortcuts.current?.bindTooltip(to: editingButtons["Undo"], for: "undo")
            MacShortcuts.current?.bindTooltip(to: editingButtons["Redo"], for: "redo")
            controls.addArrangedSubview(row)
            updateControls()
        }
        if ["pdf.split","pdf.organize","pdf.merge"].contains(id) { controls.addArrangedSubview(discardInitial) }
        if id == "pdf.split" {
            mode.addItems(withTitles:["One file per page","Explicit groups"])
            add("Split",mode); value.placeholderString = "1-3,5 | 4,6"; add("Groups",value)
        } else if ["pdf.images","qr.pages"].contains(id) {
            mode.addItems(withTitles:["All pages","Current page","Selected pages","Page range"]); add("Pages",mode)
            value.placeholderString = "1,3-5"; add("Range",value)
            if id == "pdf.images" {
                format.addItems(withTitles:["PNG","JPEG"]); add("Format",format); add("DPI (36–600)",dpi)
            }
        } else if id == "pdf.metadata" {
            root.addArrangedSubview(NSTextField(wrappingLabelWithString:"Rewrites document properties. Leave both fields empty to remove Info and XMP. Comments and page content remain."))
            add("New title",value); add("New author",author)
        } else if id == "pdf.optimize" {
            mode.addItems(withTitles:["Conservative","Lossy image optimization (JPEG 80)"]); add("Compression",mode)
        } else if id == "image.pdf" {
            format.addItems(withTitles:["A4","US Letter","Square"]); orientation.addItems(withTitles:["Portrait","Landscape"])
            fit.addItems(withTitles:["Fit","Fill and crop"]); value.stringValue = "24"
            let row = NSStackView(views:[format,orientation,fit,NSTextField(labelWithString:"Margin (pt)"),value])
            format.setAccessibilityLabel("Page size"); orientation.setAccessibilityLabel("Orientation"); fit.setAccessibilityLabel("Fit mode"); value.setAccessibilityLabel("Page margin")
            controls.addArrangedSubview(row)
        }
        if id == "pdf.images" {
            footer.addArrangedSubview(EditorButton("Scan QR pages…") { [weak self] in
                guard let self else { return }; PageEditor(id:"qr.pages",urls:urls,destination:destination,submit:submit,pdfInputs:pdfInputs).start()
            })
            footer.addArrangedSubview(EditorButton("Compression options…") { [weak self] in
                guard let self else { return }; PageEditor(id:"pdf.optimize",urls:urls,destination:destination,submit:submit,pdfInputs:pdfInputs).start()
            })
        }
        footer.addArrangedSubview(EditorButton(id == "qr.pages" ? "Scan" : "Export"){ [weak self] in self?.export() })
        finish()
        load(urls,initial:true)
        onClose = { [weak self] in
            self?.loadTask?.cancel()
            self?.board.stop()
            self?.thumbnailJobs.values.forEach { $0.cancel() }
            self?.pdfInputs = PDFWork.Inputs()
        }
    }
    private func add(_ label: String,_ view: NSView) {
        view.setAccessibilityLabel(label); controls.addArrangedSubview(NSStackView(views:[NSTextField(labelWithString:label),view]))
        if view is NSTextField { view.widthAnchor.constraint(equalToConstant:210).isActive = true }
    }
    private func load(_ sources: [URL], initial: Bool) {
        let imageMode = id == "image.pdf", metadata = id == "pdf.metadata"
        loaded = false; updateControls(); feedback.stringValue = "Reading pages…"
        let existing = pdfInputs
        let work = Task.detached { () throws -> ([PageChoice],String,PDFWork.Inputs) in
            var inputs = existing
            var result = [PageChoice]()
            for source in sources {
                try Task.checkCancellation()
                let count: Int
                if imageMode { _ = try MacExports.source(source); count = 1 }
                else {
                    count = try inputs.capture(source).checkedDocument().pageCount
                }
                guard result.count+count <= 2000 else { throw FileProblem("Page selection exceeds 2,000.") }
                result += (1...count).map { PageChoice(source:source,page:$0) }
            }
            let details: String
            if metadata, let input = inputs[sources[0]] { details = try MacExports.pdfInformation(input.url) }
            else { details = "\(result.count) pages" }
            return (result,details,inputs)
        }
        loadTask = Task { [weak self] in
            do {
                let (choices,details,inputs) = try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
                guard !Task.isCancelled, let self else { return }
                guard pages.count + choices.count <= 2000 else { throw FileProblem("Page selection exceeds 2,000.") }
                if !initial { record() }
                let index = initial ? 0 : (selection.last.map { $0 + 1 } ?? pages.count)
                pdfInputs = inputs
                pages.insert(contentsOf:choices,at:index); loaded = true
                reload(initial ? IndexSet(integer: 0) : IndexSet(integersIn: index..<(index + choices.count)))
                if !usesBoard { feedback.stringValue = details }
            } catch { if !Task.isCancelled { self?.loaded = self?.pages.isEmpty == false; self?.updateControls(); self?.feedback.stringValue = error.localizedDescription } }
        }
    }
    private var arrangement: Arrangement { Arrangement(pages: pages, selection: selection) }

    private func record() {
        undo.append(arrangement)
        if undo.count > 32 { undo.removeFirst() }
        redo.removeAll()
    }

    private func updateControls() {
        guard usesBoard else { return }
        let selected = selection
        for button in editingButtons.values { button.isEnabled = loaded }
        editingButtons["Up"]?.isEnabled = loaded && (selected.first ?? 0) > 0
        editingButtons["Down"]?.isEnabled = loaded && (selected.last ?? pages.count) < pages.count - 1
        editingButtons["Duplicate"]?.isEnabled = loaded && !selected.isEmpty && selected.count + pages.count <= 2000
        editingButtons["Remove"]?.isEnabled = loaded && !selected.isEmpty && selected.count < pages.count
        editingButtons["Rotate"]?.isEnabled = loaded && !selected.isEmpty
        editingButtons["Undo"]?.isEnabled = loaded && !undo.isEmpty
        editingButtons["Redo"]?.isEnabled = loaded && !redo.isEmpty
        if loaded { feedback.stringValue = "\(pages.count) pages · \(selected.count) selected" }
    }
    override func canPerformEditorCommand(_ id: String) -> Bool {
        usesBoard && loaded && ((id == "undo" && !undo.isEmpty) || (id == "redo" && !redo.isEmpty))
    }
    override func performEditorCommand(_ id: String) -> Bool {
        guard usesBoard, ["undo", "redo"].contains(id) else { return false }
        edit(id == "undo" ? "Undo" : "Redo")
        return true
    }
    private func move(_ indices: IndexSet, before destination: Int) {
        guard loaded, let last = indices.last, last < pages.count, (0...pages.count).contains(destination) else { return }
        let insertion = destination - indices.count(in: 0..<destination)
        var reordered = pages
        let moving = indices.map { pages[$0] }
        for index in indices.reversed() { reordered.remove(at: index) }
        reordered.insert(contentsOf: moving, at: insertion)
        guard reordered != pages else { return }
        record()
        pages = reordered
        reload(IndexSet(integersIn: insertion..<(insertion + moving.count)))
    }
    private func reload(_ selection: IndexSet) {
        if usesBoard { board.display(pages, selection: selection); return }
        thumbnailJobs.values.forEach { $0.cancel() }; thumbnailJobs.removeAll()
        table.reloadData(); table.selectRowIndexes(selection,byExtendingSelection:false)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = pages[row], label = NSTextField(labelWithString:"\(p.source.lastPathComponent)\nPage \(p.page) · \(p.rotation)°")
        label.lineBreakMode = .byTruncatingMiddle
        let icon = NSImageView(); icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant:42).isActive = true
        let key = "\(p.source.path)@\(p.page):\(p.rotation)" as NSString
        icon.image = thumbnails.object(forKey:key)
        if icon.image == nil && thumbnailJobs.count < 12 {
            let imageMode = id == "image.pdf", input = pdfInputs[p.source]
            thumbnailJobs[row] = Task { [weak self, weak icon] in
                let job = Task.detached(priority:.utility) { try Self.bitmap(p,image:imageMode,input:input,edge:80) }
                let bitmap = try? await withTaskCancellationHandler(operation:{try await job.value},onCancel:{job.cancel()})
                guard !Task.isCancelled, let self else { return }
                thumbnailJobs[row] = nil
                if let bitmap {
                    let thumb = NSImage(cgImage:bitmap,size:.zero); thumbnails.setObject(thumb,forKey:key); icon?.image = thumb
                }
            }
        }
        return NSStackView(views:[icon,label])
    }
    nonisolated private static func bitmap(_ p: PageChoice,image: Bool,input: PDFWork.InputSnapshot?,edge: Int) throws -> CGImage {
        if image { return try MacExports.image(p.source,maxEdge:edge) }
        guard let input else { throw FileProblem("Missing private PDF input.") }
        defer { withExtendedLifetime(input) {} }
        try Task.checkCancellation()
        guard let doc = PDFDocument(url:input.url), let page = doc.page(at:p.page-1), let raw = page.pageRef else { throw FileProblem("Missing PDF page.") }
        let geometry = try PDFWork.pageGeometry(raw)
        let longest = max(geometry.logical.width,geometry.logical.height)*geometry.userUnit
        let dpi = min(150,CGFloat(edge)*72/max(1,longest))
        let bitmap = try PDFWork.pageBitmap(page,dpi:dpi)
        if p.rotation == 0 { return bitmap }
        var recipe = ImageRecipe(); recipe.turns = p.rotation/90; return try recipe.render(bitmap)
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        previewTask?.cancel(); guard pages.indices.contains(table.selectedRow) else { preview.image = nil; return }
        let p = pages[table.selectedRow], imageMode = id == "image.pdf"
        let input = pdfInputs[p.source]
        let work = Task.detached { try Self.bitmap(p,image:imageMode,input:input,edge:800) }
        previewTask = Task { [weak self] in
            let bitmap = try? await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
            if let bitmap, !Task.isCancelled { self?.preview.image = NSImage(cgImage:bitmap,size:.zero) }
        }
    }
    private func edit(_ command: String) {
        guard loaded else { return }
        let selected = selection
        if command == "Insert…" {
            let picker = NSOpenPanel(); picker.allowsMultipleSelection = true; picker.canChooseDirectories = false
            if picker.runModal() == .OK { load(picker.urls,initial:false) }; return
        }
        if command == "Undo" || command == "Redo" {
            let prior: Arrangement
            if command == "Undo", let saved = undo.popLast() { redo.append(arrangement); prior = saved }
            else if command == "Redo", let saved = redo.popLast() { undo.append(arrangement); prior = saved }
            else { return }
            pages = prior.pages
            reload(prior.selection)
            return
        }
        guard let first = selected.first, let last = selected.last else { return }
        if command == "Remove" && selected.count == pages.count || command == "Duplicate" && selected.count + pages.count > 2000 { return }
        if command == "Up" && first == 0 || command == "Down" && last == pages.count-1 { return }
        record()
        var newSelection = selected
        switch command {
        case "Up": for i in selected { pages.swapAt(i,i-1) }; newSelection = IndexSet(selected.map{$0-1})
        case "Down": for i in selected.reversed() { pages.swapAt(i,i+1) }; newSelection = IndexSet(selected.map{$0+1})
        case "Duplicate": pages.insert(contentsOf:selected.map{pages[$0]},at:last+1); newSelection = IndexSet(integersIn:last+1..<last+1+selected.count)
        case "Remove": for i in selected.reversed() { pages.remove(at:i) }; newSelection = IndexSet(integer:min(first,pages.count-1))
        case "Rotate": for i in selected { pages[i].rotation = (pages[i].rotation+90)%360 }
        default: return
        }
        reload(newSelection)
    }
    nonisolated static func ranges(_ text: String, max: Int) throws -> [[Int]] {
        var groups = [[Int]](), total = 0
        for group in text.split(separator:"|",omittingEmptySubsequences:false) {
            var pages = [Int]()
            for piece in group.split(separator:",",omittingEmptySubsequences:false) {
                let n = piece.split(separator:"-",omittingEmptySubsequences:false).map {Int($0.trimmingCharacters(in:.whitespaces))}
                guard (1...2).contains(n.count), let a = n.first ?? nil, let b = n.last ?? nil, a > 0, b >= a, b <= max,
                      b-a+1 <= 2000-total else { throw FileProblem("Use page numbers and inclusive ranges, with | between groups.") }
                pages += Array(a...b); total += b-a+1
            }
            guard !pages.isEmpty else { throw FileProblem("Empty page group.") }; groups.append(pages)
        }
        return groups
    }
    private func export() {
        guard loaded, let first = pages.first else { return }
        let choices = pages, source = first.source
        var dir = destination
        if dir == nil && (Set(choices.map { $0.source.deletingLastPathComponent() }).count > 1 || !FileManager.default.isWritableFile(atPath:source.deletingLastPathComponent().path)) {
            let picker = NSOpenPanel(); picker.canChooseDirectories = true; picker.canChooseFiles = false
            guard picker.runModal() == .OK, let chosen = picker.url else { return }; dir = chosen
        }
        let parent = dir, operation = id, inputs = pdfInputs
        do {
            switch id {
            case "image.pdf":
                var options = ImagePDF()
                options.page = [CGSize(width:595.28,height:841.89),CGSize(width:612,height:792),CGSize(width:600,height:600)][format.indexOfSelectedItem]
                if orientation.indexOfSelectedItem == 1 { options.page = CGSize(width:options.page.height,height:options.page.width) }
                guard let margin = Double(value.stringValue), margin.isFinite, margin >= 0 else { throw FileProblem("Invalid margin.") }
                options.margin = margin; options.fill = fit.indexOfSelectedItem == 1
                let settings = options
                submit("Images to PDF", nil){ [try ImagePDF.write(choices.map(\.source),destination:parent,options:settings)] }
            case "pdf.metadata","pdf.optimize":
                let mode: PDFWork.Rewrite = id == "pdf.metadata" ? .metadata(title:String(value.stringValue.prefix(1024)),author:String(author.stringValue.prefix(1024))) : .compress(lossy:self.mode.indexOfSelectedItem == 1)
                submit(id == "pdf.optimize" ? "Compress PDF" : "Rewrite PDF properties", id == "pdf.optimize" ? inputs[source]?.url ?? source : nil){ try PDFWork.rewrite(source,destination:parent,mode:mode,inputs:inputs).map {[$0]} ?? [] }
            case "pdf.images","qr.pages":
                let numbers: [Int]
                switch mode.indexOfSelectedItem {
                case 0: numbers = choices.map(\.page)
                case 1: numbers = table.selectedRow >= 0 ? [choices[table.selectedRow].page] : []
                case 2: numbers = table.selectedRowIndexes.map {choices[$0].page}
                default: numbers = try Self.ranges(value.stringValue,max:choices.count).flatMap{$0}
                }
                guard !numbers.isEmpty else { throw FileProblem("Select a page first.") }
                if operation == "qr.pages" { NativeEditors.scan([source],pages:numbers,inputs:inputs,submit:submit) }
                else {
                    let resolution = dpi.doubleValue, jpg = format.indexOfSelectedItem == 1
                    submit("Export pages", nil){ [try PDFWork.exportImages(source,destination:parent,pages:numbers,dpi:resolution,jpg:jpg,inputs:inputs)] }
                }
            default:
                let groups: [[PageChoice]]
                if id == "pdf.split" { groups = mode.indexOfSelectedItem == 0 ? choices.map {[$0]} : try Self.ranges(value.stringValue,max:choices.count).map { group in group.map {choices[$0-1]} } }
                else { groups = [choices] }
                let stem = source.deletingPathExtension().lastPathComponent + (id == "pdf.split" ? " split" : id == "pdf.merge" ? " merged" : " organized")
                let allow = discardInitial.state == .on
                submit("Write PDF pages", nil){ [try PDFWork.assemble(groups,destination:parent,stem:stem,discardInitialView:allow,inputs:inputs)] }
            }
        } catch { feedback.stringValue = error.localizedDescription }
    }
}
