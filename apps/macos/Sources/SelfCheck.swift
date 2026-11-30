import AppKit
import ImageIO
import CoreImage
import PDFKit
import CryptoKit
import UniformTypeIdentifiers

func macSelfCheck(_ input: URL) throws {
    let catalog = try CommandCatalog.bundled()
    guard let file = Bundle.main.url(forResource:"wheel",withExtension:"json") else { throw CocoaError(.fileNoSuchFile) }
    let spec = try JSONDecoder().decode(WheelSpec.self,from:Data(contentsOf:file))
    guard spec.actions.count == 6, Set(spec.actions).isSubset(of:Set(catalog.commands.map(\.id))),
        spec.sector(NSPoint(x:164,y:164),count:6) == nil, spec.sector(NSPoint(x:-25,y:0),count:6) == nil,
        spec.sector(NSPoint(x:164,y:290),count:6) == 0 else { throw FileProblem("Wheel geometry or catalog mismatch.") }

    try MainActor.assumeIsolated {
        let design = try WheelDesign(spec)
        let ring = RingView(spec, design: design)
        let surface = WheelSurface(ring: ring)
        surface.reviewTreatment = .frosted
        surface.layoutSubtreeIfNeeded()
        guard ring.bounds.width == spec.diameter, ring.superview === surface,
              surface.treatment == .frosted || surface.treatment == .solid else {
            throw FileProblem("The macOS 15 wheel material failed to initialize.")
        }
        surface.reviewTreatment = .solid
        guard ring.solid && surface.subviews.count == 1 else { throw FileProblem("Opaque wheel fallback failed.") }
    }

    let retained = ProcessInfo.processInfo.environment["TABRILO_MEDIA_EVIDENCE"].map { URL(fileURLWithPath:$0,isDirectory:true) }
    let dir = retained ?? FileManager.default.temporaryDirectory.appendingPathComponent("tabrilo-test-" + UUID().uuidString)
    // A named evidence directory must be fresh. Never clean or replace an existing path.
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { if retained == nil { try? FileManager.default.removeItem(at:dir) } }
    let fixture = dir.appendingPathComponent("source.pdf")
    try FileManager.default.copyItem(at:input,to:fixture)
    let original = SHA256.hash(data:try Data(contentsOf:fixture))
    guard MacExports.tools([fixture],spec:spec).contains("pdf.metadata"),try MacExports.pdfInformation(fixture).contains("3 pages")
    else { throw FileProblem("PDF information is missing.") }
    let output = try PDFWork.exportImages(fixture,destination:nil,pages:nil,dpi:150,jpg:false)
    let images = try FileManager.default.contentsOfDirectory(at:output,includingPropertiesForKeys:nil).sorted{$0.path<$1.path}
    guard images.count == 3, images.allSatisfy({CGImageSourceCreateWithURL($0 as CFURL,nil) != nil}),
          MacExports.tools(images,spec:spec).contains("image.metadata") else { throw FileProblem("Missing page images or metadata tools.") }
    _ = try PDFWork.exportImages(fixture,destination:nil,pages:[2],dpi:72,jpg:true)
    let pdf = try MacExports.run("convert.pdf",urls:images,combined:dir)
    guard CGPDFDocument(pdf[0] as CFURL)?.numberOfPages == 3 else { throw FileProblem("Combined PDF validation failed.") }
    try checkAnnotationPixels(fixture,folder:dir)
    try checkPageRasterScale(dir)
    try checkIndirectPDF(fixture,folder:dir)
    try checkPDFSnapshot(fixture, folder: dir)
    let page2 = PageChoice(source:fixture,page:2,rotation:90)
    let arranged = try PDFWork.assemble([[page2,PageChoice(source:fixture,page:1),page2]],destination:dir,stem:"arranged")
    guard let assembled = CGPDFDocument(arranged as CFURL), assembled.page(at:1)?.rotationAngle == 90,
          assembled.page(at:3)?.rotationAngle == 90 else { throw FileProblem("Page rotation did not survive.") }
    let inspect = try PDFWork.Inspection(arranged)
    guard inspect.outlines.count == 2, let page = inspect.resolve(inspect.pages[1]) as? PDFWork.Object,
          let annotations = inspect.resolve(page["/Annots"]) as? [Any], annotations.count == 3,
          let link = inspect.resolve(annotations[1]) as? PDFWork.Object,
          let target = inspect.resolve(link["/Dest"]) as? [Any], target.first as? String == inspect.pages[0]
    else { throw FileProblem("Outline or indirect link mapping failed.") }
    let split = try PDFWork.assemble((1...3).map{[PageChoice(source:fixture,page:$0)]},destination:dir,stem:"split")
    guard try FileManager.default.contentsOfDirectory(atPath:split.path).count == 3 else { throw FileProblem("Split PDF failed.") }
    guard let edited = try PDFWork.rewrite(fixture,destination:dir,mode:.metadata(title:"Tabrilo test title",author:"Tabrilo test author")),
          try MacExports.pdfInformation(edited).contains("Tabrilo test title"),
          let clean = try PDFWork.rewrite(edited,destination:dir,mode:.metadata(title:"",author:"")),
          try PDFWork.Inspection(clean).trailer["/Info"] == nil,
          try !Data(contentsOf:clean).contains(Data("Tabrilo test title".utf8)) else { throw FileProblem("Full metadata rewrite failed.") }
    _ = try PDFWork.rewrite(fixture,destination:dir,mode:.compress(lossy:false))
    _ = try PDFWork.rewrite(fixture,destination:dir,mode:.compress(lossy:true))

    let art = dir.appendingPathComponent("private.png")
    try makeMediaFixture(art)
    try checkOrientationAndAlpha(dir)
    let bitmap = try MacExports.image(art)
    var edit = ImageRecipe()
    edit.marks = [ImageMark(tool:.redact,points:[CGPoint(x:0.2,y:0.25),CGPoint(x:0.6,y:0.75)])]
    let bytes = try MacExports.encoded(edit.render(bitmap),type:.png)
    _ = try MacExports.saveBytes(bytes,source:art,destination:dir,suffix:" redacted",ext:".png")
    edit.crop = CGRect(x:0.1,y:0,width:0.8,height:1); edit.turns = 1; edit.flipY = true; edit.width = 72
    edit.brightness = 0.05; edit.contrast = 1.1; edit.saturation = 0.6
    let transformed = try edit.render(bitmap)
    _ = try MacExports.saveBytes(MacExports.encoded(transformed,type:.png),source:art,destination:dir,suffix:" transformed",ext:".png")
    guard transformed.width == 72 else { throw FileProblem("Transformed mask output has unexpected dimensions.") }
    let jpeg = try MacExports.run("convert.jpg",urls:[art],combined:dir)
    let cleanJPEG = try MacExports.run("image.metadata",urls:jpeg,combined:dir)
    guard let checkJPEG = CGImageSourceCreateWithURL(cleanJPEG[0] as CFURL,nil),CGImageSourceGetType(checkJPEG) as String? == UTType.jpeg.identifier else { throw FileProblem("Clean JPEG format changed.") }
    let webp = try MacExports.run("convert.webp",urls:[art],combined:dir)
    for u in [webp[0],jpeg[0],art,input.deletingLastPathComponent().appendingPathComponent("color.heic")] { _ = try MacExports.image(u) }
    for (type,ext) in [(UTType.bmp,"bmp"),(.tiff,"tiff")] {
        let file = dir.appendingPathComponent("fixture."+ext)
        try MacExports.encoded(bitmap,type:type).write(to:file); _ = try MacExports.image(file)
    }
    let two = dir.appendingPathComponent("two-pages.tiff")
    guard let destination = CGImageDestinationCreateWithURL(two as CFURL,UTType.tiff.identifier as CFString,2,nil) else { throw FileProblem("Cannot create TIFF fixture.") }
    CGImageDestinationAddImage(destination,bitmap,nil); CGImageDestinationAddImage(destination,bitmap,nil)
    guard CGImageDestinationFinalize(destination) else { throw FileProblem("Failed to finalize TIFF.") }
    do { _ = try MacExports.image(two); throw CocoaError(.validationMultipleErrors) } catch is FileProblem { }

    let qrURL = dir.appendingPathComponent("multiple QR.png"), context = try MacExports.pixels(600,300,white:true)
    context.interpolationQuality = .none
    for (index,string) in ["Unicode café 🙂","https://example.invalid/explicit"].enumerated() {
        let filter = CIFilter(name:"CIQRCodeGenerator",parameters:["inputMessage":Data(string.utf8),"inputCorrectionLevel":"M"])
        guard let ci = filter?.outputImage, let qr = ImageRecipe.ci.createCGImage(ci,from:ci.extent) else { throw FileProblem("QR fixture generation failed.") }
        context.draw(qr,in:CGRect(x:index*300+24,y:24,width:246,height:246))
    }
    guard let qrBitmap = context.makeImage() else { throw FileProblem("QR fixture rendering failed.") }
    try MacExports.encoded(qrBitmap,type:.png).write(to:qrURL)
    let qrPDF = try ImagePDF.write([qrURL,qrURL],destination:dir,options:.init())
    let hits = try QRScan.read([qrURL]); let pageHits = try QRScan.read([qrPDF],pages:[2])
    let expected: Set<String> = ["Unicode café 🙂","https://example.invalid/explicit"]
    guard Set(hits.map(\.text)) == expected, hits.count == 2, hits.allSatisfy({$0.position.width>0 && $0.page == nil}),
          Set(pageHits.map(\.text)) == expected, pageHits.count == 2, pageHits.allSatisfy({$0.page == 2}),
          try QRScan.read([art]).isEmpty, SHA256.hash(data:try Data(contentsOf:fixture)) == original else { throw FileProblem("QR text, attribution or input preservation failed.") }
    if retained != nil { print("Media evidence: \(dir.path)") }
}

