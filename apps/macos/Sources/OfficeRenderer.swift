import CoreGraphics
import CTabriloArchive
import Darwin
import Foundation
import PDFKit

enum OfficeRenderer {
    static var configuredBundlePath: String? {
        get { UserDefaults.standard.string(forKey: "OfficeRendererBundle") }
        set { UserDefaults.standard.set(newValue, forKey: "OfficeRendererBundle") }
    }
    static let extensions = Set(["docx", "pptx"])
    private static var worker: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OfficeWorker.app")
    }
    static let requiredVersion = OfficeEngine.requiredVersion
    private static var isOfficeEdition: Bool {
        Bundle.main.object(forInfoDictionaryKey: "TabriloEdition") as? String == "office"
    }
    static var userEngineDirectory: URL {
        let id = (Bundle.main.bundleIdentifier ?? "com.karabulutumut.tabrilo.core") + ".office-worker"
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Scripts", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    private static func selectedRenderer() throws -> URL {
        if isOfficeEdition { return worker.appendingPathComponent("Contents/Helpers/LibreOffice.app") }
        guard let path = configuredBundlePath, path.hasPrefix("/") else {
            throw FileProblem("No renderer selected. Choose LibreOffice " + requiredVersion + " for Apple Silicon in Settings.")
        }
        return try selectedLocation(URL(fileURLWithPath: path, isDirectory: true))
    }

    private static func selectedLocation(_ url: URL) throws -> URL {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            throw FileProblem("The selected LibreOffice app is missing or moved. Choose it again in Settings.")
        }
        let selected = url.standardizedFileURL.resolvingSymlinksInPath()
        let root = userEngineDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard selected.path.hasPrefix("/Applications/") || selected.path.hasPrefix(root.path + "/") else {
            throw FileProblem("Choose LibreOffice from Applications or the renderer folder in Settings.")
        }
        return selected
    }

    static var available: Bool { (try? OfficeEngine.executable(in: selectedRenderer())) != nil }
    static var statusDescription: String {
        do {
            _ = try OfficeEngine.executable(in: selectedRenderer())
            return (isOfficeEdition ? "Bundled" : "Selected") + " LibreOffice " + requiredVersion
                + " · arm64 · The Document Foundation signature checked at conversion."
        } catch { return error.localizedDescription }
    }

    static func selectEngine(_ url: URL) throws {
        let selected = try selectedLocation(url)
        _ = try OfficeEngine.verifiedExecutable(in: selected)
        configuredBundlePath = selected.path
    }

    static func run(_ command: String, source: URL, destination: URL?) throws -> [URL] {
        let ext = source.pathExtension.lowercased()
        guard extensions.contains(ext), ["convert.pdf", "convert.png", "convert.jpg"].contains(command) else {
            throw FileProblem("Select a DOCX or PPTX and a supported export format.")
        }
        try Task.checkCancellation()
        let engine = try OfficeEngine.executable(in: selectedRenderer())
        let parent = destination ?? source.deletingLastPathComponent()
        return try MediaWork.staged(under: parent) { stage in
            try render(command, source: source, engine: engine, stage: stage, parent: parent)
        }
    }

    private static func render(_ command: String, source: URL, engine: URL, stage: URL, parent: URL) throws -> [URL] {
        let manager = FileManager.default
        let ext = source.pathExtension.lowercased()
        // Pin a private bounded copy. Preflight and render exactly the bytes inspected.
        let staged = stage.appendingPathComponent("input." + ext)
        guard manager.createFile(atPath: staged.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let input = try FileHandle(forReadingFrom: source)
            let output = try FileHandle(forWritingTo: staged)
            defer { try? input.close(); try? output.close() }
            var bytes = 0
            while let chunk = try input.read(upToCount: 131072), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes += chunk.count
                guard bytes <= 128 << 20 else { throw FileProblem("Office inputs are limited to 128 MiB.") }
                try output.write(contentsOf: chunk)
            }
        }
        try OfficePackageInspection.validate(staged)
        let pdf = stage.appendingPathComponent("layout.pdf")
        guard manager.createFile(atPath: pdf.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let input = try FileHandle(forReadingFrom: staged)
        let output = try FileHandle(forWritingTo: pdf)
        defer { try? input.close(); try? output.close() }
        let process = Process()
        process.executableURL = worker.appendingPathComponent("Contents/MacOS/TabriloOfficeWorker")
        process.arguments = [ext, engine.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 130
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline {
                kill(process.processIdentifier, SIGUSR1)
                let until = ProcessInfo.processInfo.systemUptime + 3
                while process.isRunning && ProcessInfo.processInfo.systemUptime < until { usleep(20_000) }
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                try Task.checkCancellation()
                throw FileProblem("The Office renderer exceeded its time limit.")
            }
            usleep(30_000)
        }
        if process.terminationStatus == 78 {
            // The worker checks the selected app again immediately before launching it.
            _ = try OfficeEngine.verifiedExecutable(in: engine.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
            throw FileProblem("The isolated worker could not verify the selected LibreOffice app. Choose it again in Settings.")
        }
        try output.synchronize()
        guard process.terminationStatus == 0 else {
            throw FileProblem("The offline engine could not render this document. Check the renderer in Settings and try another document.")
        }
        try validateRenderedPDF(pdf)
        let stem = source.deletingPathExtension().lastPathComponent
        let draft: URL
        let name: String
        let suffix: String
        if command == "convert.pdf" { draft = pdf; name = stem; suffix = ".pdf" }
        else {
            let images = try MacExports.run(command, urls: [pdf], combined: stage)
            guard let rendered = images.first else { throw FileProblem("Page images were not produced.") }
            let folder = stage.appendingPathComponent("page-output", isDirectory: true)
            if (try rendered.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true { draft = rendered }
            else {
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                try manager.moveItem(at: rendered, to: folder.appendingPathComponent("Page 0001." + String(command.dropFirst(8))))
                draft = folder
            }
            name = stem + " pages"; suffix = ""
        }
        return [try MacExports.publish(draft, parent: parent, stem: name, ext: suffix)]
    }

    private static func validateRenderedPDF(_ pdf: URL) throws {
        let inspection = try PDFWork.Inspection(pdf, permitURI: OfficeLinkPolicy.permits)
        guard !inspection.encrypted, !inspection.interactive, let check = CGPDFDocument(pdf as CFURL),
              check.isUnlocked, check.numberOfPages == inspection.pages.count else {
            throw FileProblem("Rendered PDF contains an unsupported action, link or document structure.")
        }
    }

}

private enum OfficePackageInspection {
    static func validate(_ source: URL) throws {
        guard let reader = archive_read_new() else { throw FileProblem("Cannot open Office archive.") }
        defer { archive_read_free(reader) }
        guard archive_read_support_format_zip(reader) == ARCHIVE_OK,
              archive_read_open_filename(reader, source.path, 65_536) == ARCHIVE_OK else {
            throw FileProblem("Invalid Office package.")
        }
        var names = Set<String>()
        var total = 0
        var externalIDs = [String: Set<String>]()
        var resourceUses = [String: Set<String>]()
        var referenceCount = 0
        var storage = [UInt8](repeating: 0, count: 65_536)
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == ARCHIVE_EOF { break }
            guard status == ARCHIVE_OK, let entry, let cName = archive_entry_pathname_utf8(entry),
                  let path = String(validatingUTF8: cName), path.utf8.count <= 1024,
                  !path.hasPrefix("/"), !path.contains("\\"), !path.components(separatedBy: "/").contains(".."),
                  archive_entry_symlink(entry) == nil, archive_entry_hardlink(entry) == nil,
                  archive_entry_is_encrypted(entry) == 0 else { throw FileProblem("Unsupported Office part.") }
            let name = path.precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(name).inserted, names.count <= 6000 else { throw FileProblem("Duplicate or excessive Office parts.") }
            let type = archive_entry_filetype(entry)
            if type == S_IFDIR { continue }
            guard type == S_IFREG else { throw FileProblem("Unexpected Office entry type.") }
            let xml = name.hasSuffix(".xml") || name.hasSuffix(".rels")
            let printerSettings = name.range(of: #"^(word|ppt)/printersettings/printersettings[0-9]+\.bin$"#, options: .regularExpression) != nil
            guard xml || printerSettings || ["png","jpg","jpeg","gif","bmp","tif","tiff","emf","wmf"].contains((name as NSString).pathExtension),
                  !name.contains("/embeddings/"), !name.contains("/activex/") else {
                throw FileProblem("Embedded programs, unsupported media and active Office parts are excluded.")
            }
            var data = Data()
            var bytes = 0
            while true {
                try Task.checkCancellation()
                let count = storage.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard count >= 0 else { throw FileProblem("Damaged Office part.") }
                if count == 0 { break }
                total += count
                bytes += count
                guard bytes <= 64 << 20, total <= 384 << 20 else { throw FileProblem("Office package exceeds render limits.") }
                if xml { data.append(contentsOf: storage.prefix(count)) }
            }
            if xml {
                // Accept UTF-8 XML without a DTD. Reject alternate encodings and NULs
                // before the platform XML parser to keep the preflight unambiguous.
                guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
                      !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else { throw FileProblem("Unsupported XML declarations.") }
                let inspector = try OfficeXML.inspect(data, relationships: name.hasSuffix(".rels"))
                referenceCount += inspector.externalIDs.count + inspector.resourceUses.count
                guard referenceCount <= 100_000 else { throw FileProblem("Excessive Office relationships.") }
                if !inspector.externalIDs.isEmpty {
                    let components = name.split(separator: "/")
                    guard components.count >= 2, components[components.count - 2] == "_rels" else {
                        throw FileProblem("Invalid Office relationships part.")
                    }
                    let owningPart = (components.dropLast(2).map(String.init) + [String(components.last!.dropLast(5))]).joined(separator: "/")
                    externalIDs[owningPart] = inspector.externalIDs
                }
                if !inspector.resourceUses.isEmpty { resourceUses[name] = inspector.resourceUses }
            }
        }
        for (part, identifiers) in externalIDs {
            guard identifiers.isDisjoint(with: resourceUses[part] ?? []) else {
                throw FileProblem("Office XML uses a hyperlink as a linked resource.")
            }
        }
        let main = source.pathExtension == "docx" ? "word/document.xml" : "ppt/presentation.xml"
        guard names.contains(main), names.contains("[content_types].xml") else { throw FileProblem("Office main part is missing.") }
    }
}

private final class OfficeXML: NSObject, XMLParserDelegate {
    private let relationships: Bool
    private(set) var rejected = false
    private(set) var externalIDs = Set<String>()
    private(set) var resourceUses = Set<String>()
    private var namespaces = [String: [String]]()
    private var relationshipIDs = Set<String>()
    private var fields = OfficeWordFields()
    private var readingCode = false
    private(set) var fieldError = false
    init(relationships: Bool) { self.relationships = relationships }

    static func inspect(_ data: Data, relationships: Bool) throws -> OfficeXML {
        let inspector = OfficeXML(relationships: relationships)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = inspector
        let parsed = parser.parse()
        if inspector.fieldError {
            throw FileProblem("This document contains an unsupported Word field instruction. Use a static copy or a standard web hyperlink.")
        }
        guard parsed, !inspector.rejected else { throw FileProblem("Office XML contains external, active or malformed content.") }
        return inspector
    }

    private static let types: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink",
        "http://purl.oclc.org/ooxml/officeDocument/relationships/hyperlink"
    ]
    private static let active: Set<String> = [
        "altchunk", "oleobject", "control", "ddelink", "attachedtemplate", "subdoc", "objectembed", "objectlink"
    ]

    private static let attributeNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        "http://purl.oclc.org/ooxml/officeDocument/relationships"
    ]
    private static let wordNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main", "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]
    private static let drawingNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/drawingml/2006/main", "http://purl.oclc.org/ooxml/drawingml/main"
    ]
    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        namespaces[prefix, default: []].append(namespaceURI)
    }
    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
        if namespaces[prefix]?.isEmpty == true { namespaces.removeValue(forKey: prefix) }
    }

    // Only the two defined hyperlink types are passive. Never resolve a relationship target.
    private func permits(_ attributes: [String: String], namespace: String?) -> Bool {
        guard namespace == "http://schemas.openxmlformats.org/package/2006/relationships",
              let id = attributes["Id"], !id.isEmpty, relationshipIDs.insert(id).inserted, relationshipIDs.count <= 100_000,
              let type = attributes["Type"], let target = attributes["Target"], !target.isEmpty else { return false }
        let mode = attributes["TargetMode"]?.lowercased() ?? "internal"
        if mode == "internal" {
            return !target.hasPrefix("//") && !target.contains("\\") && URLComponents(string: target)?.scheme == nil
        }
        guard mode == "external", Self.types.contains(type), OfficeLinkPolicy.permits(target) else { return false }
        externalIDs.insert(id)
        return true
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if Self.wordNamespaces.contains(namespaceURI ?? "") {
            func wordAttribute(_ name: String) -> String? {
                for (key, value) in attributes {
                    let pieces = key.split(separator: ":", maxSplits: 1)
                    if pieces.count == 2, pieces[1] == name, namespaces[String(pieces[0])]?.last == namespaceURI {
                        return value
                    }
                }
                return nil
            }
            switch element {
            case "fldSimple":
                fieldError = !fields.simple(wordAttribute("instr"))
            case "fldChar":
                fieldError = !fields.boundary(wordAttribute("fldCharType"))
            case "instrText", "delInstrText":
                readingCode = true
                fieldError = !fields.isCollecting
            default: break
            }
            if fieldError { parser.abortParsing(); return }
        }
        // A declared hyperlink must not also be referenced as an image, template or embedded object.
        let wordLink = Self.wordNamespaces.contains(namespaceURI ?? "") && element == "hyperlink"
        let drawingLink = Self.drawingNamespaces.contains(namespaceURI ?? "") && ["hlinkClick", "hlinkMouseOver"].contains(element)
        for (qualifiedAttribute, value) in attributes where !relationships {
            let pieces = qualifiedAttribute.split(separator: ":", maxSplits: 1)
            guard pieces.count == 2, let attributeURI = namespaces[String(pieces[0])]?.last,
                  Self.attributeNamespaces.contains(attributeURI) else { continue }
            if pieces[1] != "id" || !(wordLink || drawingLink) { resourceUses.insert(value) }
        }
        if resourceUses.count > 100_000 || Self.active.contains(element.lowercased()) || attributes.values.contains(where: { $0.lowercased().contains("macroenabled") }) ||
            (element == "Relationship" && (!relationships || !permits(attributes, namespace: namespaceURI))) {
            rejected = true
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if readingCode, !fields.append(text) { fieldError = true; parser.abortParsing() }
    }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        guard readingCode else { return }
        guard let text = String(data: data, encoding: .utf8), fields.append(text) else {
            fieldError = true
            parser.abortParsing()
            return
        }
    }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if Self.wordNamespaces.contains(namespaceURI ?? ""), ["instrText", "delInstrText"].contains(element) { readingCode = false }
    }
    func parserDidEndDocument(_ parser: XMLParser) {
        if !fields.finished { fieldError = true }
    }

}

