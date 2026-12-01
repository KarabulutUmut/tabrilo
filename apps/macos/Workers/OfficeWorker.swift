import Darwin
import Foundation

// This executable is a separate App Sandbox principal. STDIN and STDOUT are
// the only document handles inherited from Tabrilo. The renderer receives
// paths only inside this worker's per-job container directory.
enum WorkerError: Error { case invalid, cancelled, render }

private var stopRequested: sig_atomic_t = 0
private let maximumInput = 128 << 20
private let maximumOutput = 384 << 20

private func copy(_ input: FileHandle, _ output: FileHandle, limit: Int) throws {
    var total = 0
    while let chunk = try input.read(upToCount: 131072), !chunk.isEmpty {
        guard stopRequested == 0 else { throw WorkerError.cancelled }
        total += chunk.count
        guard total <= limit else { throw WorkerError.invalid }
        try output.write(contentsOf: chunk)
    }
}

private func run() throws {
    signal(SIGUSR1) { _ in stopRequested = 1 }
    let owner = getppid()
    guard owner > 1 else { throw WorkerError.cancelled }
    let args = CommandLine.arguments
    guard args.count == 3, ["docx", "pptx"].contains(args[1]),
          args[2].hasPrefix("/") else { throw WorkerError.invalid }
    let engine = URL(fileURLWithPath: args[2])
    guard engine.lastPathComponent == "soffice" else { throw WorkerError.invalid }

    var maxFile = rlimit(rlim_cur: UInt64(maximumOutput), rlim_max: UInt64(maximumOutput))
    var maxCPU = rlimit(rlim_cur: 120, rlim_max: 125)
    guard setrlimit(RLIMIT_FSIZE, &maxFile) == 0, setrlimit(RLIMIT_CPU, &maxCPU) == 0 else {
        throw WorkerError.invalid
    }
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("tabrilo-render-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let profile = root.appendingPathComponent("profile", isDirectory: true)
    let user = profile.appendingPathComponent("user", isDirectory: true)
    try manager.createDirectory(at: user, withIntermediateDirectories: true)
    let settings = """
        <oor:items xmlns:oor="http://openoffice.org/2001/registry">
          <item oor:path="/org.openoffice.Office.Common/Security/Scripting">
            <prop oor:name="DisableMacrosExecution" oor:op="fuse"><value>true</value></prop>
            <prop oor:name="DisableActiveContent" oor:op="fuse"><value>true</value></prop>
            <prop oor:name="BlockUntrustedRefererLinks" oor:op="fuse"><value>true</value></prop>
          </item>
        </oor:items>
        """
    try settings.write(to: user.appendingPathComponent("registrymodifications.xcu"), atomically: true, encoding: .utf8)
    let input = root.appendingPathComponent("source." + args[1])
    guard manager.createFile(atPath: input.path, contents: nil) else { throw WorkerError.invalid }
    let file = try FileHandle(forWritingTo: input)
    try copy(.standardInput, file, limit: maximumInput)
    try file.close()

    let process = Process()
    let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
    process.executableURL = contents.appendingPathComponent("MacOS/TabriloOfficeCommand")
    process.currentDirectoryURL = root
    process.environment = ["TMPDIR": root.path, "TMP": root.path, "HOME": root.path,
                           "PATH": "/usr/bin:/bin", "SAL_USE_VCLPLUGIN": "svp"]
    let filter = args[1] == "docx" ? "writer_pdf_Export" : "impress_pdf_Export"
    process.arguments = ["-env:UserInstallation=" + profile.absoluteString,
                         "-env:OSL_SOCKET_PATH=.", "--headless", "--nologo", "--norestore", "--nodefault",
                         "--convert-to", "pdf:" + filter, "--outdir", root.path, input.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard stopRequested == 0, getppid() == owner else { throw WorkerError.cancelled }
    let deadline = ProcessInfo.processInfo.systemUptime + 120
    let renderer = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LibreOffice.bundle")
    guard try OfficeEngine.verifiedExecutable(in: renderer).path == engine.path else {
        throw OfficeEngineProblem("Unexpected engine executable.")
    }
    for item in ["Frameworks", "Resources"] {
        let link = contents.appendingPathComponent(item)
        guard try manager.destinationOfSymbolicLink(atPath: link.path) == "Helpers/LibreOffice.bundle/Contents/" + item else {
            throw OfficeEngineProblem("Unexpected bundled Office resource path.")
        }
    }
    guard stopRequested == 0, getppid() == owner else { throw WorkerError.cancelled }
    try process.run()
    var nextDiskCheck = 0.0
    while process.isRunning {
        let now = ProcessInfo.processInfo.systemUptime
        var overBudget = false
        if now >= nextDiskCheck {
            nextDiskCheck = now + 0.5
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
            var bytes = 0, count = 0
            if let paths = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys)) {
                for case let path as URL in paths {
                    count += 1
                    if let values = try? path.resourceValues(forKeys: keys), values.isRegularFile == true {
                        bytes += values.fileSize ?? 0
                    }
                    if count > 20_000 || bytes > 768 << 20 { overBudget = true; break }
                }
            } else { overBudget = true }
        }
        if getppid() != owner || stopRequested != 0 ||
            now >= deadline || overBudget {
            let pid = process.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { kill(pid, SIGKILL) }
            process.waitUntilExit()
            throw WorkerError.cancelled
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    guard process.terminationStatus == 0 else { throw WorkerError.render }
    let rendered = try FileHandle(forReadingFrom: root.appendingPathComponent("source.pdf"))
    defer { try? rendered.close() }
    try copy(rendered, .standardOutput, limit: maximumOutput)
}

@main
struct OfficeWorker {
    static func main() {
        do { try run() }
        catch is OfficeEngineProblem { exit(78) }
        catch {
            FileHandle.standardError.write(Data("The offline Office worker could not complete this document.\n".utf8))
            exit(1)
        }
    }
}