func makeMediaFixture(_ url: URL, drawing: ((CGContext) -> Void)? = nil) throws {
    let context = try MacExports.pixels(100,80,white:false)
    context.setFillColor(CGColor(srgbRed:0.8,green:0.2,blue:0.4,alpha:1)); context.fill(CGRect(x:0,y:0,width:100,height:80))
    drawing?(context)
    guard let bitmap = context.makeImage(),let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw FileProblem("Cannot create image fixture.") }
    let properties: [CFString:Any] = [kCGImagePropertyPNGDictionary:[kCGImagePropertyPNGAuthor:"PRIVATE TEST TAG"]]
    CGImageDestinationAddImage(destination,bitmap,properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw FileProblem("Cannot create fixture.") }
}


private func checkIndirectPDF(_ original: URL, folder: URL) throws {
    let baseline = try PDFWork.Inspection(original)
    guard let root = baseline.trailer["/Root"] as? String, var catalog = baseline.resolve(root) as? PDFWork.Object,
          let page = baseline.resolve(baseline.pages[0]) as? PDFWork.Object,
          let annotations = baseline.resolve(page["/Annots"]) as? [String], let ref = annotations.first,
          var link = baseline.resolve(ref) as? PDFWork.Object, var action = baseline.resolve(link["/A"]) as? PDFWork.Object,
          let maxID = baseline.header["maxobjectid"] as? Int else { throw FileProblem("Invalid test fixture.") }
    let view = "\(maxID+1) 0 R", uri = "\(maxID+2) 0 R"
    catalog["/OpenAction"] = view; action["/URI"] = uri; link["/A"] = action
    var changes: PDFWork.Object = ["obj:"+root:["value":catalog],"obj:"+ref:["value":link],
        "obj:"+view:["value":[baseline.pages[0],"/Fit"]],"obj:"+uri:["value":"u:https://example.invalid/"]]
    for unsafeURI in [false,true] {
        if unsafeURI { changes["obj:"+uri] = ["value":"u:file:///unavailable"] }
        let json = folder.appendingPathComponent("test-patch.json")
        let source = folder.appendingPathComponent(unsafeURI ? "unsupported-link.pdf" : "passive-opening.pdf")
        try JSONSerialization.data(withJSONObject:["qpdf":[baseline.header,changes]]).write(to:json)
        _ = try MediaWork.invoke("qpdf/bin/qpdf",[original.path,"--update-from-json="+json.path,source.path])
        try FileManager.default.removeItem(at:json)
        let check = try PDFWork.Inspection(source)
        guard check.initialView, check.interactive == unsafeURI else { throw FileProblem("Indirect URL or opening view was misclassified.") }
        if !unsafeURI {
            do { try check.allowRewrite(assembly:true); throw CocoaError(.validationMultipleErrors) } catch is FileProblem {}
            _ = try PDFWork.assemble([[PageChoice(source:source,page:1)]],destination:folder,stem:"confirmed assembly",discardInitialView:true)
        }
    }
}

