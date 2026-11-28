import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

struct FileProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum MacExports {
    static let imageExtensions: Set<String> = ["png","jpg","jpeg","bmp","tif","tiff","heic","heif","webp"]
    static let editCommands = ["image.edit", "image.annotate", "image.crop", "image.frame", "image.redact", "image.share"]
    static func targets(_ urls: [URL], spec: WheelSpec) -> [String] {
        guard !urls.isEmpty else { return [] }
        return spec.conversion.filter { id in
            guard id != "convert.webp" || FileManager.default.isExecutableFile(atPath: MediaWork.helper("TabriloWebP").path) else { return false }
            return urls.allSatisfy { url in
                let ext = url.pathExtension.lowercased()
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
                if ext == "pdf" { return ["convert.jpg","convert.png"].contains(id) }
                return imageExtensions.contains(ext) && String(id.dropFirst(8)) != (ext == "jpeg" ? "jpg" : ext)
            }
        }
    }

    static func tools(_ urls: [URL], spec: WheelSpec) -> [String] {
        guard !urls.isEmpty, urls.allSatisfy({ !$0.hasDirectoryPath }) else { return [] }
        let images = urls.allSatisfy { imageExtensions.contains($0.pathExtension.lowercased()) }
        let pdfs = urls.allSatisfy { $0.pathExtension.lowercased() == "pdf" }
        return spec.tools.filter { id in
            switch id {
            case "image.compress", "image.metadata": return images
            case "pdf.compress": return pdfs
            case "pdf.merge": return pdfs && urls.count > 1
            case "pdf.split", "pdf.organize", "pdf.metadata": return pdfs && urls.count == 1
            case "qr.read": return urls.allSatisfy { imageExtensions.contains($0.pathExtension.lowercased()) || $0.pathExtension.lowercased() == "pdf" }
            default: return images && urls.count == 1 && editCommands.contains(id)
            }
        }
    }

    static func pdfInformation(_ url: URL) throws -> String {
        guard let document = CGPDFDocument(url as CFURL), document.isUnlocked else { throw FileProblem("Choose an unlocked PDF.") }
        var fields = ["\(document.numberOfPages) pages"]
        if let info = document.info {
            for key in ["Title", "Author", "Subject", "Creator", "Producer"] {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(info,key,&value), let value, let text = CGPDFStringCopyTextString(value) {
                    fields.append(key + " · " + String((text as String).prefix(250)))
                }
            }
        }
        return fields.joined(separator: "\n")
    }

    static func source(_ url: URL) throws -> (CGImageSource, [CFString: Any], Int, Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?,
              [UTType.png, .jpeg, .bmp, .tiff, .heic, .heif, .webP].contains(where: { $0.identifier == type }),
              CGImageSourceGetCount(src) == 1,
              let meta = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString: Any],
              let width = meta[kCGImagePropertyPixelWidth] as? Int, let height = meta[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 45_000_000 / height else { throw FileProblem("Choose a supported single-frame image under 45 megapixels.") }
        return (src, meta, width, height)
    }

