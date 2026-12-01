import AppKit
import CryptoKit
import PDFKit
import CoreText

/// Send the key equivalent to the application with the window's real first responder.
@MainActor
private func editorKey(_ key: String, code: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow) throws {
    guard NSApp.keyWindow === window,
          let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
    else { throw FileProblem("Cannot send a key to the focused editor.") }
    if flags.contains(.command) {
        guard NSApp.mainMenu?.performKeyEquivalent(with: event) == true else {
            throw FileProblem("AppKit did not handle the editor menu shortcut " + key + ".")
        }
    } else { window.sendEvent(event) }
}

@MainActor
private func checkPageBoard(in directory: URL) async throws {
    let source = directory.appendingPathComponent("Field notes.pdf")
    var media = CGRect(x: 0, y: 0, width: 300, height: 390)
    guard let pdf = CGContext(source as CFURL, mediaBox: &media, nil) else { throw FileProblem("Could not create organizer fixture.") }
    let names = ["North inlet", "Summit", "Ridgeline", "Fox creek", "Cedar trail", "West basin"]
    for (index, name) in names.enumerated() {
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(gray: 1, alpha: 1)); pdf.fill(media)
        let ink = CGColor(srgbRed: 0.1, green: 0.23 + CGFloat(index) * 0.05, blue: 0.27, alpha: 1)
        pdf.setFillColor(ink); pdf.fill(CGRect(x: 18, y: 175, width: 264, height: 120))
        pdf.setStrokeColor(CGColor(gray: 1, alpha: 0.7))
        for contour in 0..<4 {
            pdf.move(to: CGPoint(x: 18, y: 185 + contour * 15))
            pdf.addQuadCurve(to: CGPoint(x: 282, y: 210 + contour * 17), control: CGPoint(x: 110 + index * 6, y: 295 - contour * 5))
            pdf.strokePath()
        }
        for (text, size, y) in [("Field notes", 13, 350), ("\(index + 1)  \(name)", 25, 307), ("Survey observations", 13, 142)] {
            let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: CGFloat(size), weight: .medium),
                                                                      .foregroundColor: NSColor(cgColor: ink)!])
            pdf.textPosition = CGPoint(x: 18, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(line), pdf)
        }
        pdf.setFillColor(CGColor(gray: 0.85, alpha: 1))
        for line in 0..<3 { pdf.fill(CGRect(x: 18, y: 104 - line * 14, width: 220 - line * 23, height: 2)) }
        pdf.endPDFPage()
    }
    pdf.closePDF()
    let digest = SHA256.hash(data: try Data(contentsOf: source))
    var output: URL?, problem: Error?
    let editor = PageEditor(id: "pdf.organize", urls: [source], destination: directory, submit: { _, _, work in
        let job = Task.detached { try work() }
        Task { do { output = try await job.value.first } catch { problem = error } }
    })
    editor.start()
    guard let window = editor.window, let content = window.contentView else { throw FileProblem("Missing PDF organizer.") }
    defer { window.close() }
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    guard let board = descendants(content).compactMap({ $0 as? PageCollection }).first else { throw FileProblem("Missing page grid.") }
    func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<320 {
            if let problem { throw problem }
            if ready() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw FileProblem("Timed out waiting for the page grid or export. \(editor.feedback.stringValue)")
    }
    try await wait { board.numberOfItems(inSection: 0) == 6 && board.visibleItems().filter { $0.imageView?.image != nil }.count >= 4 }
    let selected = Set([1, 3].map { IndexPath(item: $0, section: 0) })
    board.deselectAll(nil)
    board.selectItems(at: selected, scrollPosition: .nearestVerticalEdge)
    window.makeFirstResponder(board)
    try editorKey("\u{F703}", code: 124, flags: .option, in: window)
    guard board.selectedPages == IndexSet([2, 4]) else { throw FileProblem("Option–Right did not move both selected pages.") }
    try editorKey("z", code: 6, flags: .command, in: window)
    guard board.selectedPages == IndexSet([1, 3]) else { throw FileProblem("Undo did not restore PDF selection and order.") }
    try editorKey("Z", code: 6, flags: [.command, .shift], in: window)
    guard board.selectedPages == IndexSet([2, 4]) else { throw FileProblem("Redo did not restore the moved pages.") }
    func click(_ title: String) throws {
        guard let button = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == title && $0.isEnabled }) else {
            throw FileProblem("Page grid action unavailable: " + title)
        }
        button.performClick(nil)
    }
    try click("Rotate 90°"); try click("Duplicate")
    guard board.numberOfItems(inSection: 0) == 8 else { throw FileProblem("Grid duplication lost pages.") }
    window.makeFirstResponder(board)
    try editorKey("\u{7f}", code: 51, flags: [], in: window)
    guard board.numberOfItems(inSection: 0) == 6 else { throw FileProblem("Delete did not remove the two duplicates.") }
    board.selectionIndexPaths = Set([2, 4].map { IndexPath(item: $0, section: 0) })
    guard editor.feedback.stringValue == "6 pages · 2 selected",
          descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == "Later" })?.isEnabled == true else {
        throw FileProblem("Page count and reorder availability do not match the grid selection.")
    }
    try await wait { board.visibleItems().allSatisfy { $0.imageView?.image != nil } }
    try MacDesktopCheck.capture(window, directory.appendingPathComponent("organize-window.png"))
    window.setContentSize(NSSize(width: 580, height: 455))
    try await Task.sleep(nanoseconds: 150_000_000)
    try MacDesktopCheck.capture(window, directory.appendingPathComponent("organize-narrow.png"))
    try click("Export")
    try await wait { output != nil }
    guard let output, let result = PDFDocument(url: output), result.pageCount == 6 else { throw FileProblem("Missing assembled PDF.") }
    let order = [0, 2, 1, 4, 3, 5]
    for (index, expected) in order.enumerated() {
        guard let page = result.page(at: index), page.string?.contains(names[expected]) == true,
              page.rotation == ([2, 4].contains(index) ? 90 : 0) else { throw FileProblem("Wrong order or rotation on page \(index + 1).") }
    }
    guard SHA256.hash(data: try Data(contentsOf: source)) == digest else { throw FileProblem("Organizer modified its input.") }
    let report: [String: Any] = ["source": source.lastPathComponent, "output": output.lastPathComponent, "pageOrder": order.map { $0 + 1 },
        "rotatedPages": [3, 5], "multiSelection": 2, "sourceSHA256": digest.map { String(format: "%02x", $0) }.joined(),
        "keys": ["Option–Right", "Command–Z", "Shift–Command–Z", "Delete"]]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("organizer.json"))
}