extension OfficeRenderer {
    static func check(fixtures: URL, destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        try checkFieldPolicy(fixtures: fixtures, destination: destination)
        for name in ["strict-web", "linked-image", "linked-template", "file-link", "custom-link", "embedded-control", "mismatched-use"] {
            let path = fixtures.appendingPathComponent("office-" + name + ".docx")
            let original = try Data(contentsOf: path)
            do {
                try OfficePackageInspection.validate(path)
                guard name == "strict-web" else { throw FileProblem("Unexpectedly accepted " + name) }
            } catch let problem as FileProblem where name != "strict-web" && (problem.message.hasPrefix("Office XML contains external") || problem.message.contains("as a linked resource")) {
                // All unsafe relationships/controls must fail before starting a renderer.
            }
            guard try Data(contentsOf: path) == original else { throw FileProblem("Changed policy fixture " + name) }
        }
        print("Verified strict hyperlink type, remote image/template, file/custom links and embedded control policy.")
        // Per-process override for the selected-engine acceptance run. Never write the owner's defaults.
        if let path = ProcessInfo.processInfo.environment["TABRILO_CHECK_OFFICE_ENGINE"] {
            guard !isOfficeEdition else { throw FileProblem("Selected-engine check requires the Core edition.") }
            let selected = try selectedLocation(URL(fileURLWithPath: path, isDirectory: true))
            _ = try OfficeEngine.verifiedExecutable(in: selected)
            var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            domain["OfficeRendererBundle"] = selected.path
            UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        }
        guard available else {
            guard !isOfficeEdition && configuredBundlePath == nil else { throw FileProblem(statusDescription) }
            do {
                _ = try run("convert.pdf", source: fixtures.appendingPathComponent("layout.docx"), destination: destination)
            } catch let error as FileProblem where error.message.hasPrefix("No renderer selected") {
                print("Core correctly reported an unconfigured Office engine.")
                return
            }
            throw FileProblem("Core failed to report the missing renderer.")
        }
        print(statusDescription)
        for ext in ["docx", "pptx"] {
            let path = fixtures.appendingPathComponent("hyperlink." + ext)
            let input = try Data(contentsOf: path)
            let local = destination.appendingPathComponent("fixture." + ext)
            try input.write(to: local)
            let pdf = try run("convert.pdf", source: local, destination: destination)
            guard let first = pdf.first, let document = PDFDocument(url: first), document.pageCount == 2,
                  let page = document.page(at: 1), let text = page.string,
                  text.contains(ext == "docx" ? "Second page" : "Second slide"),
                  text.contains(ext == "docx" ? "Document link" : "Second slide link"),
                  page.annotations.contains(where: {
                      let target = ($0.action as? PDFActionURL)?.url ?? $0.url
                      return target?.absoluteString == (ext == "docx" ? "http" : "https") + "://example.invalid/tabrilo/" + ext
                  }), document.page(at: 0)?.string != text else {
                throw FileProblem("Office export lost second-page text or its passive link.")
            }
            for format in ["png", "jpg"] {
                guard let folder = try run("convert." + format, source: local, destination: destination).first else {
                    throw FileProblem("Missing Office page export.")
                }
                let pages = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
                guard pages.count == 2, pages.allSatisfy({ $0.pathExtension == format }),
                      try Data(contentsOf: pages[0]) != Data(contentsOf: pages[1]) else {
                    throw FileProblem("Office page images are missing or identical.")
                }
            }
            guard try Data(contentsOf: local) == input else { throw FileProblem("Office fixture was modified.") }
            print("Verified offline " + ext.uppercased() + " to PDF, PNG and JPEG, distinct page 2 and source preservation.")
        }
        let fields = fixtures.appendingPathComponent("office-word-fields.docx")
        let bytes = try Data(contentsOf: fields)
        guard let result = try run("convert.pdf", source: fields, destination: destination).first,
              let document = PDFDocument(url: result), document.page(at: 1)?.string?.contains("Page 2 of 2") == true,
              try Data(contentsOf: fields) == bytes else {
            throw FileProblem("Ordinary Word page fields were not preserved.")
        }
        try checkCancellation(source: fixtures.appendingPathComponent("layout.docx"), destination: destination)
        let malformed = destination.appendingPathComponent("malformed.docx")
        try Data("invalid synthetic package".utf8).write(to: malformed)
        do { _ = try run("convert.pdf", source: malformed, destination: destination) }
        catch { print("Malformed Office package rejected."); return }
        throw FileProblem("Malformed Office package was accepted.")
    }

