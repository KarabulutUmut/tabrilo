import CryptoKit
import Darwin
import Foundation

struct MoveIncomplete: LocalizedError {
    let source: URL, output: URL
    let detail: String
    var errorDescription: String? {
        "A verified copy was published at \(output.path). Inspect \(source.path) before retrying. \(detail)"
    }
}

enum MacMove {
    static func transfer(_ source: URL, to destination: URL) throws -> URL {
        try Task.checkCancellation()
        // Coordinate with native document presenters across the copy/verify/retire sequence.
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<URL, Error>?
        coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: destination, options: [],
                               error: &coordinationError) { input, folder in
            result = Result { try transferCoordinated(input, to: folder) }
        }
        if let result { return try result.get() }
        throw coordinationError ?? TransferProblem("Could not coordinate the selected items.")
    }

    private static func transferCoordinated(_ source: URL, to destination: URL) throws -> URL {
        try Task.checkCancellation()
        let origin = try DirectoryPin(source.deletingLastPathComponent())
        let target = try DirectoryPin(destination)
        let name = source.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else { throw TransferProblem("Choose a file or folder.") }
        let before = try origin.handle.namedInfo(name)
        let kind = before.st_mode & S_IFMT
        let folder = kind == S_IFDIR
        let output = target.url.appendingPathComponent(name, isDirectory: folder)
        if folder {
            var ancestor = target.handle
            for depth in 0...1024 {
                let identity = FileIdentity(try ancestor.info)
                guard identity != FileIdentity(before) else { throw TransferProblem("Choose a destination outside the source folder.") }
                let next = try ancestor.child("..", directory: true)
                if FileIdentity(try next.info) == identity { break }
                guard depth < 1024 else { throw TransferProblem("The destination ancestry exceeds the limit.") }
                ancestor = next
            }
        }
        var existing = stat()
        guard fstatat(target.handle.fd, name, &existing, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw TransferProblem("An item named \(name) already exists at the destination.")
        }
        try origin.verify()
        try target.verify()
        guard sameSnapshot(before, try origin.handle.namedInfo(name)) else { throw TransferProblem("The source changed.") }
        if before.st_dev == target.identity.volume {
            guard renameatx_np(origin.handle.fd, name, target.handle.fd, name, UInt32(RENAME_EXCL)) == 0 else { throw fileSystemError() }
            guard FileIdentity(try target.handle.namedInfo(name)) == FileIdentity(before) else { throw TransferProblem("The moved item changed.") }
            return output
        }
        guard folder || kind == S_IFREG else { throw TransferProblem("Cross-volume Move supports regular files and folders.") }
        let stage = try StagedTree(in: target)
        var transfer = CrossVolumeTransfer(origin: origin, stage: stage, volume: before.st_dev)
        let published: PublishedItem
        do {
            try transfer.copy(parent: origin.handle, name: name, key: "", expected: before)
            try transfer.verifySource(name)
            published = try stage.publishItem("item", as: name)
        } catch {
            do { try stage.rollback() } catch let cleanup {
                throw TransferProblem("\(error.localizedDescription) Inspect \(target.url.appendingPathComponent(stage.name).path). \(cleanup.localizedDescription)")
            }
            throw error
        }
        do {
            try transfer.retire(name, after: published)
            try stage.rollback()
        } catch {
            try? stage.rollback()
            throw MoveIncomplete(source: source, output: output, detail: error.localizedDescription)
        }
        return output
    }
}

struct CrossVolumeTransfer {
    struct Saved {
        let info: stat
        let children: [String]
    }
    let origin: DirectoryPin, stage: StagedTree
    let volume: dev_t
    var source: [String: Saved] = [:]

