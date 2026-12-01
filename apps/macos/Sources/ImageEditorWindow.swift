import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
private final class EditorControlsDocument: NSView { override var isFlipped: Bool { true } }

@MainActor
private final class ImageCanvas: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var recipe = ImageRecipe() { didSet { needsDisplay = true } }
    var authoring = true, drawCrop = false
    var selected: Int? { didSet { needsDisplay = true } }
    var tool: MarkTool = .select
    var label = "Text", aspect: CGFloat = 0
    var onChange: ((ImageRecipe,Int?)->Void)?
    var onDelete: (() -> Void)?
    var zoom: CGFloat = 1 { didSet { offset = .zero; needsDisplay = true } }
    private var offset = CGPoint.zero
    private var origin = CGPoint.zero, start: ImageRecipe?, resizing = false, moving = false
    override var acceptsFirstResponder: Bool { true }
    var picture: CGRect {
        guard let image else { return .zero }
        let scale = min(bounds.width/CGFloat(image.width),bounds.height/CGFloat(image.height))*zoom
        let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
        return CGRect(x:bounds.midX-w/2+offset.x,y:bounds.midY-h/2+offset.y,width:w,height:h)
    }
    override func scrollWheel(with event: NSEvent) {
        guard zoom > 1 else { super.scrollWheel(with:event); return }
        let dx = max(0,(picture.width-bounds.width)/2), dy = max(0,(picture.height-bounds.height)/2)
        offset.x = max(-dx,min(dx,offset.x+event.scrollingDeltaX))
        offset.y = max(-dy,min(dy,offset.y-event.scrollingDeltaY))
        needsDisplay = true
    }
    func scaled(_ r: CGRect) -> CGRect {
        let p = picture
        return CGRect(x:p.minX+r.minX*p.width,y:p.minY+r.minY*p.height,width:r.width*p.width,height:r.height*p.height)
    }
    func location(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow,from:nil), r = picture
        return CGPoint(x:max(0,min(1,(p.x-r.minX)/r.width)),y:max(0,min(1,(p.y-r.minY)/r.height)))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill(); bounds.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.draw(image,in:picture)
        guard authoring else { return }
        for (index,item) in recipe.marks.enumerated() {
            let box = scaled(item.rect)
            if item.tool == .redact { NSColor.black.setFill(); box.fill() }
            else {
                NSColor.systemRed.setStroke()
                let path = NSBezierPath(); path.lineWidth = 2
                switch item.tool {
                case .ellipse: path.appendOval(in:box)
                case .arrow,.pen:
                    for (i,p) in item.points.enumerated() {
                        let pt = NSPoint(x:picture.minX+p.x*picture.width,y:picture.minY+p.y*picture.height)
                        if i == 0 { path.move(to:pt) } else { path.line(to:pt) }
                    }
                case .text:
                    (item.text as NSString).draw(in:box,withAttributes:[.font:NSFont.systemFont(ofSize:min(80,max(8,box.height*0.7))),.foregroundColor:NSColor.systemRed])
                default: path.appendRect(box)
                }
                path.stroke()
            }
            if selected == index { handle(box) }
        }
        if drawCrop || recipe.crop != CGRect(x:0,y:0,width:1,height:1) { handle(scaled(recipe.crop)) }
    }
    func handle(_ box: CGRect) {
        NSColor.white.setStroke(); let line = NSBezierPath(rect:box); line.lineWidth = 3; line.stroke()
        NSColor.controlAccentColor.setStroke(); line.lineWidth = 1; line.stroke()
        NSColor.controlAccentColor.setFill(); NSRect(x:box.maxX-4,y:box.maxY-4,width:8,height:8).fill()
    }
    override func mouseDown(with event: NSEvent) {
        guard authoring, picture.contains(convert(event.locationInWindow,from:nil)), image != nil else { return }
        window?.makeFirstResponder(self)
        start = recipe; origin = location(event); resizing = false; moving = false
        let point = convert(event.locationInWindow,from:nil)
        if tool == .select {
            selected = recipe.marks.indices.reversed().first(where:{ scaled(recipe.marks[$0].rect).insetBy(dx:-6,dy:-6).contains(point) })
        }
        let box: CGRect?
        if tool == .crop { box = recipe.crop == CGRect(x:0,y:0,width:1,height:1) ? nil : scaled(recipe.crop) }
        else if tool == .select, let selected { box = scaled(recipe.marks[selected].rect) } else { box = nil }
        if let box {
            resizing = hypot(point.x-box.maxX,point.y-box.maxY) <= 13
            moving = !resizing && box.contains(point)
        }
        if tool != .select && tool != .crop {
            guard recipe.marks.count < 256 else { start = nil; return }
            recipe.marks.append(ImageMark(tool:tool,points:[origin,origin],text:String(label.prefix(500))))
            selected = recipe.marks.count-1
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = location(event); var dx = p.x-origin.x, dy = p.y-origin.y
        let mark = selected.flatMap { start.marks.indices.contains($0) ? start.marks[$0] : nil }
        let old = tool == .crop ? start.crop : mark?.rect ?? .zero
        if moving {
            dx = min(1-old.maxX,max(-old.minX,dx)); dy = min(1-old.maxY,max(-old.minY,dy))
            if tool == .crop { recipe.crop = old.offsetBy(dx:dx,dy:dy) }
            else if let selected, let mark { recipe.marks[selected].points = mark.points.map { CGPoint(x:$0.x+dx,y:$0.y+dy) } }
        } else if resizing || tool == .crop {
            let a = resizing ? CGPoint(x:old.minX,y:old.minY) : origin
            var x = p.x-a.x, y = p.y-a.y
            if tool == .crop && aspect > 0 {
                let ratio = aspect * picture.height/picture.width
                if abs(x/ratio) > abs(y) { x = (x<0 ? -1:1)*abs(y)*ratio } else { y = (y<0 ? -1:1)*abs(x)/ratio }
            }
            let r = CGRect(x:min(a.x,a.x+x),y:min(a.y,a.y+y),width:abs(x),height:abs(y))
            if tool == .crop { recipe.crop = r }
            else if let selected, let mark {
                recipe.marks[selected].points = mark.points.map { pt in
                    CGPoint(x:r.minX+(pt.x-old.minX)/max(0.00001,old.width)*r.width,
                            y:r.minY+(pt.y-old.minY)/max(0.00001,old.height)*r.height)
                }
            }
        } else if tool != .select, let selected {
            if tool == .pen && recipe.marks[selected].points.count < 4096 { recipe.marks[selected].points.append(p) }
            else if tool != .pen { recipe.marks[selected].points = [origin,p] }
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        if recipe.crop.width <= 0 || recipe.crop.height <= 0 { recipe.crop = start.crop }
        if tool != .crop && tool != .select, let i = selected, recipe.marks.indices.contains(i),
           recipe.marks[i].rect.width+recipe.marks[i].rect.height < 0.001 { recipe = start; selected = nil }
        if let i = selected, recipe.marks.indices.contains(i), recipe.marks[i].tool == .redact,
           recipe.marks[i].rect.isEmpty {
            recipe = start
            selected = start.marks.indices.contains(i) ? i : nil
        }
        self.start = nil; onChange?(recipe,selected)
    }
    override func keyDown(with event: NSEvent) {
        if [51,117].contains(event.keyCode) { onDelete?() } else { super.keyDown(with:event) }
    }
}

@MainActor
final class ImageEditorWindow: ToolWindow {
    let id: String, source: URL, destination: URL?, submit: EditorSubmit
    private let canvas = ImageCanvas(), controls = NSStackView(), choice = NSPopUpButton(), ratio = NSPopUpButton()
    private let comparison = NSSegmentedControl(labels:["Canvas","Result","Original"],trackingMode:.selectOne,target:nil,action:nil)
    private var original: CGImage?, state = ImageRecipe(), undoStates = [ImageRecipe](), redoStates = [ImageRecipe]()
    private var fields = [String:NSTextField](), toggles = [String:NSButton]()
    private let color = NSColorWell(), scroll = NSScrollView(), zoom = NSPopUpButton(), outputFormat = NSPopUpButton()
    private var loadTask: Task<Void,Never>?
    private enum FeedbackState {
        case ready, maskRequired, region(String), settings(String), previewError(String)
        case processing(String), result(String), failure(String)
    }
    private var status: FeedbackState = .ready
    private var requestedValidation = false
    private var editRevision = UUID(), feedbackRevision = UUID()
    private lazy var undoButton = EditorButton("Undo") { [weak self] in self?.history(redo: false) }
    private lazy var redoButton = EditorButton("Redo") { [weak self] in self?.history(redo: true) }
    private var selected: Int? { canvas.selected }
    init(id: String, source: URL, destination: URL?, submit: @escaping EditorSubmit) {
        self.id = id; self.source = source; self.destination = destination; self.submit = submit
        let titles = ["image.edit":"Edit image","image.redact":"Redact","image.annotate":"Annotate","image.frame":"Frame","image.crop":"Crop","image.share":"Share copy"]
        super.init((titles[id] ?? "Image")+" · "+source.lastPathComponent,size:NSSize(width:910,height:650))
    }
    required init?(coder: NSCoder) { nil }
    func start() {
        window?.minSize = NSSize(width:620,height:460)
        comparison.selectedSegment = 0; comparison.target = self; comparison.action = #selector(compare)
        zoom.addItems(withTitles:["Fit","2×","4×"]); zoom.target = self; zoom.action = #selector(zoomChanged); zoom.setAccessibilityLabel("Canvas zoom")
        comparison.setAccessibilityLabel("Image comparison")
        let toolbar = NSStackView(views: [comparison, zoom, NSView(), undoButton, redoButton])
        root.addArrangedSubview(toolbar)
        toolbar.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24).isActive = true
        undoButton.isEnabled = false
        redoButton.isEnabled = false
        MacShortcuts.current?.bindTooltip(to: undoButton, for: "undo")
        MacShortcuts.current?.bindTooltip(to: redoButton, for: "redo")
        let split = NSStackView(); split.alignment = .top; split.spacing = 10
        split.addArrangedSubview(canvas)
        canvas.setAccessibilityRole(.image); canvas.setAccessibilityLabel("Image editing canvas")
        controls.orientation = .vertical; controls.alignment = .leading; controls.spacing = 8
        scroll.borderType = .bezelBorder
        let container = EditorControlsDocument(frame:.zero)
        container.addSubview(controls)
        scroll.documentView = container; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; split.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalToConstant:255).isActive = true
        flexible(split); canvas.heightAnchor.constraint(equalTo:split.heightAnchor).isActive = true
        scroll.heightAnchor.constraint(equalTo:split.heightAnchor).isActive = true
        setStatus(.ready)
        canvas.onChange = { [weak self] new, _ in
            guard let self else { return }
            if case .region = status, new != state { setStatus(.ready) }
            commit(new)
            syncRegion()
        }
        canvas.onDelete = { [weak self] in self?.deleteMark() }
        let toolset: [MarkTool]
        switch id {
        case "image.crop": toolset = [.crop]
        case "image.redact": toolset = [.redact,.select]
        case "image.annotate": toolset = [.rectangle,.ellipse,.text,.pen,.arrow,.select]
        case "image.share": toolset = [.crop,.redact,.select,.rectangle,.ellipse,.text,.pen,.arrow]
        default: toolset = []
        }
        if !toolset.isEmpty {
            heading(id == "image.crop" ? "Crop region" : "Selection")
            choice.addItems(withTitles:toolset.map(\.rawValue)); choice.target = self; choice.action = #selector(toolChanged)
            addRow("Tool",choice)
            if toolset.contains(.crop) {
                ratio.addItems(withTitles:["Free","1:1","4:3","3:2","16:9"]); ratio.target = self; ratio.action = #selector(toolChanged); addRow("Aspect",ratio)
            }
            if toolset.contains(.text) { field("Text","Text") }
            for name in ["X","Y","Region width","Region height"] { field(name,"0") }
            controls.addArrangedSubview(NSTextField(wrappingLabelWithString:"Region in source pixels, origin at lower left."))
            controls.addArrangedSubview(EditorButton("Apply region"){ [weak self] in self?.applyRegion() })
            if toolset.contains(.select) { controls.addArrangedSubview(EditorButton("Delete selected"){ [weak self] in self?.deleteMark() }) }
            toolChanged()
        }
        if ["image.edit","image.share"].contains(id) {
            heading("Size and adjustments")
            for pair in [("Width","0"),("Height","0"),("Brightness","0"),("Contrast","1"),("Saturation","1")] { field(pair.0,pair.1) }
            controls.addArrangedSubview(NSTextField(wrappingLabelWithString:"Zero width or height preserves the aspect ratio."))
            controls.addArrangedSubview(EditorButton("Rotate 90°"){ [weak self] in guard let self else { return }; var change = state; change.turns = (change.turns+1)%4; commit(change) })
            toggle("Flip horizontally"); toggle("Flip vertically")
        }
        if ["image.frame","image.share"].contains(id) {
            heading("Frame")
            field("Padding","0"); field("Corner radius","0"); toggle("Gradient"); toggle("Shadow")
            color.color = NSColor(srgbRed:0.09,green:0.35,blue:0.34,alpha:1); addRow("Frame color",color)
        }
        if ["image.edit","image.frame","image.share"].contains(id) {
            controls.addArrangedSubview(EditorButton("Apply settings"){ [weak self] in self?.applySettings() })
        }
        if id == "image.share" {
            outputFormat.target = self; outputFormat.action = #selector(formatChanged)
            outputFormat.addItems(withTitles:["PNG · lossless","JPEG · lossy 70%","JPEG · lossy 88%","JPEG · lossy 95%"]); addRow("Output",outputFormat)
        }
        if id == "image.redact" || id == "image.share" {
            root.addArrangedSubview(NSTextField(wrappingLabelWithString:"Masks replace pixels in the exported PNG. Your original and backups remain unchanged."))
        }
        footer.addArrangedSubview(EditorButton("Copy Result"){ [weak self] in self?.output(copy:true) })
        let save = EditorButton("Save copy") { [weak self] in self?.output(copy: false) }
        save.bezelColor = .controlAccentColor
        footer.addArrangedSubview(save)
        // NSScrollView does not infer its document height from a nested stack.
        // Give the flipped document an explicit natural size and start at its top.
        for label in controls.arrangedSubviews.compactMap({$0 as? NSTextField}) {
            label.preferredMaxLayoutWidth = 224
        }
        let h = ceil(controls.fittingSize.height)
        container.frame = NSRect(x:0,y:0,width:238,height:h+16)
        controls.frame = NSRect(x:6,y:8,width:226,height:h)
        scroll.contentView.scroll(to:.zero)
        finish()
        let url = source
        let work = Task.detached { try MacExports.image(url) }
        onClose = { [weak self] in work.cancel(); self?.loadTask?.cancel(); self?.editRevision = UUID() }
        loadTask = Task { [weak self] in
            do {
                let input = try await work.value; guard let self, !Task.isCancelled else { return }
                original = input; canvas.image = input; syncRegion(); setStatus(.ready)
            } catch { if !Task.isCancelled { self?.setStatus(.failure(error.localizedDescription)) } }
        }
    }
    private func heading(_ title: String) {
        let heading = NSTextField(labelWithString: title)
        heading.font = .preferredFont(forTextStyle: .headline)
        if let previous = controls.arrangedSubviews.last { controls.setCustomSpacing(16, after: previous) }
        controls.addArrangedSubview(heading)
    }
    private func setStatus(_ next: FeedbackState) {
        status = next
        feedbackRevision = UUID()
        let message: String
        switch next {
        case .ready: message = original.map { "\($0.width) × \($0.height)" } ?? "Loading image…"
        case .maskRequired: message = "Add a redaction region first."
        case .region(let text), .settings(let text), .previewError(let text), .processing(let text),
             .result(let text), .failure(let text): message = text
        }
        feedback.stringValue = message
    }
    private var missingMask: Bool {
        id == "image.redact" && !state.marks.contains { $0.tool == .redact && !$0.rect.isEmpty }
    }
    private func recipeChanged() {
        editRevision = UUID()
        switch status {
        case .failure, .region, .settings: break
        default: setStatus(requestedValidation && missingMask ? .maskRequired : .ready)
        }
        undoButton.isEnabled = !undoStates.isEmpty
        redoButton.isEnabled = !redoStates.isEmpty
        sync()
        compare()
    }
    @objc private func formatChanged() { recipeChanged() }
    private func addRow(_ label: String, _ control: NSView) {
        control.setAccessibilityLabel(label)
        let caption = NSTextField(labelWithString: label)
        caption.widthAnchor.constraint(equalToConstant: 94).isActive = true
        let row = NSStackView(views: [caption, control])
        row.alignment = .firstBaseline
        controls.addArrangedSubview(row)
    }
    private func field(_ name: String, _ value: String) {
        let input = NSTextField(string:value); input.widthAnchor.constraint(equalToConstant:85).isActive = true
        fields[name] = input; addRow(name,input)
        if name == "Text" { input.target = self; input.action = #selector(toolChanged); NotificationCenter.default.addObserver(self,selector:#selector(toolChanged),name:NSControl.textDidChangeNotification,object:input) }
    }
    private func toggle(_ name: String) {
        let button = NSButton(checkboxWithTitle:name,target:nil,action:nil); toggles[name] = button; controls.addArrangedSubview(button)
    }
    func history(redo: Bool) {
        if redo, let next = redoStates.popLast() { undoStates.append(state); state = next }
        else if !redo, let prev = undoStates.popLast() { redoStates.append(state); state = prev }
        else { return }
        canvas.selected = nil
        recipeChanged()
    }
    override func canPerformEditorCommand(_ id: String) -> Bool {
        (id == "undo" && !undoStates.isEmpty) || (id == "redo" && !redoStates.isEmpty)
    }
    override func performEditorCommand(_ id: String) -> Bool {
        guard id == "undo" || id == "redo" else { return false }
        history(redo: id == "redo")
        return true
    }
    private func commit(_ change: ImageRecipe) {
        guard change != state else { return }
        undoStates.append(state); if undoStates.count > 48 { undoStates.removeFirst() }
        redoStates.removeAll(); state = change; recipeChanged()
    }
    private func sync() {
        canvas.recipe = state
        if id == "image.share" {
            outputFormat.isEnabled = !state.marks.contains { $0.tool == .redact }
            if !outputFormat.isEnabled { outputFormat.selectItem(at:0) }
        }
        for (key,value) in [("Width",state.width),("Height",state.height),("Padding",state.padding),("Corner radius",state.radius)] { fields[key]?.integerValue = value }
        for (key,value) in [("Brightness",state.brightness),("Contrast",state.contrast),("Saturation",state.saturation)] { fields[key]?.doubleValue = value }
        for (key,value) in [("Flip horizontally",state.flipX),("Flip vertically",state.flipY),("Gradient",state.gradient),("Shadow",state.shadow)] { toggles[key]?.state = value ? .on : .off }
        color.color = NSColor(srgbRed:state.tint[0],green:state.tint[1],blue:state.tint[2],alpha:1)
        syncRegion()
    }
    @objc private func zoomChanged() { canvas.zoom = [CGFloat(1),2,4][zoom.indexOfSelectedItem] }
    @objc private func toolChanged() {
        canvas.tool = MarkTool(rawValue:choice.titleOfSelectedItem ?? "") ?? .select; canvas.drawCrop = canvas.tool == .crop
        canvas.aspect = [0,1,4.0/3,1.5,16.0/9][max(0,ratio.indexOfSelectedItem)]
        canvas.label = fields["Text"]?.stringValue ?? "Text"; canvas.needsDisplay = true; syncRegion()
    }
    private func syncRegion() {
        guard let original else { return }
        let region = selected.flatMap { state.marks.indices.contains($0) ? state.marks[$0].rect : nil }
        let r = canvas.tool == .crop ? state.crop : region ?? CGRect(x:0.25,y:0.25,width:0.5,height:0.5)
        for (key,value) in [("X",r.minX*CGFloat(original.width)),("Y",r.minY*CGFloat(original.height)),
            ("Region width",r.width*CGFloat(original.width)),("Region height",r.height*CGFloat(original.height))] { fields[key]?.integerValue = Int(value.rounded()) }
    }
    private func applyRegion() {
        guard let original else { return }
        func number(_ key:String) -> CGFloat { CGFloat(Double(fields[key]?.stringValue ?? "") ?? -.infinity) }
        let r = CGRect(x:number("X")/CGFloat(original.width),y:number("Y")/CGFloat(original.height),
                       width:number("Region width")/CGFloat(original.width),height:number("Region height")/CGFloat(original.height))
        guard [r.origin.x,r.origin.y,r.size.width,r.size.height].allSatisfy(\.isFinite), r.size.width > 0, r.size.height > 0,
              r.minX >= 0, r.minY >= 0, r.maxX <= 1.000001, r.maxY <= 1.000001 else { setStatus(.region("Enter a region inside the image.")); return }
        var next = state
        if canvas.tool == .crop { next.crop = r }
        else if canvas.tool == .select, let selected, next.marks.indices.contains(selected) {
            let old = next.marks[selected].rect
            next.marks[selected].points = next.marks[selected].points.map { CGPoint(x:r.minX+($0.x-old.minX)*r.width/max(old.width,0.00001),y:r.minY+($0.y-old.minY)*r.height/max(old.height,0.00001)) }
        } else {
            guard canvas.tool != .select, next.marks.count < 256 else { setStatus(.region("Select an existing mark.")); return }
            next.marks.append(ImageMark(tool:canvas.tool,points:[r.origin,CGPoint(x:r.maxX,y:r.maxY)],text:canvas.label))
            canvas.selected = next.marks.count-1
        }
        if case .region = status { setStatus(requestedValidation && missingMask ? .maskRequired : .ready) }
        commit(next)
    }
    private func deleteMark() {
        guard let selected, state.marks.indices.contains(selected) else { return }
        var change = state; change.marks.remove(at:selected); canvas.selected = nil; commit(change)
    }
    private func applySettings() {
        var change = state
        func integer(_ key:String, range:ClosedRange<Int>) throws -> Int {
            guard let item = fields[key] else { return 0 }
            guard let n = Int(item.stringValue), range.contains(n) else { throw FileProblem("Check "+key+".") }; return n
        }
        do {
            change.width = try integer("Width",range:0...45000); change.height = try integer("Height",range:0...45000)
            change.padding = try integer("Padding",range:0...2000); change.radius = try integer("Corner radius",range:0...2000)
            for (key,range) in [("Brightness",-1.0...1.0),("Contrast",0.0...3.0),("Saturation",0.0...3.0)] {
                if let input = fields[key] {
                    guard let n = Double(input.stringValue), range.contains(n) else { throw FileProblem("Check "+key+".") }
                    if key == "Brightness" { change.brightness = n } else if key == "Contrast" { change.contrast = n } else { change.saturation = n }
                }
            }
            change.flipX = toggles["Flip horizontally"]?.state == .on; change.flipY = toggles["Flip vertically"]?.state == .on
            change.gradient = toggles["Gradient"]?.state == .on; change.shadow = toggles["Shadow"]?.state == .on
            if let c = color.color.usingColorSpace(.sRGB) { change.tint = [c.redComponent,c.greenComponent,c.blueComponent] }
            if case .settings = status { setStatus(.ready) }
            comparison.selectedSegment = 1
            if change == state { compare() } else { commit(change) }
        } catch { setStatus(.settings(error.localizedDescription)) }
    }
    @objc private func compare() {
        previewTask?.cancel(); guard let original else { return }
        canvas.authoring = comparison.selectedSegment == 0
        if comparison.selectedSegment != 1 { canvas.image = original; canvas.needsDisplay = true; return }
        canvas.image = nil
        let messageAtStart = feedbackRevision
        let snapshot = state, job = Task.detached { try snapshot.render(original,previewMax:1200) }
        previewTask = Task { [weak self] in
            do {
                let bitmap = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
                if !Task.isCancelled { self?.canvas.image = bitmap }
            } catch {
                if !Task.isCancelled, self?.feedbackRevision == messageAtStart {
                    self?.setStatus(.previewError(error.localizedDescription))
                }
            }
        }
    }
    private func output(copy: Bool) {
        guard let original else { return }
        requestedValidation = true
        if missingMask { setStatus(.maskRequired); return }
        let revision = editRevision
        let recipe = state, url = source, dir = destination
        let suffix = id == "image.redact" ? " redacted" : id == "image.share" ? " share copy" : " edited"
        let quality = [1.0, 0.70, 0.88, 0.95][max(0, outputFormat.indexOfSelectedItem)]
        let jpeg = id == "image.share" && outputFormat.indexOfSelectedItem > 0 && !recipe.marks.contains { $0.tool == .redact }
        submit(copy ? "Copy processed image" : "Save processed image", nil) { [weak self] in
            let ticket: UUID? = DispatchQueue.main.sync {
                guard let self, self.editRevision == revision else { return nil }
                self.setStatus(.processing(copy ? "Preparing copy…" : "Saving image…"))
                return self.feedbackRevision
            }
            guard let ticket else { throw FileProblem("The image changed. Choose Save copy or Copy Result again.") }
            do {
                let bytes = try MacExports.encoded(recipe.render(original), type: jpeg ? .jpeg : .png, quality: quality)
                try Task.checkCancellation()
                if copy {
                    try DispatchQueue.main.sync {
                        guard let self, self.editRevision == revision, self.feedbackRevision == ticket else {
                            throw FileProblem("The image changed. Choose Copy Result again.")
                        }
                        let board = NSPasteboard.general
                        board.clearContents()
                        guard board.setData(bytes, forType: jpeg ? .init("public.jpeg") : .png) else {
                            throw FileProblem("The pasteboard did not accept the processed image.")
                        }
                        self.setStatus(.result("Processed image copied."))
                    }
                    return []
                }
                let parent = dir ?? url.deletingLastPathComponent()
                let saved = try MediaWork.staged(under: parent) { stage in
                    let draft = stage.appendingPathComponent("output")
                    try bytes.write(to: draft, options: .withoutOverwriting)
                    try Task.checkCancellation()
                    // Edits, closing and the final atomic rename are ordered on the main actor.
                    // Rendering, validation, file writes and cleanup stay on the worker.
                    return try DispatchQueue.main.sync {
                        guard let self, self.editRevision == revision, self.feedbackRevision == ticket else {
                            throw FileProblem("The image changed. Choose Save copy again.")
                        }
                        let saved = try MacExports.publish(draft, parent: parent,
                            stem: url.deletingPathExtension().lastPathComponent + suffix, ext: jpeg ? ".jpg" : ".png")
                        self.setStatus(.result("Saved " + saved.lastPathComponent))
                        return saved
                    }
                }
                return [saved]
            } catch {
                DispatchQueue.main.sync {
                    if self?.editRevision == revision, self?.feedbackRevision == ticket {
                        self?.setStatus(.failure(error is CancellationError ? "Cancelled." : error.localizedDescription))
                    }
                }
                throw error
            }
        }
    }
}
