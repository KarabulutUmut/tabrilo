import AppKit
import ImageIO

typealias EditorSubmit = (String, URL?, @escaping @Sendable () throws -> [URL]) -> Void

@MainActor
final class EditorButton: NSButton {
    var invoke: () -> Void
    init(_ name: String, _ action: @escaping () -> Void) {
        self.invoke = action
        super.init(frame:.zero)
        title = name; bezelStyle = .rounded; target = self; self.action = #selector(pressed)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { invoke() }
}

@MainActor
class ToolWindow: NSWindowController, NSWindowDelegate {
    let root = NSStackView(), footer = NSStackView()
    let feedback = NSTextField(wrappingLabelWithString:"")
    var onClose: (() -> Void)?
    var previewTask: Task<Void,Never>?
    init(_ title: String, size: NSSize = NSSize(width:800,height:540)) {
        let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        super.init(window:window)
        window.isReleasedWhenClosed = false; window.delegate = self; window.title = title
        window.minSize = NSSize(width:min(540,size.width),height:min(380,size.height))
        window.center()
        root.orientation = .vertical; root.alignment = .leading; root.spacing = 8
        root.edgeInsets = NSEdgeInsets(top:12,left:12,bottom:12,right:12)
        root.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(root)
        NSLayoutConstraint.activate([root.topAnchor.constraint(equalTo:content.topAnchor),root.bottomAnchor.constraint(equalTo:content.bottomAnchor),
            root.leadingAnchor.constraint(equalTo:content.leadingAnchor),root.trailingAnchor.constraint(equalTo:content.trailingAnchor)])
        feedback.setAccessibilityLabel("Status")
    }
    required init?(coder: NSCoder) { nil }
    func canPerformEditorCommand(_ id: String) -> Bool { false }
    func performEditorCommand(_ id: String) -> Bool { false }
    func flexible(_ view: NSView) {
        root.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-24).isActive = true
        view.setContentHuggingPriority(.defaultLow,for:.vertical)
    }
    func finish() {
        root.addArrangedSubview(feedback); root.addArrangedSubview(footer)
        footer.addArrangedSubview(EditorButton("Close"){ [weak self] in self?.close() })
        NativeEditors.keep(self); showWindow(nil); NSApp.activate(ignoringOtherApps:true)
    }
    func windowWillClose(_ notification: Notification) {
        previewTask?.cancel(); onClose?(); NativeEditors.forget(self)
    }
    func textPanel(_ content: String) {
        let text = NSTextView()
        text.isEditable = false; text.isSelectable = true; text.isRichText = false; text.string = content
        text.font = .systemFont(ofSize:NSFont.systemFontSize)
        text.textContainer?.widthTracksTextView = true; text.isVerticallyResizable = true
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = text
        flexible(scroll); finish()
    }
}

@MainActor
enum NativeEditors {
    private static var windows: [ObjectIdentifier:ToolWindow] = [:]
    static func keep(_ window: ToolWindow) { windows[ObjectIdentifier(window)] = window }
    static func forget(_ window: ToolWindow) { windows.removeValue(forKey:ObjectIdentifier(window)) }