/// Exercise each focused editor through its actual controls and inspect the published copy.
@MainActor
private func checkImageTools(source: URL, directory: URL) async throws {
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for (id, title, width, height) in [("image.edit","Edit image",40,50), ("image.crop","Crop",50,40),
                                       ("image.annotate","Annotate",100,80), ("image.frame","Frame",120,100),
                                       ("image.share","Share copy",50,40)] {
        var output: URL?, failure: Error?
        guard NativeEditors.present(id, urls: [source], destination: directory, submit: { _, _, work in
            let task = Task.detached { try work() }
            Task { @MainActor in
                do { output = try await task.value.first } catch { failure = error }
            }
        }, notify: { failure = FileProblem($0) }),
              let window = NSApp.windows.first(where: { $0.title == title + " · " + source.lastPathComponent }),
              let content = window.contentView else { throw FileProblem("Cannot open " + title) }
        defer { window.close() }
        let controls = descendants(content)
        let fields = controls.compactMap { $0 as? NSTextField }
        func set(_ label: String, _ value: String) throws {
            guard let field = fields.first(where: { $0.isEditable && $0.accessibilityLabel() == label }) else { throw FileProblem("Missing " + label) }
            field.stringValue = value
        }
        func click(_ label: String) throws {
            guard let button = controls.compactMap({ $0 as? NSButton }).first(where: { $0.title == label && $0.isEnabled }) else { throw FileProblem("Missing " + label) }
            button.performClick(nil)
        }
        let ready = Date().addingTimeInterval(8)
        while !fields.contains(where: { $0.stringValue == "100 × 80" }) {
            guard Date() < ready else { throw FileProblem(title + " did not load the fixture.") }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        switch id {
        case "image.edit":
            try click("Rotate 90°"); try set("Width","40"); try set("Brightness","0.1"); try click("Flip horizontally"); try click("Apply settings")
        case "image.crop","image.annotate":
            for (key,value) in [("X","10"),("Y","20"),("Region width","50"),("Region height","40")] { try set(key,value) }
            try click("Apply region"); try click("Undo"); try click("Redo")
        case "image.frame":
            try set("Padding","10"); try set("Corner radius","4"); try click("Gradient"); try click("Shadow"); try click("Apply settings")
        default:
            try set("Width","50"); try click("Apply settings")
            guard let formats = controls.compactMap({ $0 as? NSPopUpButton }).first(where: { $0.accessibilityLabel() == "Output" }) else { throw FileProblem("Missing Share copy output formats.") }
            formats.selectItem(withTitle: "JPEG · lossy 70%")
        }
        if id == "image.frame" || id == "image.share" {
            try await Task.sleep(nanoseconds: 100_000_000)
            try MacDesktopCheck.capture(window, directory.appendingPathComponent(id + "-window.png"))
        }
        try click("Save copy")
        let end = Date().addingTimeInterval(8)
        while output == nil && failure == nil && Date() < end { try await Task.sleep(nanoseconds: 25_000_000) }
        if let failure { throw failure }
        guard let output, output.pathExtension == (id == "image.share" ? "jpg" : "png") else { throw FileProblem(title + " failed to publish the selected format.") }
        let bitmap = try MacExports.image(output)
        guard bitmap.width == width, bitmap.height == height else { throw FileProblem(title + " published unexpected dimensions.") }
        print(title + " published " + output.lastPathComponent)
    }
}

/// Invoked explicitly against a fresh fixture directory on an interactive Mac.
@MainActor
func runEditorCheck(_ directory: URL) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    Task { @MainActor in
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let source = directory.appendingPathComponent("Fixture.png")
            // Vary pixels in all quadrants so the independent decoder detects translation,
            // flipped coordinates, leaked detail, and any change outside the protected mask.
            try makeMediaFixture(source) { context in
                func ink(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
                    CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
                }
                context.setFillColor(ink(0.94, 0.88, 0.73))
                context.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
                context.setFillColor(ink(0.89, 0.44, 0.25))
                context.fillEllipse(in: CGRect(x: 66, y: 51, width: 15, height: 15))
                for (points, color) in [
                    ([CGPoint(x: 0, y: 31), CGPoint(x: 27, y: 57), CGPoint(x: 56, y: 35), CGPoint(x: 86, y: 49), CGPoint(x: 100, y: 42)], ink(0.42, 0.57, 0.55)),
                    ([CGPoint(x: 0, y: 22), CGPoint(x: 34, y: 42), CGPoint(x: 64, y: 16), CGPoint(x: 100, y: 36)], ink(0.13, 0.34, 0.32))
                ] {
                    context.beginPath()
                    context.move(to: .zero)
                    context.addLines(between: points)
                    context.addLine(to: CGPoint(x: 100, y: 0)); context.closePath()
                    context.setFillColor(color); context.fillPath()
                }
                context.setStrokeColor(ink(0.70, 0.80, 0.69))
                context.setLineWidth(1)
                context.move(to: CGPoint(x: 0, y: 11))
                context.addQuadCurve(to: CGPoint(x: 100, y: 6), control: CGPoint(x: 47, y: 34))
                context.strokePath()
            }
            let digest = SHA256.hash(data:try Data(contentsOf:source))
            try MacShortcuts.installEditorMenuForCheck()
            try await checkPageBoard(in: directory)
            try await checkImageTools(source: source, directory: directory)
            var failure: Error?, exports = [URL]()
            var submitted = 0, holdCopy = false, expectStaleSave = false
            var rejectedSave: String?
            var deferredCopy: (@Sendable () throws -> [URL])?
            let accepted = NativeEditors.present("image.redact",urls:[source],destination:directory,submit:{ title,_,run in
                submitted += 1
                if holdCopy && title == "Copy processed image" { deferredCopy = run; return }
                let task = Task.detached { try run() }
                Task { @MainActor in
                    do { exports.append(contentsOf:try await task.value) }
                    catch { if expectStaleSave { rejectedSave = error.localizedDescription } else { failure = error } }
                }
            },notify:{ failure = FileProblem($0) })
            guard accepted, let window = NSApp.windows.first(where:{ $0.title.hasPrefix("Redact · Fixture.png") }), let content = window.contentView else { throw FileProblem("Redact did not open for the selected input.") }
            @MainActor func views(_ view: NSView) -> [NSView] { [view]+view.subviews.flatMap(views) }
            @MainActor func awaitCondition(_ check: ()->Bool) async throws {
                for _ in 0..<200 {
                    if let failure { throw failure }
                    if check() { return }; try await Task.sleep(nanoseconds:25_000_000)
                }
                throw FileProblem("Timed out waiting for an editor control or result.")
            }
            @MainActor func click(_ title: String) throws {
                guard let control = views(content).compactMap({$0 as? NSButton}).first(where:{$0.title == title}),control.isEnabled else { throw FileProblem("Missing "+title+" button.") }
                control.performClick(nil)
            }
            try await awaitCondition { views(content).compactMap{$0 as? NSTextField}.contains{$0.stringValue == "100 × 80"} }
            guard let canvas = views(content).first(where:{$0.accessibilityLabel() == "Image editing canvas"}),
                  let zoom = views(content).compactMap({$0 as? NSPopUpButton}).first(where:{$0.accessibilityLabel() == "Canvas zoom"}) else { throw FileProblem("Cannot locate editor canvas or zoom.") }
            zoom.selectItem(at:1); _ = zoom.sendAction(zoom.action,to:zoom.target)
            @MainActor func draw(_ p: CGPoint, _ type: NSEvent.EventType) throws {
                let rect = canvas.bounds, scale = min(rect.width/100,rect.height/80)*2
                let pt = CGPoint(x:rect.midX+(p.x-0.5)*100*scale,y:rect.midY+(p.y-0.5)*80*scale)
                let windowPoint = canvas.convert(pt,to:nil)
                guard let event = NSEvent.mouseEvent(with:type,location:windowPoint,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1) else { throw FileProblem("Cannot create pointer event.") }
                switch type {
                case .leftMouseDown: canvas.mouseDown(with:event)
                case .leftMouseDragged: canvas.mouseDragged(with:event)
                default: canvas.mouseUp(with:event)
                }
            }
            guard let status = views(content).compactMap({ $0 as? NSTextField }).first(where: { $0.accessibilityLabel() == "Status" }) else {
                throw FileProblem("Missing editor status.")
            }
            let board = NSPasteboard.general
            let initialBoard = board.changeCount
            for end in [CGPoint(x: 0.4, y: 0.6), CGPoint(x: 0.6, y: 0.4)] {
                let point = CGPoint(x: 0.4, y: 0.4)
                try draw(point, .leftMouseDown); try draw(end, .leftMouseDragged); try draw(end, .leftMouseUp)
                try click("Save copy"); try click("Copy Result")
                guard submitted == 0, board.changeCount == initialBoard, status.stringValue == "Add a redaction region first." else { throw FileProblem("Empty-mask validation or clipboard protection failed.") }
                var recipe = ImageRecipe()
                recipe.marks = [ImageMark(tool: .redact, points: [point, end])]
                let original = try MacExports.image(source)
                do {
                    _ = try recipe.render(original)
                } catch is FileProblem { continue }
                throw FileProblem("A zero-area mask passed the renderer.")
            }
            // The region lies fully inside the 2× viewport. Use numeric controls to
            // set exact pixel boundaries after verifying the zoomed drag and undo.
            try draw(CGPoint(x:0.35,y:0.35),.leftMouseDown); try draw(CGPoint(x:0.55,y:0.60),.leftMouseDragged)
            try draw(CGPoint(x:0.55,y:0.60),.leftMouseUp)
            guard status.stringValue == "100 × 80" else { throw FileProblem("A valid region did not clear redaction feedback.") }
            holdCopy = true
            try click("Copy Result")
            holdCopy = false
            guard let deferredCopy else { throw FileProblem("Expected the requested copy job.") }
            window.makeFirstResponder(canvas)
            try editorKey("z", code: 6, flags: .command, in: window)
            let staleBoard = board.changeCount
            let staleJob = Task.detached { try deferredCopy() }
            do {
                _ = try await staleJob.value
                throw FileProblem("A stale processed copy reached the pasteboard.")
            } catch let error as FileProblem where error.localizedDescription.contains("image changed") { }
            guard board.changeCount == staleBoard else { throw FileProblem("Stale result replaced the clipboard.") }
            guard status.stringValue == "Add a redaction region first." else { throw FileProblem("Undo failed to revalidate the empty mask.") }
            try editorKey("Z", code: 6, flags: [.command, .shift], in: window)
            guard status.stringValue == "100 × 80" else { throw FileProblem("Redo retained empty-mask feedback.") }
            guard let tool = views(content).compactMap({$0 as? NSPopUpButton}).first(where:{$0.accessibilityLabel() == "Tool"}) else { throw FileProblem("Tool picker missing.") }
            tool.selectItem(withTitle:"Select"); _ = tool.sendAction(tool.action,to:tool.target)
            try draw(CGPoint(x:0.45,y:0.45),.leftMouseDown); try draw(CGPoint(x:0.48,y:0.47),.leftMouseDragged); try draw(CGPoint(x:0.48,y:0.47),.leftMouseUp)
            try draw(CGPoint(x:0.58,y:0.62),.leftMouseDown); try draw(CGPoint(x:0.63,y:0.65),.leftMouseDragged); try draw(CGPoint(x:0.63,y:0.65),.leftMouseUp)
            guard status.stringValue == "100 × 80" else { throw FileProblem("Moving or resizing a mask produced stale validation.") }
            let fields = views(content).compactMap{$0 as? NSTextField}
            guard let xField = fields.first(where: { $0.isEditable && $0.accessibilityLabel() == "X" }),
                  let width = fields.first(where: { $0.isEditable && $0.accessibilityLabel() == "Region width" }),
                  xField.integerValue == 38, width.integerValue == 25 else { throw FileProblem("Moved or resized coordinates do not match the canvas.") }
            for (name,value) in [("X",20),("Y",20),("Region width",40),("Region height",40)] {
                guard let field = fields.first(where:{$0.isEditable && $0.accessibilityLabel() == name}) else { throw FileProblem("Missing numeric field "+name) }
                field.integerValue = value
            }
            try click("Apply region"); zoom.selectItem(at:0); _ = zoom.sendAction(zoom.action,to:zoom.target)
            guard let compare = views(content).compactMap({$0 as? NSSegmentedControl}).first else { throw FileProblem("Missing comparison switch.") }
            compare.selectedSegment = 1; _ = compare.sendAction(compare.action,to:compare.target)
            try await Task.sleep(nanoseconds:250_000_000)
            try MacDesktopCheck.capture(window, directory.appendingPathComponent("redact-window.png"))
            // Change the recipe when the worker starts this particular Save. The old bytes
            // may finish encoding, but the revision and the final rename must stay ordered.
            expectStaleSave = true
            let filesBefore = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
            let observer = status.observe(\.stringValue, options: [.new]) { _, change in
                guard change.newValue == "Saving image…" else { return }
                MainActor.assumeIsolated { _ = (window.windowController as? ToolWindow)?.performEditorCommand("undo") }
            }
            try click("Save copy")
            try await awaitCondition { rejectedSave != nil || !exports.isEmpty }
            observer.invalidate()
            expectStaleSave = false
            guard rejectedSave?.contains("image changed") == true, exports.isEmpty,
                  Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == filesBefore else {
                throw FileProblem("An edited recipe left a stale Save result or staging files.")
            }
            window.makeFirstResponder(canvas)
            try editorKey("Z", code: 6, flags: [.command, .shift], in: window)
            try click("Save copy"); try await awaitCondition { exports.count == 1 }
            guard status.stringValue == "Saved " + exports[0].lastPathComponent else { throw FileProblem("Save status did not match the published result.") }
            let mayReplaceClipboard = ProcessInfo.processInfo.environment["TABRILO_TEST_CLIPBOARD"] == "1" || (board.types ?? []).isEmpty
            if mayReplaceClipboard {
                let changeCount = board.changeCount
                try click("Copy Result")
                try await awaitCondition { board.changeCount != changeCount && board.types?.contains(.png) == true && status.stringValue == "Processed image copied." }
            }
            guard SHA256.hash(data:try Data(contentsOf:source)) == digest else { throw FileProblem("Editor changed source.") }
            let receipt: [String:Any] = ["sourceSHA256":digest.map{String(format:"%02x",$0)}.joined(),
                "sourceRevision":Bundle.main.infoDictionary?["TabriloSourceRevision"] ?? "development harness",
                "edition":Bundle.main.infoDictionary?["TabriloEdition"] ?? "development harness",
                "window":window.title,"published":exports[0].lastPathComponent,"copyPasteboardType":mayReplaceClipboard ? "public.png" : "skipped — existing clipboard", "copyExecuted":mayReplaceClipboard,
                "checks":["empty-mask Save/Copy","2× canvas drag","focused undo/redo","stale Copy rejected","stale Save rolled back","move","resize","numeric bounds","result preview","save"]]
            try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("editor.json"))
            print("Visible editor checks passed. Copy Result: " + (mayReplaceClipboard ? "executed" : "skipped to preserve existing clipboard.")); exit(0)
        } catch { FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8)); exit(1) }
    }
    app.run()
    exit(1)
}