    static func image(_ url: URL, maxEdge: Int? = nil) throws -> CGImage {
        let (src, _, width, height) = try source(url)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:min(maxEdge ?? Int.max,max(width,height))]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary) else { throw FileProblem("Cannot decode image.") }
        return bitmap
    }

    static func pixels(_ width: Int, _ height: Int, white: Bool) throws -> CGContext {
        guard width > 0, height > 0, width <= 45_000_000 / height, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw FileProblem("Image exceeds render limits.") }
        if white { context.setFillColor(CGColor(gray:1,alpha:1)); context.fill(CGRect(x:0,y:0,width:width,height:height)) }
        return context
    }

    static func encoded(_ image: CGImage, type: UTType, quality: Double = 0.88) throws -> Data {
        let context = try pixels(image.width,image.height,white:type == .jpeg)
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        let data = NSMutableData()
        guard let output = context.makeImage(),
              let target = CGImageDestinationCreateWithData(data, type.identifier as CFString,1,nil)
        else { throw FileProblem("Cannot create output image.") }
        CGImageDestinationAddImage(target,output,[kCGImageDestinationLossyCompressionQuality:quality,
            kCGImageDestinationEmbedThumbnail:false] as CFDictionary)
        guard CGImageDestinationFinalize(target), let check = CGImageSourceCreateWithData(data,nil),
              CGImageSourceGetType(check) as String? == type.identifier, CGImageSourceGetCount(check) == 1,
              let decoded = CGImageSourceCreateImageAtIndex(check,0,nil), decoded.width == image.width, decoded.height == image.height
        else { throw FileProblem("Exported image failed validation.") }
        if type == .png {
            // Image I/O may synthesize an EXIF IFD for sRGB and dimensions. That
            // fixed IFD is allowed. Reject unfamiliar metadata from a future encoder.
            guard let properties = CGImageSourceCopyPropertiesAtIndex(check,0,nil) as? [String:Any],
                  Set(properties.keys).isSubset(of:["ColorModel","Depth","HasAlpha","PixelHeight","PixelWidth","ProfileName","{Exif}","{PNG}"]) else {
                throw FileProblem("PNG contains unexpected metadata.")
            }
            let exif = properties["{Exif}"] as? [String:Any] ?? [:]
            guard Set(exif.keys).isSubset(of:["ColorSpace","PixelXDimension","PixelYDimension"]),
                  (exif["ColorSpace"] as? Int ?? 1) == 1,
                  (exif["PixelXDimension"] as? Int ?? image.width) == image.width,
                  (exif["PixelYDimension"] as? Int ?? image.height) == image.height,
                  Set((properties["{PNG}"] as? [String:Any] ?? [:]).keys).isSubset(of:["Chromaticities","Gamma","InterlaceType","sRGBIntent"])
            else { throw FileProblem("PNG failed its color and dimensions metadata policy.") }
        }
        return data as Data
    }

    static func publish(_ draft: URL, parent: URL, stem: String, ext: String) throws -> URL {
        for i in 1...1000 {
            try Task.checkCancellation()
            let candidate = parent.appendingPathComponent(stem + (i == 1 ? "" : " (\(i))") + ext)
            if renamex_np(draft.path,candidate.path,UInt32(RENAME_EXCL)) == 0 { return candidate }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw FileProblem("No available output name.")
    }

    static func saveBytes(_ bytes: Data, source: URL, destination: URL?, suffix: String, ext: String) throws -> URL {
        let parent = destination ?? source.deletingLastPathComponent()
        return try MediaWork.staged(under: parent) { stage in
            let draft = stage.appendingPathComponent("output")
            try bytes.write(to:draft,options:.withoutOverwriting)
            return try publish(draft,parent:parent,stem:source.deletingPathExtension().lastPathComponent + suffix,ext:ext)
        }
    }

    static func run(_ id: String, urls: [URL], combined: URL?, jpegQuality: Double = 0.88) throws -> [URL] {
        guard let first = urls.first else { throw FileProblem("Select an input.") }
        if id == "convert.pdf" { return [try ImagePDF.write(urls.sorted { $0.path < $1.path }, destination: combined, options: .init())] }
        var outputs: [URL] = []
        for url in urls {
            try Task.checkCancellation()
            let parent = combined ?? url.deletingLastPathComponent()
            let stem = url.deletingPathExtension().lastPathComponent
            if id == "pdf.compress" {
                if let item = try PDFWork.rewrite(url, destination: combined, mode: .compress(lossy:false)) { outputs.append(item) }
            } else if url.pathExtension.lowercased() == "pdf" && ["convert.jpg","convert.png"].contains(id) {
                outputs.append(try PDFWork.exportImages(url, destination: combined, pages:nil, dpi:150, jpg:id == "convert.jpg"))
            } else {
                guard ["convert.webp","convert.jpg","convert.png","image.compress","image.metadata"].contains(id)
                else { throw FileProblem("Unsupported operation for \(first.lastPathComponent).") }
                let bitmap = try image(url)
                let sourceType = try source(url).0
                let inputType = CGImageSourceGetType(sourceType) as String?
                let ext: String
                if id.hasPrefix("convert.") { ext = String(id.dropFirst(8)) }
                else if id == "image.metadata" {
                    switch inputType {
                    case UTType.jpeg.identifier: ext = "jpg"
                    case UTType.png.identifier: ext = "png"
                    case UTType.tiff.identifier: ext = "tiff"
                    case UTType.heic.identifier: ext = "heic"
                    case UTType.bmp.identifier: ext = "bmp"
                    case UTType.webP.identifier: ext = "webp"
                    default: throw FileProblem("A clean copy of this format requires conversion. Choose Convert to PNG.")
                    }
                } else { ext = inputType == UTType.jpeg.identifier ? "jpg" : "png" }
                let result: URL? = try MediaWork.staged(under:parent) { stage in
                    let draft = stage.appendingPathComponent("output")
                    if ext == "webp" {
                        let normalized = stage.appendingPathComponent("normalized.png")
                        try encoded(bitmap,type:.png).write(to:normalized,options:.withoutOverwriting)
                        _ = try MediaWork.invoke("TabriloWebP",[normalized.path,draft.path])
                        guard let webp = CGImageSourceCreateWithURL(draft as CFURL,nil),
                              CGImageSourceGetType(webp) as String? == UTType.webP.identifier,
                              let decoded = CGImageSourceCreateImageAtIndex(webp,0,nil),
                              decoded.width == bitmap.width, decoded.height == bitmap.height else { throw FileProblem("WebP validation failed.") }
                    } else {
                        guard let type = UTType(filenameExtension:ext) else { throw FileProblem("Unsupported image format.") }
                        try encoded(bitmap,type:type,quality:type == .jpeg ? jpegQuality : 0.88).write(to:draft,options:.withoutOverwriting)
                    }
                    if id == "image.compress", try size(draft) >= size(url) { return nil }
                    let suffix = id == "image.compress" ? " compressed" : id == "image.metadata" ? " clean" : ""
                    return try publish(draft,parent:parent,stem:stem+suffix,ext:"."+ext)
                }
                if let result { outputs.append(result) }
            }
        }
        return outputs
    }

    static func size(_ url: URL) throws -> Int {
        guard let n = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize else { throw FileProblem("Cannot measure file size.") }
        return n
    }
}

