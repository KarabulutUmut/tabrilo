import CoreGraphics
import CTabriloArchive
import Darwin
import Foundation
import PDFKit
import Security

enum OfficeRenderer {
    static var configuredBundlePath: String? {
        get { UserDefaults.standard.string(forKey: "OfficeRendererBundle") }
        set { UserDefaults.standard.set(newValue, forKey: "OfficeRendererBundle") }
    }
    static let extensions = Set(["docx", "pptx"])
    private static var worker: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OfficeWorker.app")
    }
    private static var renderer: URL? {
        let bundled = worker.appendingPathComponent("Contents/Helpers/LibreOffice.app")
        if FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        guard let configuredBundlePath, configuredBundlePath.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: configuredBundlePath, isDirectory: true)
    }
    static var available: Bool {
        guard let renderer, let info = Bundle(url: renderer),
              info.bundleIdentifier == "org.libreoffice.script",
              info.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "26.8.3.1" else { return false }
        return FileManager.default.isExecutableFile(atPath: renderer.appendingPathComponent("Contents/MacOS/soffice").path)
    }
    private static func verifiedEngine() throws -> URL {
        guard available, let renderer else {
            throw FileProblem("Select the native LibreOffice 26.8.3 app in Settings or use Tabrilo Office.")
        }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags()
        let predicate = #"anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7""#
        guard SecStaticCodeCreateWithPath(renderer as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(predicate as CFString, flags, &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw FileProblem("The selected engine did not pass The Document Foundation signature check.")
        }
        return renderer.appendingPathComponent("Contents/MacOS/soffice")
    }

    static func run(_ command: String, source: URL, destination: URL?) throws -> [URL] {
        let ext = source.pathExtension.lowercased()
        guard extensions.contains(ext), ["convert.pdf", "convert.png", "convert.jpg"].contains(command) else {
            throw FileProblem("Select a DOCX or PPTX and a supported export format.")
        }
        try Task.checkCancellation()
        let engine = try verifiedEngine()
        let parent = destination ?? source.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".tabrilo-office-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: stage) }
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
        try output.synchronize()
        guard process.terminationStatus == 0, let check = CGPDFDocument(pdf as CFURL),
              check.isUnlocked, (1...2000).contains(check.numberOfPages) else {
            throw FileProblem("The sandboxed engine could not render this document. A configured engine must be accessible in Applications.")
        }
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
        for index in 1...1000 {
            try Task.checkCancellation()
            let target = parent.appendingPathComponent(name + (index == 1 ? "" : " (\(index))") + suffix)
            if renamex_np(draft.path, target.path, UInt32(RENAME_EXCL)) == 0 { return [target] }
            if errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw FileProblem("No available output name.")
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
                let inspector = OfficeXML()
                let parser = XMLParser(data: data)
                parser.shouldProcessNamespaces = true
                parser.externalEntityResolvingPolicy = .never
                parser.delegate = inspector
                guard parser.parse(), !inspector.rejected else { throw FileProblem("Office XML contains external, active or malformed content.") }
            }
        }
        let main = source.pathExtension == "docx" ? "word/document.xml" : "ppt/presentation.xml"
        guard names.contains(main), names.contains("[content_types].xml") else { throw FileProblem("Office main part is missing.") }
    }
}

private final class OfficeXML: NSObject, XMLParserDelegate {
    var rejected = false
    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let active = ["altchunk","oleobject","control","ddelink","attachedtemplate","subdoc","objectembed","objectlink"]
        if active.contains(element.lowercased()) || attributes.values.contains(where: { $0.lowercased().contains("macroenabled") }) ||
            (element == "Relationship" && attributes["TargetMode"]?.lowercased() == "external") {
            rejected = true
            parser.abortParsing()
        }
    }
}

extension OfficeRenderer {
    static func check(fixtures: URL, destination: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination, withIntermediateDirectories: false)
        guard available else {
            guard Bundle.main.object(forInfoDictionaryKey: "TabriloEdition") as? String == "core" else {
                throw FileProblem("The Office edition is missing its bundled layout engine.")
            }
            do {
                _ = try run("convert.pdf", source: fixtures.appendingPathComponent("layout.docx"), destination: destination)
            } catch let error as FileProblem where error.message.contains("LibreOffice") {
                print("Core correctly reported an unconfigured Office engine.")
                return
            }
            throw FileProblem("Core failed to report the missing renderer.")
        }
        for ext in ["docx", "pptx"] {
            let path = fixtures.appendingPathComponent("layout." + ext)
            let input = try Data(contentsOf: path)
            let local = destination.appendingPathComponent("fixture." + ext)
            try input.write(to: local)
            let pdf = try run("convert.pdf", source: local, destination: destination)
            guard let first = pdf.first, let document = PDFDocument(url: first), document.pageCount == 2,
                  let page = document.page(at: 1), let text = page.string,
                  text.contains(ext == "docx" ? "Second page" : "Second slide"),
                  document.page(at: 0)?.string != text else {
                throw FileProblem("Office export lost second-page content.")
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
        let external = destination.appendingPathComponent("linked.docx")
        try manager.copyItem(at: fixtures.appendingPathComponent("layout.docx"), to: external)
        let parts = destination.appendingPathComponent("synthetic-part")
        let rels = parts.appendingPathComponent("word/_rels")
        try manager.createDirectory(at: rels, withIntermediateDirectories: true)
        let link = """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
                TargetMode="External" Target="https://example.invalid/fixture.png"/>
            </Relationships>
            """
        try link.write(to: rels.appendingPathComponent("document.xml.rels"), atomically: true, encoding: .utf8)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", external.path, "word/_rels/document.xml.rels"]
        zip.currentDirectoryURL = parts
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw FileProblem("Cannot prepare external relationship fixture.") }
        do {
            _ = try run("convert.pdf", source: external, destination: destination)
            throw FileProblem("External resource was accepted.")
        } catch let error as FileProblem where error.message.contains("Office XML contains external") {
            print("External Office resource rejected during preflight.")
        }
        let malformed = destination.appendingPathComponent("malformed.docx")
        try Data("invalid synthetic package".utf8).write(to: malformed)
        do { _ = try run("convert.pdf", source: malformed, destination: destination) }
        catch { print("Malformed Office package rejected."); return }
        throw FileProblem("Malformed Office package was accepted.")
    }
}