private func checkPDFSnapshot(_ fixture: URL, folder: URL) throws {
    let source = folder.appendingPathComponent("changing source.pdf")
    try FileManager.default.copyItem(at: fixture, to: source)
    do {
        _ = try PDFWork.InputSnapshot(source, byteLimit: 1)
        throw FileProblem("PDF snapshot accepted an over-budget source.")
    } catch let error as FileProblem where error.message.contains("per-file") {}

    let replacement = Data("Independent replacement for a synthetic source".utf8)
    let privateFile: URL
    do {
        var inputs = PDFWork.Inputs()
        let captured = try inputs.capture(source)
        privateFile = captured.url
        let before = try PDFWork.Inspection(privateFile)
        try replacement.write(to: source, options: .atomic)
        guard try inputs.capture(source) === captured,
              let rewritten = try PDFWork.rewrite(source, destination: folder, mode: .metadata(title: "Snapshot", author: ""), inputs: inputs),
              rewritten.lastPathComponent == "changing source properties.pdf",
              try PDFWork.Inspection(rewritten).pages.count == before.pages.count else {
            throw FileProblem("PDF rewrite used a different input from preflight.")
        }
        let page = PageChoice(source: source, page: 1)
        let assembled = try PDFWork.assemble([[page, page]], destination: folder, stem: "snapshot-assembly", inputs: inputs)
        let rendered = try PDFWork.exportImages(source, destination: folder, pages: [1], dpi: 36, jpg: false, inputs: inputs)
        guard try PDFWork.Inspection(assembled).pages.count == 2,
              FileManager.default.fileExists(atPath: rendered.appendingPathComponent("Page 0001.png").path),
              try QRScan.read([source], pages: [1], inputs: inputs).isEmpty,
              try Data(contentsOf: source) == replacement else {
            throw FileProblem("A PDF export or scan reopened the replaced source.")
        }
    }
    guard !FileManager.default.fileExists(atPath: privateFile.path) else { throw FileProblem("PDF snapshot outlived its consumers.") }
}

