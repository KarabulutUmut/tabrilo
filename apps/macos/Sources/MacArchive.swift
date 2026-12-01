import Darwin
import Foundation

struct ArchiveBudget {
    var entries = 10000
    var perFile = 512 << 20
    var total = 2 << 30
    var reserve = 64 << 20
    var seconds: Double = 120
}

struct ArchivePath {
    struct Part {
        let spelling: [UInt8], directory: Bool
        var explicit: Bool
    }
    private static let reserved = Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$"] +
        (1...9).flatMap { ["COM\($0)", "LPT\($0)"] })
    private var seen: [String: Part] = [:]
    mutating func create(_ path: String, directory: Bool, in tree: StagedTree, limit: Int) throws -> (String, PinnedFile?) {
        var name = path
        if directory && (name == "." || name == "./") { return ("", nil) }
        if name.hasPrefix("./") { name.removeFirst(2) }
        if directory && name.hasSuffix("/") { name.removeLast() }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !name.isEmpty, name.utf8.count <= 2048, parts.count <= 64 else { throw TransferProblem("Invalid archive path.") }
        var parent = ""
        for (index, part) in parts.enumerated() {
            guard !part.isEmpty, part.utf8.count <= 255, part != ".", part != "..",
                  !part.contains("\\"), !part.contains(":"), !part.hasSuffix(" "), !part.hasSuffix("."),
                  !part.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !Self.reserved.contains(part.components(separatedBy: ".")[0].uppercased()) else {
                throw TransferProblem("The archive contains an unsafe or reserved name.")
            }
            let key = parent.isEmpty ? part : parent + "/" + part
            let folded = key.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            let explicit = index == parts.count - 1
            let isDirectory = !explicit || directory
            if let prior = seen[folded] {
                guard prior.spelling == Array(key.utf8), prior.directory, isDirectory, !prior.explicit || !explicit else {
                    throw TransferProblem("The archive has duplicate, normalized or case-colliding entries.")
                }
                if explicit { seen[folded]!.explicit = true }
            } else {
                let handle = try tree.create(part, parent: parent, directory: isDirectory, limit: limit)
                seen[folded] = Part(spelling: Array(key.utf8), directory: isDirectory, explicit: explicit)
                if !isDirectory { return (key, handle) }
            }
            parent = key
        }
        return (parent, nil)
    }
}

private final class DecoderPipe {
    let worker = Process(), output = Pipe()
    let deadline: TimeInterval
    private var lastMemoryCheck: TimeInterval = 0
    init(input: PinnedFile, arguments: [String], seconds: Double) throws {
        guard let executable = Bundle.main.executableURL else { throw TransferProblem("Archive helper is unavailable.") }
        worker.executableURL = executable.deletingLastPathComponent().appendingPathComponent("TabriloArchiveReader")
        worker.arguments = arguments
        worker.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        worker.standardInput = FileHandle(fileDescriptor: input.fd, closeOnDealloc: false)
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        deadline = ProcessInfo.processInfo.systemUptime + seconds
        try worker.run()
        try output.fileHandleForWriting.close()
    }
    func stop() {
        if worker.isRunning { _ = kill(worker.processIdentifier, SIGKILL) }
        worker.waitUntilExit()
    }
    func check() throws {
        try Task.checkCancellation()
        let now = ProcessInfo.processInfo.systemUptime
        guard now < deadline else { throw TransferProblem("The archive exceeded the extraction time limit.") }
        if now - lastMemoryCheck >= 0.1 && worker.isRunning {
            lastMemoryCheck = now
            var usage = proc_taskinfo()
            let length = Int32(MemoryLayout.size(ofValue: usage))
            if proc_pidinfo(worker.processIdentifier, PROC_PIDTASKINFO, 0, &usage, length) == length,
               usage.pti_resident_size > 512 << 20 { throw TransferProblem("The archive exceeded the decoder memory limit.") }
        }
    }
    func receive(_ size: Int, eofAllowed: Bool = false) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: size)
        let fd = output.fileHandleForReading.fileDescriptor
        var index = 0
        while index < size {
            try check()
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&item, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw fileSystemError() }
            let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!.advanced(by: index), size - index) }
            if count < 0 && errno == EINTR { continue }
            if count == 0 && index == 0 && eofAllowed { return [] }
            guard count > 0 else { throw TransferProblem("The archive is corrupt, encrypted, multipart or unsupported.") }
            index += count
        }
        return bytes
    }
}

