import Foundation
import Darwin
import CoreGraphics
import PDFKit
import UniformTypeIdentifiers

struct PageChoice: Hashable, Sendable {
    let source: URL
    let page: Int
    var rotation = 0
}

enum PDFWork {
    typealias Object = [String: Any]
    enum Rewrite: Sendable {
        case metadata(title: String, author: String)
        case compress(lossy: Bool)
    }

    // One immutable private file backs every parser and processor used for this input.
    // Jobs and editors share ownership until the last preview or export has finished.
    final class InputSnapshot: Sendable {
        let url: URL
        let byteCount: Int

        init(_ source: URL, byteLimit: Int) throws {
            try Task.checkCancellation()
            let input = try PinnedFile(open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC))
            defer { withExtendedLifetime(input) {} }
            let before = try input.info
            guard before.st_mode & S_IFMT == S_IFREG, before.st_size > 0,
                  before.st_size <= byteLimit else {
                throw FileProblem("Choose a regular PDF within the 512 MiB per-file and 1 GiB combined limits.")
            }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("tabrilo-pdf-" + UUID().uuidString + ".pdf")
            let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o400)
            guard fd >= 0 else { throw fileSystemError() }
            let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                var disk = statfs()
                guard fstatfs(fd, &disk) == 0, disk.f_bsize > 0,
                      disk.f_bavail > UInt64(before.st_size + (64 << 20)) / UInt64(disk.f_bsize) else {
                    throw FileProblem("Insufficient temporary disk space to inspect this PDF.")
                }
                let reader = FileHandle(fileDescriptor: input.fd, closeOnDealloc: false)
                var total = 0
                while true {
                    try Task.checkCancellation()
                    guard let data = try reader.read(upToCount: 256 << 10), !data.isEmpty else { break }
                    guard data.count <= Int(before.st_size) - total else { throw FileProblem("The PDF changed while reading.") }
                    try writer.write(contentsOf: data)
                    total += data.count
                }
                try writer.close()
                guard total == before.st_size, sameSnapshot(before, try input.info) else { throw FileProblem("The PDF changed while reading.") }
                url = file
                byteCount = total
            } catch {
                _ = unlink(file.path)
                throw error
            }
        }

        deinit { _ = unlink(url.path) }

        func checkedDocument() throws -> PDFDocument {
            let inspection = try Inspection(url)
            guard !inspection.interactive else { throw FileProblem("Active content or external resources are unsupported.") }
            guard let document = PDFDocument(url:url), !document.isEncrypted,
                  document.pageCount == inspection.pages.count else { throw FileProblem("Choose an unencrypted PDF with up to 2,000 pages.") }
            return document
        }
    }

    struct Inputs: Sendable {
        private var files = [URL: InputSnapshot]()
        private var bytes = 0
        subscript(source: URL) -> InputSnapshot? { files[source] }

        mutating func capture(_ source: URL) throws -> InputSnapshot {
            try Task.checkCancellation()
            if let existing = files[source] { return existing }
            let snapshot = try InputSnapshot(source, byteLimit: min(512 << 20, (1 << 30) - bytes))
            files[source] = snapshot
            bytes += snapshot.byteCount
            return snapshot
        }
    }

    struct Inspection {
        let pages: [String]
        let objects: Object
        let header: Object
        let outlines: [Object]
        let trailer: Object
        let signed, encrypted, interactive, pageExtras, initialView, forms: Bool

        init(_ source: URL, permitURI: ((String) -> Bool)? = nil) throws {
            guard try MacExports.size(source) <= 512*1024*1024 else { throw FileProblem("PDF exceeds 512 MiB.") }
            let bytes = try MediaWork.invoke("qpdf/bin/qpdf", ["--json","--json-stream-data=none",source.path],limit:32*1024*1024)
            guard let info = try JSONSerialization.jsonObject(with:bytes) as? Object,
                  let parts = info["qpdf"] as? [Object], parts.count == 2,
                  let records = info["pages"] as? [Object], (1...2000).contains(records.count),
                  let trailer = (parts[1]["trailer"] as? Object)?["value"] as? Object else { throw FileProblem("Unsupported PDF structure or page count.") }
            self.trailer = trailer; objects = parts[1]; header = parts[0]
            pages = records.compactMap { $0["object"] as? String }
            guard pages.count == records.count else { throw FileProblem("Missing page references.") }
            outlines = info["outlines"] as? [Object] ?? []
            encrypted = (info["encrypt"] as? Object)?["encrypted"] as? Bool == true
            forms = (info["acroform"] as? Object)?["hasacroform"] as? Bool == true
            var signature = false, active = false, extras = false, initial = false
            func resolve(_ value: Any?) -> Any? {
                guard let ref = value as? String, let obj = parts[1]["obj:"+ref] as? Object else { return value }
                return obj["value"]
            }
            func visit(_ obj: Any) {
                if let array = obj as? [Any] { for value in array { visit(value) }; return }
                guard let d = obj as? Object else { return }
                if d["/ByteRange"] != nil || d["/DocMDP"] != nil || [resolve(d["/FT"]), resolve(d["/Type"])].contains(where:{ $0 as? String == "/Sig" }) { signature = true }
                if d["/AA"] != nil || d["/JS"] != nil || d["/JavaScript"] != nil || d["/RichMedia"] != nil || d["/EF"] != nil || d["/XFA"] != nil ||
                    ["/Launch","/GoToR","/GoToE","/JavaScript","/SubmitForm","/ImportData","/Rendition","/RichMedia","/Movie","/Sound"].contains(resolve(d["/S"]) as? String ?? "") ||
                    resolve(d["/Type"]) as? String == "/Filespec" || d["/F"] != nil && d["/Length"] != nil { active = true }
                if resolve(d["/S"]) as? String == "/URI" {
                    let target = resolve(d["/URI"]) as? String ?? ""
                    if target.hasPrefix("u:") {
                        let address = String(target.dropFirst(2))
                        let parsed = URL(string: address)
                        let allowed = permitURI?(address) ??
                            (["http", "https"].contains(parsed?.scheme?.lowercased() ?? "") && parsed?.host?.isEmpty == false)
                        if !allowed { active = true }
                    } else { active = true }
                }
                if let opening = d["/OpenAction"] {
                    initial = true
                    if !(resolve(opening) is [Any]) { active = true }
                }
                if ["/Names","/StructTreeRoot","/Dests","/MarkInfo","/PageLabels","/OCProperties","/Collection","/Threads","/OutputIntents","/EmbeddedFiles"].contains(where:{ d[$0] != nil }) { extras = true }
                for value in d.values { visit(value) }
            }
            visit(parts[1])
            signed = signature; interactive = active; pageExtras = extras; initialView = initial
        }

        func resolve(_ value: Any?) -> Any? {
            guard let ref = value as? String, let object = objects["obj:"+ref] as? Object else { return value }
            return object["value"]
        }

        func allowRewrite(assembly: Bool, discardInitialView: Bool = false) throws {
            guard !signed, !encrypted else { throw FileProblem("A rewrite would change a signed or encrypted document.") }
            guard !interactive else { throw FileProblem("Active content or external resources are unsupported.") }
            if assembly && initialView && !discardInitialView { throw FileProblem("This file has a document opening destination. Confirm its removal to assemble pages.") }
            if assembly && (pageExtras || forms) { throw FileProblem("Page assembly cannot preserve this file's tags, form tree, name indexes or document-level settings.") }
        }
    }

    static func rewrite(_ url: URL, destination: URL?, mode: Rewrite, inputs: Inputs = Inputs()) throws -> URL? {
        var captured = inputs
        let input = try captured.capture(url)
        defer { withExtendedLifetime(input) {} }
        let inspection = try Inspection(input.url)
        try inspection.allowRewrite(assembly:false)
        let parent = destination ?? url.deletingLastPathComponent()
        return try MediaWork.staged(under:parent) { stage in
            let output = stage.appendingPathComponent("result.pdf")
            var arguments = [input.url.path,"--object-streams=generate","--recompress-flate"]
            let suffix: String
            switch mode {
            case .compress(let lossy):
                if lossy { arguments += ["--optimize-images", "--jpeg-quality=80"] }
                suffix = " compressed"
            case .metadata(let title, let author):
                let patchURL = stage.appendingPathComponent("properties.json")
                var trailer = inspection.trailer
                var changes = Object()
                if title.isEmpty && author.isEmpty { trailer.removeValue(forKey:"/Info") }
                else {
                    let infoRef = "\((inspection.header["maxobjectid"] as? Int ?? inspection.objects.count)+1) 0 R"
                    var fields = Object()
                    if !title.isEmpty { fields["/Title"] = "u:"+title }
                    if !author.isEmpty { fields["/Author"] = "u:"+author }
                    changes["obj:"+infoRef] = ["value":fields]; trailer["/Info"] = infoRef
                }
                changes["trailer"] = ["value":trailer]
                try JSONSerialization.data(withJSONObject:["qpdf":[inspection.header,changes]]).write(to:patchURL)
                arguments += ["--update-from-json="+patchURL.path,"--remove-metadata"]
                suffix = " properties"
            }
            _ = try MediaWork.invoke("qpdf/bin/qpdf",arguments+[output.path])
            try validate(output, count:inspection.pages.count)
            if case .compress = mode, try MacExports.size(output) >= input.byteCount { return nil }
            return try MacExports.publish(output,parent:parent,stem:url.deletingPathExtension().lastPathComponent+suffix,ext:".pdf")
        }
    }

    static func validate(_ file: URL, count: Int) throws {
        _ = try MediaWork.invoke("qpdf/bin/qpdf",["--check",file.path])
        guard CGPDFDocument(file as CFURL)?.numberOfPages == count else { throw FileProblem("PDF page count validation failed.") }
    }

    static func pageGeometry(_ page: CGPDFPage) throws -> (logical: CGRect, userUnit: CGFloat) {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        let sideways = abs(page.rotationAngle % 180) == 90
        let logical = CGRect(origin:.zero,size:sideways ? CGSize(width:box.height,height:box.width) : box.size)
        var unit: CGPDFReal = 1
        if let dictionary = page.dictionary {
            var entry: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary,"UserUnit",&entry) {
                guard CGPDFDictionaryGetNumber(dictionary,"UserUnit",&unit) else { throw FileProblem("Invalid PDF page unit.") }
            }
        }
        guard !box.isNull, !logical.isEmpty, unit.isFinite, unit > 0, unit <= 75_000 else { throw FileProblem("Invalid PDF page geometry.") }
        return (logical,unit)
    }

    static func pageBitmap(_ page: PDFPage, dpi: Double) throws -> CGImage {
        guard let raw = page.pageRef else { throw FileProblem("Missing PDF page.") }
        let geometry = try pageGeometry(raw)
        let scale = dpi * geometry.userUnit / 72
        func pixels(_ units: CGFloat) -> CGFloat {
            // Divide last so an integral result such as Letter at 150 DPI stays integral.
            let exact = units * geometry.userUnit * dpi / 72
            return abs(exact.rounded()-exact) <= 4*exact.ulp ? exact.rounded() : ceil(exact)
        }
        let w = pixels(geometry.logical.width), h = pixels(geometry.logical.height)
        guard w.isFinite, h.isFinite, w >= 1, h >= 1, w*h <= 20_000_000 else { throw FileProblem("PDF page exceeds 20 megapixels.") }
        let ctx = try MacExports.pixels(Int(w),Int(h),white:true)
        // Quartz centers a page at its native size when given a larger target.
        // Set physical scale explicitly and leave crop/rotation placement to Quartz.
        ctx.scaleBy(x:scale,y:scale)
        ctx.clip(to:geometry.logical)
        var annotations: CGPDFArrayRef?
        if let dictionary = raw.dictionary, CGPDFDictionaryGetArray(dictionary,"Annots",&annotations),
           let annotations, CGPDFArrayGetCount(annotations) > 0 {
            // PDFKit draws both page content and passive appearances, including
            // generated note icons. Its page draw applies its own crop and rotation.
            page.displaysAnnotations = true
            page.draw(with:.cropBox,to:ctx)
        } else {
            ctx.concatenate(raw.getDrawingTransform(.cropBox,rect:geometry.logical,rotate:0,preserveAspectRatio:true))
            ctx.drawPDFPage(raw)
        }
        guard let bitmap = ctx.makeImage() else { throw FileProblem("Cannot render PDF page.") }
        return bitmap
    }

    static func exportImages(_ url: URL, destination: URL?, pages: [Int]?, dpi: Double, jpg: Bool, inputs: Inputs = Inputs()) throws -> URL {
        guard (36...600).contains(dpi) else { throw FileProblem("Choose 36–600 DPI.") }
        var captured = inputs
        let input = try captured.capture(url)
        defer { withExtendedLifetime(input) {} }
        let doc = try input.checkedDocument()
        let numbers = pages ?? Array(1...doc.pageCount), ext = jpg ? ".jpg" : ".png"
        guard !numbers.isEmpty, numbers.count <= 2000, Set(numbers).count == numbers.count else { throw FileProblem("Choose distinct pages.") }
        let parent = destination ?? url.deletingLastPathComponent()
        return try MediaWork.staged(under:parent) { stage in
            let group = doc.pageCount > 1 || numbers.count > 1
            let draft = stage.appendingPathComponent("output")
            if group { try FileManager.default.createDirectory(at:draft,withIntermediateDirectories:false) }
            var total = 0
            for n in numbers {
                try autoreleasepool {
                    try Task.checkCancellation()
                    guard n >= 1, n <= doc.pageCount, let page = doc.page(at:n-1) else { throw FileProblem("Invalid page number.") }
                    let bitmap = try pageBitmap(page,dpi:dpi)
                    total += bitmap.width * bitmap.height
                    guard total <= 1_000_000_000 else { throw FileProblem("Page images exceed a billion total pixels.") }
                    let file = group ? draft.appendingPathComponent(String(format:"Page %04d",n)+ext) : draft
                    try MacExports.encoded(bitmap,type:jpg ? .jpeg : .png).write(to:file,options:.withoutOverwriting)
                }
            }
            return try MacExports.publish(draft,parent:parent,stem:url.deletingPathExtension().lastPathComponent+(group ? " pages":""),ext:group ? "" : ext)
        }
    }

    static func assemble(_ groups: [[PageChoice]], destination: URL?, stem: String, discardInitialView: Bool = false, inputs: Inputs = Inputs()) throws -> URL {
        guard let first = groups.first?.first, !groups.contains(where:\.isEmpty),
              groups.reduce(0,{ $0+$1.count }) <= 2000 else { throw FileProblem("Choose 1–2000 pages.") }
        let parent = destination ?? first.source.deletingLastPathComponent()
        return try MediaWork.staged(under:parent) { stage in
            let folder = stage.appendingPathComponent("parts",isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
            var inspections = [URL:Inspection]()
            var captured = inputs
            defer { withExtendedLifetime(captured) {} }
            for source in Set(groups.flatMap { $0.map(\.source) }) {
                let input = try captured.capture(source)
                let info = try Inspection(input.url)
                try info.allowRewrite(assembly:true,discardInitialView:discardInitialView)
                inspections[source] = info
            }
            var final: URL = folder
            for (part, group) in groups.enumerated() {
                try Task.checkCancellation()
                let job = stage.appendingPathComponent("assembly.pdf")
                let file = folder.appendingPathComponent(String(format:"Part %04d.pdf",part+1))
                var args = ["--empty","--pages"]
                for selection in group {
                    guard let input = captured[selection.source], let doc = inspections[selection.source], (1...doc.pages.count).contains(selection.page),
                          [0,90,180,270].contains(selection.rotation) else { throw FileProblem("Invalid page selection.") }
                    args += [input.url.path,String(selection.page)]
                }
                args.append("--")
                for (i, selection) in group.enumerated() where selection.rotation != 0 { args.append("--rotate=+\(selection.rotation):\(i+1)") }
                _ = try MediaWork.invoke("qpdf/bin/qpdf",args+[job.path])
                let draft = try Inspection(job)
                let patch = try navigation(group, sources:inspections, result:draft)
                if patch.isEmpty { try FileManager.default.moveItem(at:job,to:file) }
                else {
                    let change = stage.appendingPathComponent("mapping.json")
                    try JSONSerialization.data(withJSONObject:["qpdf":[draft.header,patch]]).write(to:change)
                    _ = try MediaWork.invoke("qpdf/bin/qpdf",[job.path,"--update-from-json="+change.path,file.path])
                    try FileManager.default.removeItem(at:job)
                }
                try validate(file,count:group.count)
                if groups.count == 1 { final = file }
            }
            return try MacExports.publish(final,parent:parent,stem:stem,ext:groups.count == 1 ? ".pdf" : "")
        }
    }

    private static func navigation(_ choices: [PageChoice], sources: [URL:Inspection], result: Inspection) throws -> Object {
        guard result.pages.count == choices.count, let largest = result.header["maxobjectid"] as? Int else { throw FileProblem("Invalid page mapping.") }
        var mapping = [URL:[String:String]](), changes = Object(), next = largest
        func fresh() -> String { next += 1; return "\(next) 0 R" }
        func put(_ ref: String, _ value: Object) { changes["obj:"+ref] = ["value":value] }
        for (i, choice) in choices.enumerated() {
            let ref = sources[choice.source]!.pages[choice.page-1]
            if mapping[choice.source]?[ref] == nil { mapping[choice.source,default:[:]][ref] = result.pages[i] }
        }
        for (i, c) in choices.enumerated() {
            let doc = sources[c.source]!
            guard let sourcePage = doc.resolve(doc.pages[c.page-1]) as? Object, var page = result.resolve(result.pages[i]) as? Object else { throw FileProblem("Missing PDF page dictionary.") }
            guard let original = doc.resolve(sourcePage["/Annots"]) as? [Any] else { continue }
            guard var annotations = result.resolve(page["/Annots"]) as? [Any], annotations.count == original.count else { throw FileProblem("Cannot match annotations.") }
            for j in original.indices {
                guard let annotation = doc.resolve(original[j]) as? Object, var rebuilt = result.resolve(annotations[j]) as? Object else { throw FileProblem("Unsupported annotation.") }
                let action = doc.resolve(annotation["/A"]) as? Object
                guard let target = annotation["/Dest"] ?? (doc.resolve(action?["/S"]) as? String == "/GoTo" ? action?["/D"] : nil) else { continue }
                guard var dest = doc.resolve(target) as? [Any], let ref = dest.first as? String else { throw FileProblem("Unsupported named link destination.") }
                rebuilt.removeValue(forKey:"/A"); rebuilt.removeValue(forKey:"/Dest")
                if let mapped = mapping[c.source]?[ref] { dest[0] = mapped; rebuilt["/Dest"] = dest }
                rebuilt["/P"] = result.pages[i]
                let new = fresh(); put(new,rebuilt); annotations[j] = new
            }
            page["/Annots"] = annotations; put(result.pages[i],page)
        }
        var bookmarks = [(String,[Any])]()
        var seen = Set<URL>()
        for choice in choices where seen.insert(choice.source).inserted {
            let doc = sources[choice.source]!
            for outline in doc.outlines {
                guard (outline["kids"] as? [Object] ?? []).isEmpty else { throw FileProblem("Nested outlines cannot be preserved when assembling pages.") }
                guard var dest = outline["dest"] as? [Any], let ref = dest.first as? String else { throw FileProblem("Unsupported outline destination.") }
                if let mapped = mapping[choice.source]?[ref] {
                    dest[0] = mapped; bookmarks.append((outline["title"] as? String ?? "",dest))
                }
            }
        }
        if !bookmarks.isEmpty {
            let root = fresh(), refs = bookmarks.map { _ in fresh() }
            for (i,item) in bookmarks.enumerated() {
                var mark: Object = ["/Title":"u:"+item.0,"/Parent":root,"/Dest":item.1]
                if i > 0 { mark["/Prev"] = refs[i-1] }
                if i+1 < refs.count { mark["/Next"] = refs[i+1] }
                put(refs[i],mark)
            }
            put(root,["/Type":"/Outlines","/Count":refs.count,"/First":refs[0],"/Last":refs[refs.count-1]])
            guard let catalogRef = result.trailer["/Root"] as? String, var catalog = result.resolve(catalogRef) as? Object else { throw FileProblem("Missing PDF catalog.") }
            catalog["/Outlines"] = root; put(catalogRef,catalog)
        }
        return changes
    }
}