private func checkOrientationAndAlpha(_ folder: URL) throws {
    let frame = try MacExports.pixels(30,20,white:false)
    frame.setFillColor(CGColor(srgbRed:1,green:0,blue:0,alpha:1))
    frame.fill(CGRect(x:0,y:0,width:10,height:20))
    guard let raw = frame.makeImage() else { throw FileProblem("Orientation fixture failed.") }
    let source = folder.appendingPathComponent("oriented.tiff")
    guard let encoder = CGImageDestinationCreateWithURL(source as CFURL,UTType.tiff.identifier as CFString,1,nil) else { throw FileProblem("TIFF fixture failed.") }
    CGImageDestinationAddImage(encoder,raw,[kCGImagePropertyOrientation:6] as CFDictionary)
    guard CGImageDestinationFinalize(encoder) else { throw FileProblem("TIFF fixture failed.") }
    let normalized = try MacExports.image(source)
    guard normalized.width == 20, normalized.height == 30 else { throw FileProblem("Image orientation was ignored.") }
    _ = try MacExports.run("convert.jpg",urls:[source],combined:folder)
    _ = try MacExports.run("convert.png",urls:[source],combined:folder)
}

private func checkPageRasterScale(_ folder: URL) throws {
    var media = CGRect(x:0,y:0,width:200,height:120)
    let template = folder.appendingPathComponent("geometry-template.pdf")
    guard let writer = CGContext(template as CFURL,mediaBox:&media,nil) else { throw FileProblem("Cannot create raster geometry fixture.") }
    writer.beginPDFPage(nil)
    writer.setFillColor(CGColor(gray:0,alpha:1)); writer.fill(CGRect(x:40,y:30,width:10,height:20))
    writer.endPDFPage(); writer.closePDF()
    let letter = folder.appendingPathComponent("letter.pdf")
    var letterBox = CGRect(x:0,y:0,width:612,height:792)
    guard let letterWriter = CGContext(letter as CFURL,mediaBox:&letterBox,nil) else { throw FileProblem("Cannot create Letter fixture.") }
    letterWriter.beginPDFPage(nil); letterWriter.fill(CGRect(x:4,y:4,width:8,height:8)); letterWriter.endPDFPage(); letterWriter.closePDF()
    guard let letterDoc = PDFDocument(url:letter), let letterPage = letterDoc.page(at:0) else { throw FileProblem("Cannot open Letter fixture.") }
    let letterBitmap = try PDFWork.pageBitmap(letterPage,dpi:150)
    guard letterBitmap.width == 1_275, letterBitmap.height == 1_650 else { throw FileProblem("Letter raster must be 1,275 by 1,650 pixels at 150 DPI.") }
    let details = try PDFWork.Inspection(template), ref = details.pages[0]
    guard var page = details.resolve(ref) as? PDFWork.Object else { throw FileProblem("Missing fixture page.") }
    for (rotate,unit) in [(0,1),(90,1),(90,2)] {
        page["/CropBox"] = [20,10,180,110]; page["/Rotate"] = rotate; page["/UserUnit"] = unit
        let name = "geometry-\(rotate)-\(unit)"
        let source = folder.appendingPathComponent(name+".pdf"), patch = folder.appendingPathComponent(name+".json")
        guard let lastID = details.header["maxobjectid"] as? Int else { throw FileProblem("Invalid fixture object count.") }
        let annot = "\(lastID+1) 0 R", appearance = "\(lastID+2) 0 R"
        page["/Annots"] = [annot]
        let square: PDFWork.Object = ["/Type":"/Annot","/Subtype":"/Square","/Rect":[60,20,80,35],"/F":4,"/AP":["/N":appearance]]
        let form: PDFWork.Object = ["/Type":"/XObject","/Subtype":"/Form","/BBox":[0,0,20,15],
            "/Resources":["/ExtGState":["/fade":["/ca":0.5]]]]
        let stream: PDFWork.Object = ["dict":form,"data":Data("/fade gs 0 0 1 rg 0 0 20 15 re f".utf8).base64EncodedString()]
        let patchData: PDFWork.Object = ["obj:"+ref:["value":page],"obj:"+annot:["value":square],"obj:"+appearance:["stream":stream]]
        try JSONSerialization.data(withJSONObject:["qpdf":[details.header,patchData]]).write(to:patch)
        _ = try MediaWork.invoke("qpdf/bin/qpdf",[template.path,"--update-from-json="+patch.path,source.path])
        for dpi in [36.0,72,150] {
            let output = try PDFWork.exportImages(source,destination:folder,pages:nil,dpi:dpi,jpg:false)
            guard let bitmap = NSBitmapImageRep(data:try Data(contentsOf:output)) else { throw FileProblem("Cannot inspect exported geometry.") }
            let scale = dpi*Double(unit)/72
            let extent = rotate == 0 ? CGSize(width:160,height:100) : CGSize(width:100,height:160)
            guard bitmap.pixelsWide == Int(ceil(extent.width*scale)), bitmap.pixelsHigh == Int(ceil(extent.height*scale)) else { throw FileProblem("Incorrect raster dimensions.") }
            // All four edges must coincide with the known mark, in top-left raster coordinates.
            let expected = rotate == 0 ? CGRect(x:20,y:60,width:10,height:20) : CGRect(x:20,y:20,width:20,height:10)
            let inner = CGRect(x:expected.minX*scale,y:expected.minY*scale,width:expected.width*scale,height:expected.height*scale)
            let apCenter = rotate == 0 ? CGPoint(x:50,y:82.5) : CGPoint(x:17.5,y:50)
            guard bitmap.bitsPerSample == 8, (3...4).contains(bitmap.samplesPerPixel) else { throw FileProblem("Unexpected PNG sample layout.") }
            var sample = [Int](repeating:0,count:bitmap.samplesPerPixel)
            bitmap.getPixel(&sample,atX:Int(apCenter.x*scale),y:Int(apCenter.y*scale))
            guard (125...130).contains(sample[0]), (125...130).contains(sample[1]), sample[2] > 250
            else { throw FileProblem("Annotation appearance missing, displaced or drawn twice.") }
            let x = Int(inner.midX), y = Int(inner.midY)
            func dark(_ x: Int, _ y: Int) -> Bool {
                guard let color = bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else { return false }
                return max(color.redComponent,color.greenComponent,color.blueComponent) < 0.5
            }
            let xs = (0..<bitmap.pixelsWide).filter { dark($0,y) }
            let ys = (0..<bitmap.pixelsHigh).filter { dark(x,$0) }
            guard let left = xs.first, let right = xs.last, let top = ys.first, let bottom = ys.last,
                  abs(Double(left)-inner.minX) <= 1, abs(Double(right+1)-inner.maxX) <= 1,
                  abs(Double(top)-inner.minY) <= 1, abs(Double(bottom+1)-inner.maxY) <= 1 else {
                throw FileProblem("Raster content has incorrect placement or scale at \(dpi) DPI, rotation \(rotate), unit \(unit).")
            }
        }
    }
}

private func checkAnnotationPixels(_ source: URL, folder: URL) throws {
    let pixels = try PDFWork.exportImages(source,destination:folder,pages:[1],dpi:72,jpg:false)
    let rendered = pixels.appendingPathComponent("Page 0001.png")
    guard let note = NSBitmapImageRep(data:try Data(contentsOf:rendered)) else { throw FileProblem("Cannot read the passive note fixture.") }
    // The committed note has no AP: the renderer generates its icon. The exact
    // artwork is OS-dependent. Require visible ink within the annotation's box.
    var ink = 0
    for y in 411..<455 {
        for x in 35..<72 {
            if let c = note.colorAt(x:x,y:y)?.usingColorSpace(.sRGB), min(c.redComponent,c.greenComponent,c.blueComponent) < 0.75 { ink += 1 }
        }
    }
    guard ink > 8 else { throw FileProblem("The passive note disappeared from the rendered page.") }
}