    private static func checkFieldPolicy(fixtures: URL, destination: URL) throws {
        var fields = OfficeWordFields()
        guard fields.simple("DATE"), fields.simple(#"HYPERLINK "https://example.invalid/review""#),
              !fields.simple("EXAMPLEFIELD"), !fields.simple("HYPERLINK mailto:review@example.invalid"),
              fields.boundary("begin"), fields.append("NUM"), fields.append("PAGES"),
              fields.boundary("separate"), fields.boundary("end"), fields.finished else {
            throw FileProblem("Word field policy check failed.")
        }
        let unknownField = #"<w:fldSimple xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" w:instr="EXAMPLEFIELD"/>"#
        do {
            _ = try OfficeXML.inspect(Data(unknownField.utf8), relationships: false)
            throw FileProblem("The Word XML preflight accepted an unsupported field.")
        } catch let problem as FileProblem where problem.message.contains("contains an unsupported Word field") {}
        try OfficePackageInspection.validate(fixtures.appendingPathComponent("office-word-fields.docx"))
        let input = fixtures.appendingPathComponent("navigation.pdf")
        guard let document = PDFDocument(url: input), let page = document.page(at: 0) else {
            throw FileProblem("Missing PDF annotation fixture.")
        }
        let annotation = PDFAnnotation(bounds: CGRect(x: 12, y: 12, width: 60, height: 24), forType: .link, withProperties: nil)
        annotation.url = URL(string: "mailto:review@example.invalid")
        page.addAnnotation(annotation)
        let sample = destination.appendingPathComponent("field-policy.pdf")
        guard document.write(to: sample) else { throw FileProblem("Could not stage PDF link policy sample.") }
        defer { try? FileManager.default.removeItem(at: sample) }
        do { try validateRenderedPDF(sample) }
        catch let problem as FileProblem where problem.message.hasPrefix("Rendered PDF contains an unsupported") {
            print("Verified local Word fields, passive web fields, and rendered-PDF URI restrictions.")
            return
        }
        throw FileProblem("Unexpectedly accepted a non-web Office output link.")
    }

    private static func checkCancellation(source: URL, destination: URL) throws {
        let folder = destination.appendingPathComponent("cancelled", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        func children(_ parent: pid_t) -> [pid_t] {
            var pids = [pid_t](repeating: 0, count: 32)
            let bytes = pids.withUnsafeMutableBytes {
                proc_listchildpids(parent, $0.baseAddress, Int32($0.count))
            }
            return bytes > 0 ? pids.filter { $0 > 0 } : []
        }
        let cancelled = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do { _ = try run("convert.pdf", source: source, destination: folder) }
            catch is CancellationError { cancelled.signal() }
            catch { return }
        }
        defer { task.cancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        var workers: [pid_t] = [], engines: [pid_t] = []
        while engines.isEmpty && ProcessInfo.processInfo.systemUptime < deadline {
            workers = children(getpid())
            engines = workers.flatMap(children)
            if engines.isEmpty { usleep(5000) }
        }
        guard !engines.isEmpty else { throw FileProblem("Could not observe the active test renderer.") }
        task.cancel()
        guard cancelled.wait(timeout: .now() + 8) == .success,
              (workers + engines).allSatisfy({ kill($0, 0) == -1 && errno == ESRCH }),
              try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty else {
            throw FileProblem("Office cancellation left a child or an output behind.")
        }
        print("Cancelled a live Office engine; worker, child and private output stage were removed.")
    }
}