    static func present(_ id: String, urls: [URL], destination: URL?, submit: @escaping EditorSubmit,
                        notify: @escaping (String)->Void) -> Bool {
        guard let source = urls.first else { return false }
        if MacExports.editCommands.contains(id) {
            guard urls.count == 1 else { notify("Choose one image to edit."); return true }
            ImageEditorWindow(id:id,source:source,destination:destination,submit:submit).start()
        } else if ["pdf.metadata","pdf.split","pdf.organize","pdf.merge","pdf.images","image.pdf","pdf.optimize","qr.pages"].contains(id) {
            PageEditor(id:id,urls:urls,destination:destination,submit:submit).start()
        } else if id == "qr.read" {
            scan(urls,pages:nil,submit:submit)
        } else if id == "image.info" || id == "pdf.info" {
            submit("Read file information", nil) {
                let description = try urls.map { url -> String in
                    if id == "pdf.info" {
                        var captured = PDFWork.Inputs()
                        let input = try captured.capture(url)
                        defer { withExtendedLifetime(input) {} }
                        let info = try PDFWork.Inspection(input.url)
                        return try url.lastPathComponent+"\n"+MacExports.pdfInformation(input.url)+"\nSigned: \(info.signed) · Tagged/document extras: \(info.pageExtras) · Active references: \(info.interactive)"
                    }
                    let (src,meta,w,h) = try MacExports.source(url)
                    let orientation = meta[kCGImagePropertyOrientation] ?? 1
                    var fields = ["\(url.lastPathComponent)\n\(w) × \(h) · \(CGImageSourceGetType(src) as String? ?? "") · \(try MacExports.size(url)) bytes",
                        "Orientation \(orientation) · Color profile "+(meta[kCGImagePropertyProfileName] as? String ?? "unspecified")]
                    for key in [kCGImagePropertyTIFFDictionary,kCGImagePropertyExifDictionary,kCGImagePropertyGPSDictionary,kCGImagePropertyIPTCDictionary] {
                        if let attrs = meta[key] as? [String:Any] {
                            for name in attrs.keys.sorted().prefix(60) { fields.append("\(name): "+String(String(describing:attrs[name]!).prefix(256))) }
                        }
                    }
                    return fields.joined(separator:"\n")
                }.joined(separator:"\n\n")
                Task { @MainActor in ToolWindow("File information").textPanel(description) }
                return []
            }
        } else { return false }
        return true
    }

    static func scan(_ urls: [URL], pages: [Int]?, inputs: PDFWork.Inputs = .init(), submit: @escaping EditorSubmit) {
        submit("Read QR", nil) {
            let hits = try QRScan.read(urls,pages:pages,inputs:inputs)
            Task { @MainActor in QRResults(hits).display() }
            return []
        }
    }
}

@MainActor
private final class QRResults: ToolWindow {
    let hits: [QRHit], choices = NSPopUpButton()
    let value = NSTextView(), location = NSTextField(wrappingLabelWithString:"")
    let openButton = EditorButton("Open link…") {}
    init(_ hits: [QRHit]) { self.hits = hits; super.init("QR results",size:NSSize(width:560,height:360)) }
    required init?(coder: NSCoder) { nil }
    func display() {
        guard !hits.isEmpty else { textPanel("No QR code found."); return }
        choices.addItems(withTitles:hits.enumerated().map { index,hit in "\(index+1) · "+hit.url.lastPathComponent+(hit.page.map { " · Page \($0)" } ?? "") })
        choices.target = self; choices.action = #selector(changed); choices.setAccessibilityLabel("QR location")
        root.addArrangedSubview(choices); root.addArrangedSubview(location)
        value.isEditable = false; value.isSelectable = true; value.isRichText = false
        value.isAutomaticLinkDetectionEnabled = false; value.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = value; flexible(scroll)
        footer.addArrangedSubview(EditorButton("Copy text") { [weak self] in
            guard let self else { return }; let p = NSPasteboard.general; p.clearContents(); p.setString(hits[choices.indexOfSelectedItem].text,forType:.string)
        })
        openButton.invoke = { [weak self] in
            guard let self, let url = link() else { return }
            let alert = NSAlert(); alert.messageText = "Open this URL in your browser?"; alert.informativeText = url.absoluteString
            alert.addButton(withTitle:"Cancel"); alert.addButton(withTitle:"Open")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(url) }
        }
        footer.addArrangedSubview(openButton); changed(); finish()
    }
    func link() -> URL? {
        let text = hits[choices.indexOfSelectedItem].text
        guard !text.contains(where:{ $0.isWhitespace || $0.isNewline }), let url = URL(string:text),
              ["https","http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
    @objc func changed() {
        let hit = hits[choices.indexOfSelectedItem], r = hit.position
        value.string = hit.text; openButton.isEnabled = link() != nil
        location.stringValue = String(format:"Position from lower left · x %.1f%%, y %.1f%% · %.1f%% × %.1f%%",r.minX*100,r.minY*100,r.width*100,r.height*100)
    }
}