enum MacArchive {
    static let extensions: Set<String> = ["zip", "tar", "rar", "gz", "tgz"]
    static func extract(_ source: URL, to destination: URL, budget: ArchiveBudget = ArchiveBudget()) throws -> URL {
        try Task.checkCancellation()
        let kind = source.lastPathComponent.lowercased().hasSuffix(".tar.gz") ? "tgz" : source.pathExtension.lowercased()
        guard extensions.contains(kind) else { throw TransferProblem("Unsupported archive type.") }
        let input = try PinnedFile(open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC))
        let original = try input.info
        guard original.st_mode & S_IFMT == S_IFREG, original.st_size > 0, original.st_size <= 2 << 30 else {
            throw TransferProblem("Choose a regular archive of at most 2 GiB.")
        }
        var stem = source.deletingPathExtension().lastPathComponent
        if kind == "tgz" && stem.lowercased().hasSuffix(".tar") { stem.removeLast(4) }
        guard !stem.isEmpty, stem != ".", stem != ".." else { throw TransferProblem("Invalid archive name.") }
        let folder = try DirectoryPin(destination)
        let tree = try StagedTree(in: folder)
        do {
            let decoder = try DecoderPipe(input: input, arguments: kind == "gz" ? [kind, stem] : [kind], seconds: budget.seconds)
            defer { decoder.stop() }
            var paths = ArchivePath()
            var active: PinnedFile?, currentKey = ""
            var entries = 0, size = 0, total = 0
            while true {
                let header = try decoder.receive(5)
                let length = header.dropFirst().reduce(0) { $0 << 8 | Int($1) }
                guard length <= 65536 else { throw TransferProblem("Invalid archive decoder response.") }
                let tag = header[0]
                if tag == 5 {
                    guard active == nil, length == 0, try decoder.receive(1, eofAllowed: true).isEmpty else { throw TransferProblem("Incomplete archive.") }
                    while decoder.worker.isRunning { try decoder.check(); usleep(1000) }
                    guard decoder.worker.terminationStatus == 0, sameSnapshot(try input.info, original) else {
                        throw TransferProblem("The archive changed or failed final validation.")
                    }
                    break
                }
                let bytes = try decoder.receive(length)
                switch tag {
                case 1, 2:
                    entries += 1
                    guard active == nil, entries <= budget.entries, length <= 2048, let path = String(bytes: bytes, encoding: .utf8) else {
                        throw TransferProblem("Invalid entry or too many archive entries.")
                    }
                    (currentKey, active) = try paths.create(path, directory: tag == 1, in: tree, limit: budget.entries)
                    size = 0
                case 3:
                    guard let active, length > 0, length <= budget.perFile - size, length <= budget.total - total else {
                        throw TransferProblem("The archive exceeds its streamed byte limits.")
                    }
                    try tree.checkRoot()
                    let entry = tree.entries[currentKey]!
                    let parent = try tree.directory(entry.parent)
                    let info = try parent.namedInfo(entry.name)
                    guard info.st_nlink == 1, FileIdentity(info) == entry.identity else { throw TransferProblem("The output file changed during extraction.") }
                    var disk = statfs()
                    guard fstatfs(active.fd, &disk) == 0, disk.f_bavail > UInt64(budget.reserve + length) / max(1, UInt64(disk.f_bsize)) else {
                        throw TransferProblem("Insufficient disk space for extraction.")
                    }
                    try bytes.withUnsafeBytes { buffer in
                        var position = 0
                        while position < length {
                            let written = write(active.fd, buffer.baseAddress!.advanced(by: position), length - position)
                            if written < 0 && errno == EINTR { continue }
                            guard written > 0 else { throw fileSystemError() }
                            position += written
                        }
                    }
                    size += length
                    total += length
                case 4:
                    guard let file = active, length == 0, try file.info.st_size == size else { throw TransferProblem("Incomplete archive entry.") }
                    try tree.sealFile(currentKey, file)
                    active = nil
                default: throw TransferProblem("Invalid archive decoder response.")
                }
            }
            return try tree.publish(stem: stem + " extracted", check: decoder.check)
        } catch {
            do { try tree.rollback() } catch let cleanup {
                throw TransferProblem("\(error.localizedDescription) Inspect \(folder.url.appendingPathComponent(tree.name).path). \(cleanup.localizedDescription)")
            }
            throw error
        }
    }
}
