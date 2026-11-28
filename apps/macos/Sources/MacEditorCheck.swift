import AppKit
import CryptoKit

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
            try makeMediaFixture(source)
            let digest = SHA256.hash(data:try Data(contentsOf:source))
            try await checkImageTools(source: source, directory: directory)
            var failure: Error?, exports = [URL]()
            var submitted = 0
            let accepted = NativeEditors.present("image.redact",urls:[source],destination:directory,submit:{ _,_,run in
                submitted += 1
                let task = Task.detached { try run() }
                Task { @MainActor in
                    do { exports.append(contentsOf:try await task.value) } catch { failure = error }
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
            for end in [CGPoint(x: 0.4, y: 0.6), CGPoint(x: 0.6, y: 0.4)] {
                let point = CGPoint(x: 0.4, y: 0.4)
                try draw(point, .leftMouseDown); try draw(end, .leftMouseDragged); try draw(end, .leftMouseUp)
                try click("Save copy"); try click("Copy Result")
                guard submitted == 0 else { throw FileProblem("An empty mask was accepted for export.") }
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
            try draw(CGPoint(x:0.55,y:0.60),.leftMouseUp); try click("Undo"); try click("Redo")
            guard let tool = views(content).compactMap({$0 as? NSPopUpButton}).first(where:{$0.accessibilityLabel() == "Tool"}) else { throw FileProblem("Tool picker missing.") }
            tool.selectItem(withTitle:"Select"); _ = tool.sendAction(tool.action,to:tool.target)
            try draw(CGPoint(x:0.45,y:0.45),.leftMouseDown); try draw(CGPoint(x:0.45,y:0.45),.leftMouseUp)
            let fields = views(content).compactMap{$0 as? NSTextField}
            for (name,value) in [("X",20),("Y",20),("Region width",40),("Region height",40)] {
                guard let field = fields.first(where:{$0.isEditable && $0.accessibilityLabel() == name}) else { throw FileProblem("Missing numeric field "+name) }
                field.integerValue = value
            }
            try click("Apply region"); zoom.selectItem(at:0); _ = zoom.sendAction(zoom.action,to:zoom.target)
            guard let compare = views(content).compactMap({$0 as? NSSegmentedControl}).first else { throw FileProblem("Missing comparison switch.") }
            compare.selectedSegment = 1; _ = compare.sendAction(compare.action,to:compare.target)
            try await Task.sleep(nanoseconds:250_000_000)
            guard let capture = content.bitmapImageRepForCachingDisplay(in:content.bounds) else { throw FileProblem("Cannot capture editor.") }
            content.displayIfNeeded(); content.cacheDisplay(in:content.bounds,to:capture)
            try capture.representation(using:.png,properties:[:])?.write(to:directory.appendingPathComponent("redact-window.png"),options:.withoutOverwriting)
            try click("Save copy"); try await awaitCondition { exports.count == 1 }
            let board = NSPasteboard.general, changeCount = board.changeCount
            try click("Copy Result"); try await awaitCondition { board.changeCount != changeCount && board.types?.contains(.png) == true }
            guard SHA256.hash(data:try Data(contentsOf:source)) == digest else { throw FileProblem("Editor changed source.") }
            let receipt: [String:Any] = ["sourceSHA256":digest.map{String(format:"%02x",$0)}.joined(),
                "sourceRevision":Bundle.main.infoDictionary?["TabriloSourceRevision"] ?? "development harness",
                "edition":Bundle.main.infoDictionary?["TabriloEdition"] ?? "development harness",
                "window":window.title,"published":exports[0].lastPathComponent,"copyPasteboardType":"public.png",
                "checks":["2× canvas drag","undo","redo","selection","numeric bounds","result preview","save","copy"]]
            try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("editor.json"))
            print("Visible editor controls, Save and Copy Result passed."); exit(0)
        } catch { FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8)); exit(1) }
    }
    app.run()
    exit(1)
}

