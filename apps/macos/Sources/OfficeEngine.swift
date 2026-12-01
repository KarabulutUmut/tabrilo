import Darwin
import Foundation
import Security

struct OfficeEngineProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Shared by Settings and the network-denied worker. Validate the executable about to be launched.
enum OfficeEngine {
    static let requiredVersion = "26.8.3.1"
    static func executable(in renderer: URL) throws -> URL {
        let bundle = renderer.resolvingSymlinksInPath()
        guard bundle.path == renderer.path,
              let info = CFBundleCopyInfoDictionaryForURL(bundle as CFURL) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "org.libreoffice.script",
              info["CFBundleExecutable"] as? String == "soffice" else {
            throw OfficeEngineProblem("The engine is missing or is not The Document Foundation’s LibreOffice app.")
        }
        guard info["CFBundleVersion"] as? String == requiredVersion else {
            throw OfficeEngineProblem("This renderer requires LibreOffice " + requiredVersion + ".")
        }
        let executable = bundle.appendingPathComponent("Contents/MacOS/soffice")
        guard executable.resolvingSymlinksInPath().path == executable.path,
              FileManager.default.isExecutableFile(atPath: executable.path),
              let architectures = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [NSNumber],
              architectures.contains(NSNumber(value: CPU_TYPE_ARM64)) else {
            throw OfficeEngineProblem("The engine must include the native arm64 executable for Apple Silicon.")
        }
        return executable
    }

    static func verifiedCommand(in worker: URL) throws -> URL {
        let contents = worker.appendingPathComponent("Contents")
        let renderer = contents.appendingPathComponent("Helpers/LibreOffice.bundle")
        _ = try executable(in: renderer)
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags()
        let predicate = #"anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7""#
        guard SecStaticCodeCreateWithPath(renderer as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(predicate as CFString, flags, &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode),
                                         requirement) == errSecSuccess else {
            throw OfficeEngineProblem("LibreOffice did not pass The Document Foundation signature check. Reinstall Tabrilo from a verified package.")
        }
        let command = contents.appendingPathComponent("MacOS/TabriloOfficeCommand")
        guard command.path == command.resolvingSymlinksInPath().path,
              (try? command.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: command.path) else {
            throw OfficeEngineProblem("The bundled Office command is missing. Reinstall Tabrilo from a verified package.")
        }
        // Verify the actual command against its enclosing worker seal before giving it the document.
        var workerCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(worker as CFURL, flags, &workerCode) == errSecSuccess, let workerCode,
              SecStaticCodeCheckValidity(workerCode, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode |
                  kSecCSCheckAllArchitectures), nil) == errSecSuccess else {
            throw OfficeEngineProblem("The Office worker signature check failed. Reinstall Tabrilo from a verified package.")
        }
        for item in ["Frameworks", "Resources"] {
            let link = contents.appendingPathComponent(item)
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == "Helpers/LibreOffice.bundle/Contents/" + item else {
                throw OfficeEngineProblem("Unexpected bundled Office resource path.")
            }
        }
        return command
    }
}
