import Darwin
import Foundation

struct TransferProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func fileSystemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

final class PinnedFile {
    let fd: Int32
    init(_ fd: Int32) throws {
        guard fd >= 0 else { throw fileSystemError() }
        self.fd = fd
    }
    deinit { close(fd) }

    var info: stat {
        get throws {
            var value = stat()
            guard fstat(fd, &value) == 0 else { throw fileSystemError() }
            return value
        }
    }

    func child(_ name: String, directory: Bool) throws -> PinnedFile {
        try PinnedFile(openat(fd, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : 0)))
    }

    func namedInfo(_ name: String) throws -> stat {
        var value = stat()
        guard fstatat(fd, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { throw fileSystemError() }
        return value
    }

    // Darwin has descriptor-relative unlink, but no public unlink-by-inode.
    // Claim a fresh private name first, then recheck identity. If another writer
    // won the rename race, restore its entry without replacing anything.
    func retire(_ name: String, identity: FileIdentity, isDirectory: Bool) throws {
        guard FileIdentity(try namedInfo(name)) == identity else { throw TransferProblem("Refusing to remove a replaced item.") }
        let quarantine = ".tabrilo-retire-" + UUID().uuidString
        guard renameatx_np(fd, name, fd, quarantine, UInt32(RENAME_EXCL)) == 0 else { throw fileSystemError() }
        do {
            guard FileIdentity(try namedInfo(quarantine)) == identity else {
                throw TransferProblem("An item changed while being retired.")
            }
            guard unlinkat(fd, quarantine, isDirectory ? AT_REMOVEDIR : 0) == 0 else { throw fileSystemError() }
        } catch {
            guard renameatx_np(fd, quarantine, fd, name, UInt32(RENAME_EXCL)) == 0 else {
                throw TransferProblem("Inspect the retained item named \(quarantine).")
            }
            throw error
        }
    }

    func names(limit: Int = 10000) throws -> [String] {
        let fresh = openat(fd, ".", O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard fresh >= 0 else { throw fileSystemError() }
        guard let enumeration = fdopendir(fresh) else { close(fresh); throw fileSystemError() }
        defer { closedir(enumeration) }
        var items: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(enumeration) else {
                if errno != 0 { throw fileSystemError() }
                break
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                String(bytes: bytes.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
            }
            guard let name else { throw TransferProblem("A filename cannot be represented safely.") }
            if name == "." || name == ".." { continue }
            guard items.count < limit else { throw TransferProblem("The folder exceeds the entry limit.") }
            items.append(name)
        }
        return items
    }
}

struct FileIdentity: Equatable {
    let volume: dev_t
    let inode: ino_t
    let born: timespec
    init(_ info: stat) { volume = info.st_dev; inode = info.st_ino; born = info.st_birthtimespec }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.volume == rhs.volume && lhs.inode == rhs.inode &&
        lhs.born.tv_sec == rhs.born.tv_sec && lhs.born.tv_nsec == rhs.born.tv_nsec
    }
}

struct DirectoryPin {
    let url: URL
    let handle: PinnedFile
    let identity: FileIdentity
    init(_ chosen: URL) throws {
        guard chosen.isFileURL else { throw TransferProblem("Choose a local folder.") }
        var path = chosen.path
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw TransferProblem("Choose a folder with an absolute path.")
        }
        // /var and /tmp are read-only system aliases on the sealed system volume.
        for alias in ["var", "tmp", "etc"] where path == "/" + alias || path.hasPrefix("/" + alias + "/") {
            path = "/private" + path
        }
        url = URL(fileURLWithPath: path, isDirectory: true)
        handle = try PinnedFile(open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC))
        identity = FileIdentity(try handle.info)
    }
    func verify() throws {
        let current = try PinnedFile(open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC))
        guard FileIdentity(try current.info) == identity else {
            throw TransferProblem("The selected folder changed during the operation.")
        }
    }
}

func sameSnapshot(_ a: stat, _ b: stat) -> Bool {
    FileIdentity(a) == FileIdentity(b) && a.st_size == b.st_size && a.st_nlink == b.st_nlink &&
    a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
    a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
}