struct ImagePDF {
    var page = CGSize(width:595.28,height:841.89)
    var margin: CGFloat = 24
    var fill = false

    static func write(_ urls: [URL], destination: URL?, options: ImagePDF) throws -> URL {
        guard let first = urls.first, urls.count <= 200, options.margin >= 0,
              options.margin*2 < min(options.page.width,options.page.height) else { throw FileProblem("Invalid page layout.") }
        let parent = destination ?? first.deletingLastPathComponent()
        return try MediaWork.staged(under:parent) { stage in
            var box = CGRect(origin:.zero,size:options.page)
            let draft = stage.appendingPathComponent("output.pdf")
            guard let ctx = CGContext(draft as CFURL,mediaBox:&box,nil) else { throw FileProblem("Cannot create PDF.") }
            let area = box.insetBy(dx:options.margin,dy:options.margin)
            var total = 0
            for url in urls {
                try autoreleasepool {
                    try Task.checkCancellation()
                    let bitmap = try MacExports.image(url)
                    total += bitmap.width * bitmap.height
                    guard total <= 200_000_000 else { throw FileProblem("Combined images exceed 200 megapixels.") }
                    let sx = area.width / CGFloat(bitmap.width), sy = area.height / CGFloat(bitmap.height)
                    let scale = options.fill ? max(sx,sy) : min(sx,sy)
                    let w = CGFloat(bitmap.width)*scale, h = CGFloat(bitmap.height)*scale
                    ctx.beginPDFPage(nil)
                    ctx.clip(to:area)
                    ctx.draw(bitmap,in:CGRect(x:box.midX-w/2,y:box.midY-h/2,width:w,height:h))
                    ctx.endPDFPage()
                }
            }
            ctx.closePDF()
            guard CGPDFDocument(draft as CFURL)?.numberOfPages == urls.count else { throw FileProblem("Invalid output PDF.") }
            return try MacExports.publish(draft,parent:parent,stem:first.deletingPathExtension().lastPathComponent,ext:".pdf")
        }
    }
}

