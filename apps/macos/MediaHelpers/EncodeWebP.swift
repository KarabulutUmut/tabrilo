import Foundation
import ImageIO
import CoreGraphics

// Only the app's normalized PNG crosses this process boundary. libwebp accepts
// straight RGBA, while Quartz's bitmap context stores premultiplied RGBA.
func encode(_ input: URL, _ output: URL) throws {
    guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
          CGImageSourceGetCount(source) == 1,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width <= 16_383, image.height <= 16_383,
          image.width > 0, image.height > 0, image.width <= 45_000_000 / image.height,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: image.width, height: image.height,
              bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
          let data = context.data else { throw CocoaError(.fileReadCorruptFile) }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    for i in stride(from: 0, to: image.height * context.bytesPerRow, by: 4) {
        let alpha = Int(pixels[i+3])
        if alpha != 0 && alpha != 255 {
            for c in 0..<3 { pixels[i+c] = UInt8(clamping: (Int(pixels[i+c])*255 + alpha/2)/alpha) }
        }
    }
    var encoded: UnsafeMutablePointer<UInt8>?
    let count = WebPEncodeLosslessRGBA(pixels, Int32(image.width), Int32(image.height), Int32(context.bytesPerRow), &encoded)
    guard count > 0, let encoded else { throw CocoaError(.fileWriteUnknown) }
    defer { WebPFree(encoded) }
    try Data(bytesNoCopy: encoded, count: count, deallocator: .none).write(to: output, options: .withoutOverwriting)
}
guard CommandLine.arguments.count == 3 else { exit(2) }
do {
    try encode(URL(fileURLWithPath: CommandLine.arguments[1]), URL(fileURLWithPath: CommandLine.arguments[2]))
} catch { exit(1) }
