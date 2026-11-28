import Foundation
import CoreGraphics
import CoreImage
import CoreText

enum MarkTool: String, CaseIterable, Sendable {
    case select = "Select", crop = "Crop", redact = "Redact", rectangle = "Rectangle", ellipse = "Ellipse"
    case arrow = "Arrow", text = "Text", pen = "Freehand"
}

struct ImageMark: Equatable, Sendable {
    var tool: MarkTool
    var points: [CGPoint]
    var text = ""
    var rect: CGRect {
        guard let start = points.first else { return .zero }
        var minX = start.x, maxX = start.x, minY = start.y, maxY = start.y
        for p in points.dropFirst() {
            minX = min(minX,p.x); minY = min(minY,p.y); maxX = max(maxX,p.x); maxY = max(maxY,p.y)
        }
        return CGRect(x:minX,y:minY,width:maxX-minX,height:maxY-minY)
    }
}

struct ImageRecipe: Equatable, Sendable {
    var crop = CGRect(x:0,y:0,width:1,height:1)
    var marks: [ImageMark] = []
    var width = 0, height = 0, turns = 0
    var flipX = false, flipY = false
    var brightness = 0.0, contrast = 1.0, saturation = 1.0
    var padding = 0, radius = 0
    var gradient = false, shadow = false
    var tint = [CGFloat](arrayLiteral:0.09,0.35,0.34)
    static let ci = CIContext(options:[.cacheIntermediates:false])