// Every node is created relative to an opened directory and recorded by identity.
// Rollback only visits recorded names. It never recursively deletes a supplied path.
final class StagedTree {
    struct Entry {
        let parent: String, name: String, directory: Bool
        var identity: FileIdentity
        var finalInfo: stat?
        var children: Set<String> = []
    }
    let destination: DirectoryPin, name: String, root: PinnedFile, identity: FileIdentity
    private(set) var entries: [String: Entry] = [:]
    private var creationOrder: [String] = []
    private var rootChildren: Set<String> = []
    private var finished = false

    init(in destination: DirectoryPin) throws {
        self.destination = destination
        try destination.verify()
        name = ".tabrilo-" + UUID().uuidString
        guard mkdirat(destination.handle.fd, name, 0o700) == 0 else { throw fileSystemError() }
        root = try destination.handle.child(name, directory: true)
        identity = FileIdentity(try root.info)
    }

    func checkRoot() throws {
        try destination.verify()
        guard try FileIdentity(destination.handle.namedInfo(name)) == identity else {
            throw TransferProblem("The temporary folder was replaced. Inspect the selected destination.")
        }
    }

    func directory(_ key: String) throws -> PinnedFile {
        var dir = root
        var prefix = ""
        for component in key.split(separator: "/").map(String.init) {
            prefix = prefix.isEmpty ? component : prefix + "/" + component
            guard let item = entries[prefix], item.directory else { throw TransferProblem("Unknown temporary directory.") }
            let opened = try dir.child(component, directory: true)
            guard FileIdentity(try opened.info) == item.identity else { throw TransferProblem("A temporary directory changed.") }
            dir = opened
        }
        return dir
    }

    func create(_ name: String, parent key: String, directory isDirectory: Bool, limit: Int = 10000) throws -> PinnedFile {
        guard !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.utf8.contains(0),
              entries.count < limit else { throw TransferProblem("Invalid path or too many entries.") }
        try checkRoot()
        let dir = try directory(key)
        let path = key.isEmpty ? name : key + "/" + name
        guard entries[path] == nil else { throw TransferProblem("Two entries have the same name.") }
        let item: PinnedFile
        if isDirectory {
            guard mkdirat(dir.fd, name, 0o700) == 0 else { throw fileSystemError() }
            item = try dir.child(name, directory: true)
        } else {
            item = try PinnedFile(openat(dir.fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600))
        }
        entries[path] = Entry(parent: key, name: name, directory: isDirectory, identity: FileIdentity(try item.info))
        if key.isEmpty { rootChildren.insert(name) } else { entries[key]!.children.insert(name) }
        creationOrder.append(path)
        return item
    }

    func metadataDidCopy(_ key: String, item: PinnedFile) throws {
        let value = FileIdentity(try item.info)
        guard let prior = entries[key], prior.identity.volume == value.volume, prior.identity.inode == value.inode else {
            throw TransferProblem("The staged file changed during metadata transfer.")
        }
        entries[key]!.identity = value
    }

    func publishItem(_ key: String, as name: String) throws -> PublishedItem {
        try verify()
        try Task.checkCancellation()
        guard rootChildren == [key], let item = entries[key] else { throw TransferProblem("Incomplete transfer.") }
        let handle = try root.child(key, directory: item.directory)
        let receipt = PublishedItem(parent: destination, name: name, key: key, root: handle, entries: entries)
        guard renameatx_np(root.fd, key, destination.handle.fd, name, UInt32(RENAME_EXCL)) == 0 else { throw fileSystemError() }
        rootChildren.removeAll()
        entries.removeAll()
        creationOrder.removeAll()
        return receipt
    }

    func sealFile(_ key: String, _ item: PinnedFile) throws {
        let info = try item.info
        guard let entry = entries[key], !entry.directory, entry.identity == FileIdentity(info), info.st_nlink == 1 else {
            throw TransferProblem("A temporary file changed during writing.")
        }
        entries[key]!.finalInfo = info
    }

