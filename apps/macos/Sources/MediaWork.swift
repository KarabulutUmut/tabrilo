import Foundation
import Darwin

enum MediaWork {
    static func helper(_ name: String) -> URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name)
    }

    static func invoke(_ name: String, _ arguments: [String], limit: Int = 0) throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = helper(name)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = limit > 0 ? pipe as Any : FileHandle.nullDevice as Any
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        repeat {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw FileProblem("Processing exceeded 90 seconds.") }
            if limit > 0 {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    guard bytes.count <= limit-n else { throw FileProblem("Document inspection exceeds its size limit.") }
                    bytes.append(contentsOf: buffer.prefix(n))
                    continue
                }
                if n == 0 && !process.isRunning { break }
                if n < 0 && errno != EAGAIN && errno != EINTR { throw POSIXError(.EIO) }
            } else if !process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.015)
        } while true
        guard process.terminationStatus == 0 else { throw FileProblem("The packaged processor rejected the input (\(process.terminationStatus)).") }
        return bytes
    }

    static func staged<T>(under parent: URL, _ work: (URL) throws -> T) throws -> T {
        let stage = parent.appendingPathComponent(".tabrilo-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var owned = stat()
        guard lstat(stage.path, &owned) == 0 else { throw POSIXError(.EIO) }
        defer {
            var current = stat()
            if lstat(stage.path, &current) == 0 && current.st_dev == owned.st_dev && current.st_ino == owned.st_ino {
                try? FileManager.default.removeItem(at: stage)
            }
        }
        try Task.checkCancellation()
        return try work(stage)
    }
}