    func render(_ input: CGImage, previewMax: Int? = nil) throws -> CGImage {
        let iw = CGFloat(input.width), ih = CGFloat(input.height)
        func pixelBounds(_ r: CGRect) -> CGRect {
            // Mapping an exact numeric endpoint through a normalized coordinate can
            // move it by a few floating-point ULPs. Snap only that rounding error.
            func snap(_ n: CGFloat) -> CGFloat { abs(n.rounded()-n) <= max(8*n.ulp,1e-12) ? n.rounded() : n }
            let x = floor(snap(r.minX*iw)), y = floor(snap(r.minY*ih))
            return CGRect(x:x,y:y,width:ceil(snap(r.maxX*iw))-x,height:ceil(snap(r.maxY*ih))-y)
        }
        let clipped = pixelBounds(crop).intersection(CGRect(x:0,y:0,width:iw,height:ih))
        guard clipped.width >= 1, clipped.height >= 1, width >= 0, height >= 0,
              (0...2000).contains(padding), (0...2000).contains(radius), (0...3).contains(turns),
              (-1...1).contains(brightness), (0...3).contains(contrast), (0...3).contains(saturation)
        else { throw FileProblem("Image settings exceed the supported range.") }
        let naturalW = turns % 2 == 0 ? clipped.width : clipped.height
        let naturalH = turns % 2 == 0 ? clipped.height : clipped.width
        let w = width > 0 ? CGFloat(width) : height > 0 ? (CGFloat(height)*naturalW/naturalH).rounded() : naturalW
        let h = height > 0 ? CGFloat(height) : width > 0 ? (CGFloat(width)*naturalH/naturalW).rounded() : naturalH
        let fw = w+2*CGFloat(padding), fh = h+2*CGFloat(padding)
        guard w >= 1, h >= 1, fw*fh <= 45_000_000 else { throw FileProblem("Edited image exceeds 45 megapixels.") }
        let factor = min(1,CGFloat(previewMax ?? Int.max)/max(fw,fh))
        let ctx = try MacExports.pixels(max(1,Int((fw*factor).rounded())),max(1,Int((fh*factor).rounded())),white:false)
        ctx.scaleBy(x:CGFloat(ctx.width)/fw,y:CGFloat(ctx.height)/fh)
        let inner = CGRect(x:CGFloat(padding),y:CGFloat(padding),width:w,height:h)
        let frameColor = CGColor(srgbRed:tint[0],green:tint[1],blue:tint[2],alpha:1)
        if padding > 0 {
            let frame = CGRect(x:0,y:0,width:fw,height:fh)
            ctx.setFillColor(frameColor); ctx.fill(frame)
            if gradient, let blend = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),
                colors:[frameColor,CGColor(gray:0.96,alpha:1)] as CFArray,locations:[0,1]) {
                ctx.drawLinearGradient(blend,start:frame.origin,end:CGPoint(x:fw,y:fh),options:[])
            }
        }
        let boundary = CGPath(roundedRect:inner,cornerWidth:min(CGFloat(radius),min(w,h)/2),cornerHeight:min(CGFloat(radius),min(w,h)/2),transform:nil)
        if shadow && padding > 0 {
            ctx.saveGState(); ctx.setShadow(offset:CGSize(width:0,height:-2),blur:CGFloat(padding)/3,color:CGColor(gray:0,alpha:0.7))
            ctx.setFillColor(CGColor(gray:0,alpha:1)); ctx.addPath(boundary); ctx.fillPath(); ctx.restoreGState()
        }
        ctx.addPath(boundary); ctx.clip()
        ctx.translateBy(x:inner.midX,y:inner.midY)
        ctx.scaleBy(x:(flipX ? -1:1)*w/naturalW,y:(flipY ? -1:1)*h/naturalH)
        ctx.rotate(by:-CGFloat(turns)*CGFloat.pi/2)
        ctx.translateBy(x:-clipped.midX,y:-clipped.midY)
        var bitmap = input
        if brightness != 0 || contrast != 1 || saturation != 1 {
            let image = CIImage(cgImage:input).applyingFilter("CIColorControls",parameters:[
                kCIInputSaturationKey:saturation,kCIInputBrightnessKey:brightness,kCIInputContrastKey:contrast])
            guard let adjusted = Self.ci.createCGImage(image,from:image.extent) else { throw FileProblem("Cannot apply image adjustments.") }
            bitmap = adjusted
        }
        let masks = marks.filter { $0.tool == .redact }
        func rect(_ mark: ImageMark) -> CGRect {
            pixelBounds(mark.rect)
        }
        let protectedRegions = try masks.map { mark -> CGRect in
            guard mark.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), !mark.rect.isEmpty else {
                throw FileProblem("A redaction must cover an area. Draw or resize the region.")
            }
            let covered = rect(mark).intersection(clipped)
            guard !covered.isNull, covered.width >= 1, covered.height >= 1 else {
                throw FileProblem("A redaction lies outside the cropped image. Adjust the crop or region.")
            }
            return rect(mark)
        }
        if !protectedRegions.isEmpty {
            let safe = try MacExports.pixels(input.width,input.height,white:false)
            safe.draw(bitmap,in:CGRect(x:0,y:0,width:iw,height:ih))
            safe.setShouldAntialias(false); safe.setBlendMode(.copy); safe.setFillColor(CGColor(gray:0,alpha:1))
            for region in protectedRegions { safe.fill(region) }
            guard let redacted = safe.makeImage() else { throw FileProblem("Could not replace protected pixels.") }
            bitmap = redacted
        }
        try Task.checkCancellation()
        ctx.draw(bitmap,in:CGRect(x:0,y:0,width:iw,height:ih))
        ctx.setLineWidth(max(2,min(iw,ih)/160)); ctx.setLineCap(.round)
        let ink = CGColor(srgbRed:0.86,green:0.18,blue:0.11,alpha:1)
        ctx.setStrokeColor(ink); ctx.setFillColor(ink)
        for mark in marks where mark.tool != .redact {
            let box = rect(mark)
            let points = mark.points.map { CGPoint(x:$0.x*iw,y:$0.y*ih) }
            guard let a = points.first, let b = points.last else { continue }
            switch mark.tool {
            case .rectangle: ctx.stroke(box)
            case .ellipse: ctx.strokeEllipse(in:box)
            case .text:
                let font = CTFontCreateWithName("Helvetica" as CFString,max(8,min(box.height,160)),nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string:mark.text,attributes:[
                    NSAttributedString.Key(kCTFontAttributeName as String):font,NSAttributedString.Key(kCTForegroundColorAttributeName as String):ink]))
                ctx.saveGState(); ctx.clip(to:box); ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x:box.minX,y:box.minY+CTFontGetDescent(font)); CTLineDraw(line,ctx); ctx.restoreGState()
            case .arrow:
                let angle = atan2(b.y-a.y,b.x-a.x), head = max(5,min(hypot(b.x-a.x,b.y-a.y)/3,min(iw,ih)/18))
                ctx.move(to:a); ctx.addLine(to:b)
                for delta in [-0.5,0.5] {
                    ctx.move(to:b); ctx.addLine(to:CGPoint(x:b.x-head*cos(angle+delta),y:b.y-head*sin(angle+delta)))
                }
                ctx.strokePath()
            case .pen:
                ctx.beginPath(); ctx.move(to:a); for p in points.dropFirst() { ctx.addLine(to:p) }; ctx.strokePath()
            default: break
            }
        }
        // Seal mask coverage in the same transform after resampling.
        ctx.setShouldAntialias(false); ctx.setBlendMode(.copy); ctx.setFillColor(CGColor(gray:0,alpha:1))
        for region in protectedRegions { ctx.fill(region) }
        guard let output = ctx.makeImage() else { throw FileProblem("Could not render edited image.") }
        return output
    }
}