    func verify(check: () throws -> Void = { try Task.checkCancellation() }) throws {
        try check()
        try checkRoot()
        guard Set(try root.names()) == rootChildren else { throw TransferProblem("Unexpected contents in the temporary folder.") }
        for key in creationOrder {
            try check()
            let entry = entries[key]!
            let parent = try directory(entry.parent)
            let info = try parent.namedInfo(entry.name)
            guard FileIdentity(info) == entry.identity else { throw TransferProblem("A temporary entry was replaced.") }
            if entry.directory {
                let dir = try parent.child(entry.name, directory: true)
                guard Set(try dir.names()) == entry.children else { throw TransferProblem("A temporary directory changed.") }
            } else if entry.finalInfo.map({ sameSnapshot($0, info) }) != true {
                throw TransferProblem("A temporary file changed after writing.")
            }
        }
        try checkRoot()
    }

    func publish(stem: String, check: () throws -> Void = { try Task.checkCancellation() }) throws -> URL {
        try verify(check: check)
        for index in 1...1000 {
            try check()
            let leaf = stem + (index == 1 ? "" : " (\(index))")
            try checkRoot()
            if renameatx_np(destination.handle.fd, name, destination.handle.fd, leaf, UInt32(RENAME_EXCL)) == 0 {
                finished = true
                try destination.verify()
                guard try FileIdentity(destination.handle.namedInfo(leaf)) == identity else { throw TransferProblem("Published folder changed.") }
                return destination.url.appendingPathComponent(leaf, isDirectory: true)
            }
            if errno != EEXIST { throw fileSystemError() }
        }
        throw TransferProblem("No available output folder name.")
    }

    func rollback() throws {
        if finished { return }
        try checkRoot()
        for key in creationOrder.reversed() {
            let item = entries[key]!
            let dir = try directory(item.parent)
            guard FileIdentity(try dir.namedInfo(item.name)) == item.identity else {
                throw TransferProblem("Temporary data changed; inspect \(destination.url.appendingPathComponent(name).path).")
            }
            try dir.retire(item.name, identity: item.identity, isDirectory: item.directory)
        }
        try checkRoot()
        try destination.handle.retire(name, identity: identity, isDirectory: true)
        finished = true
    }
}

// Keep the published inode pinned and keep the complete, previously validated
// manifest until source retirement finishes. A path string alone cannot prove
// that a verified copy still exists at the destination.
final class PublishedItem {
    let parent: DirectoryPin, name: String, key: String, root: PinnedFile, entries: [String: StagedTree.Entry]
    private var rootSnapshot: stat?

    init(parent: DirectoryPin, name: String, key: String, root: PinnedFile, entries: [String: StagedTree.Entry]) {
        self.parent = parent
        self.name = name
        self.key = key
        self.root = root
        self.entries = entries
    }

    private func validateRoot() throws {
        try parent.verify()
        let info = try parent.handle.namedInfo(name)
        guard let record = entries[key], FileIdentity(info) == record.identity,
              FileIdentity(try root.info) == record.identity else { throw TransferProblem("The published copy was replaced.") }
        if let rootSnapshot {
            guard sameSnapshot(rootSnapshot, info) else { throw TransferProblem("The published copy changed.") }
        } else {
            if let saved = record.finalInfo {
                var compare = info
                // Renaming a file legitimately advances its change time.
                compare.st_ctimespec = saved.st_ctimespec
                guard sameSnapshot(saved, compare) else { throw TransferProblem("The file changed while being published.") }
            }
            rootSnapshot = info
        }
    }

    func verifyEntry(_ relative: String) throws {
        try validateRoot()
        var handle = root, path = key
        for component in relative.split(separator: "/").map(String.init) {
            path += "/" + component
            guard let entry = entries[path] else { throw TransferProblem("Missing published entry.") }
            handle = try handle.child(component, directory: entry.directory)
            guard FileIdentity(try handle.info) == entry.identity else { throw TransferProblem("A published entry was replaced.") }
        }
        guard let entry = entries[path] else { throw TransferProblem("Unknown published entry.") }
        if entry.directory {
            guard Set(try handle.names()) == entry.children else { throw TransferProblem("The published folder contents changed.") }
        } else if !relative.isEmpty {
            guard let saved = entry.finalInfo, sameSnapshot(saved, try handle.info) else {
                throw TransferProblem("A published file changed after verification.")
            }
        }
    }

    func verify() throws {
        for path in entries.keys {
            try Task.checkCancellation()
            try verifyEntry(path == key ? "" : String(path.dropFirst(key.count + 1)))
        }
        try validateRoot()
    }
}