    mutating func copy(parent: PinnedFile, name: String, key: String, expected: stat) throws {
        try Task.checkCancellation()
        guard expected.st_dev == volume else { throw TransferProblem("Cross-volume Move cannot retire a folder containing a mounted filesystem.") }
        guard source.count < 10000, key.utf8.count <= 2048, key.split(separator: "/").count < 64 else {
            throw TransferProblem("The selected folder exceeds the cross-volume transfer limit.")
        }
        let isDirectory = expected.st_mode & S_IFMT == S_IFDIR
        guard isDirectory || (expected.st_mode & S_IFMT == S_IFREG && expected.st_nlink == 1) else {
            throw TransferProblem("Cross-volume Move cannot preserve this linked or special item. Source retained.")
        }
        let file = try parent.child(name, directory: isDirectory)
        guard sameSnapshot(expected, try file.info) else { throw TransferProblem("The selected item changed while moving.") }
        let parts = key.split(separator: "/")
        let destinationKey = key.isEmpty ? "item" : "item/" + key
        let parentKey = key.isEmpty ? "" : (["item"] + parts.dropLast().map(String.init)).joined(separator: "/")
        let dst = try stage.create(parts.last.map(String.init) ?? "item", parent: parentKey, directory: isDirectory)
        let children = isDirectory ? try file.names() : []
        source[key] = Saved(info: expected, children: children)
        if isDirectory {
            for child in children {
                let childKey = key.isEmpty ? child : key + "/" + child
                try copy(parent: file, name: child, key: childKey, expected: file.namedInfo(child))
            }
        } else {
            try copyAndVerify(source: file, destination: dst, expected: expected)
        }
        try Task.checkCancellation()
        guard sameSnapshot(expected, try file.info), fcopyfile(file.fd, dst.fd, nil, UInt32(COPYFILE_METADATA)) == 0 else {
            throw TransferProblem("The source changed or its metadata could not be preserved.")
        }
        try stage.metadataDidCopy(destinationKey, item: dst)
        if !isDirectory { try stage.sealFile(destinationKey, dst) }
    }

    private func copyAndVerify(source: PinnedFile, destination: PinnedFile, expected: stat) throws {
        var buffer = [UInt8](repeating: 0, count: 262144)
        var inputHash = SHA256(), writtenHash = SHA256()
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = read(source.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0, total + Int64(count) <= expected.st_size else { throw TransferProblem("Source changed or could not be read.") }
            if count == 0 { break }
            try buffer.withUnsafeBytes { raw in
                let data = UnsafeRawBufferPointer(rebasing: raw[..<count])
                inputHash.update(bufferPointer: data)
                var position = 0
                while position < count {
                    let n = write(destination.fd, raw.baseAddress!.advanced(by: position), count - position)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw fileSystemError() }
                    position += n
                }
            }
            total += Int64(count)
        }
        guard total == expected.st_size, fsync(destination.fd) == 0, lseek(destination.fd, 0, SEEK_SET) == 0 else {
            throw TransferProblem("The transfer could not be completed on the destination volume.")
        }
        while true {
            try Task.checkCancellation()
            let count = read(destination.fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw fileSystemError() }
            if count == 0 { break }
            buffer.withUnsafeBytes { writtenHash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
        }
        guard inputHash.finalize() == writtenHash.finalize() else { throw TransferProblem("Cross-volume content verification failed.") }
    }

    private func visit(_ parent: PinnedFile, name: String, key: String, removing published: PublishedItem?, renamedRoot: Bool = false) throws {
        if published == nil { try Task.checkCancellation() }
        guard let saved = source[key] else { throw TransferProblem("Unknown source entry.") }
        let info = try parent.namedInfo(name)
        let folder = info.st_mode & S_IFMT == S_IFDIR
        var comparable = info
        if key.isEmpty && renamedRoot { comparable.st_ctimespec = saved.info.st_ctimespec }
        guard sameSnapshot(saved.info, comparable) else { throw TransferProblem("The source changed during the transfer.") }
        if folder {
            let directory = try parent.child(name, directory: true)
            guard Set(try directory.names()) == Set(saved.children) else { throw TransferProblem("Source folder contents changed.") }
            for child in saved.children {
                let childKey = key.isEmpty ? child : key + "/" + child
                try visit(directory, name: child, key: childKey, removing: published)
            }
        }
        if let published {
            try published.verifyEntry(key)
            try parent.retire(name, identity: FileIdentity(saved.info), isDirectory: folder)
        }
    }

    func verifySource(_ name: String) throws {
        try origin.verify()
        try visit(origin.handle, name: name, key: "", removing: nil)
        try origin.verify()
    }

    func retire(_ name: String, after published: PublishedItem) throws {
        try published.verify()
        try verifySource(name)
        try published.verify()
        try Task.checkCancellation()
        // Take the original name out of circulation first. Recheck the identity
        // under a fresh unguessable name before deleting any verified source.
        let privateName = ".tabrilo-moving-" + UUID().uuidString
        guard renameatx_np(origin.handle.fd, name, origin.handle.fd, privateName, UInt32(RENAME_EXCL)) == 0 else { throw fileSystemError() }
        do {
            try visit(origin.handle, name: privateName, key: "", removing: nil, renamedRoot: true)
            try published.verify()
            try visit(origin.handle, name: privateName, key: "", removing: published, renamedRoot: true)
        } catch {
            guard renameatx_np(origin.handle.fd, privateName, origin.handle.fd, name, UInt32(RENAME_EXCL)) == 0 else {
                throw TransferProblem("Inspect remaining source items at \(origin.url.appendingPathComponent(privateName).path).")
            }
            throw error
        }
    }
}
