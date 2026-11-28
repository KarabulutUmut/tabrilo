import AppKit
import UniformTypeIdentifiers

// An independent AppKit text client. Exercise NSTextView's native paste action
// and decode the attachment produced by the receiving application's paste path.
@main
@MainActor
struct PasteReceiver {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileWriteInvalidFileName) }
        let target = URL(fileURLWithPath:CommandLine.arguments[1])
        guard !FileManager.default.fileExists(atPath:target.path) else { throw CocoaError(.fileWriteFileExists) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:360,height:250),
            styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title = "Tabrilo synthetic paste receiver"
        let text = NSTextView(frame:window.contentView!.bounds)
        text.isRichText = true; text.importsGraphics = true; text.isEditable = true
        window.contentView = text; window.center(); window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text); text.paste(nil)
        guard let store = text.textStorage,store.length > 0,
              let item = store.attribute(.attachment,at:0,effectiveRange:nil) as? NSTextAttachment,
              let image = item.image ?? (item.attachmentCell as? NSCell)?.image,
              let tiff = image.tiffRepresentation, let repr = NSBitmapImageRep(data:tiff),
              let data = repr.representation(using:.png,properties:[:]) else { throw CocoaError(.fileReadCorruptFile) }
        try data.write(to:target,options:.withoutOverwriting)
        print("Native NSTextView pasted an image attachment, \(repr.pixelsWide) × \(repr.pixelsHigh).")
    }
}

