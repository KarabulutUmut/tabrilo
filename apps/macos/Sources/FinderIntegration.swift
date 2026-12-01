import AppKit
import ApplicationServices
import Darwin

/// A kernel-held per-user lock serializes Finder acquisition across installed editions.
/// The common inode stays in place. Process exit releases the lock, including after a crash.
final class FinderGestureLease {
    enum Availability: Equatable { case owned, otherEdition, unavailable }
    private let directory: URL
    private let lockName: String
    private var descriptor: Int32 = -1
    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.karabulutumut.tabrilo.gestures", isDirectory: true), lockName: String = "finder.lock") {
        self.lockName = lockName
        self.directory = directory
    }

    func acquire() -> Availability {
        if descriptor >= 0 { return .owned }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return .unavailable }
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return .unavailable }
        defer { close(parent) }
        var dir = stat()
        guard fstat(parent, &dir) == 0, dir.st_uid == geteuid(), dir.st_mode & 0o022 == 0 else { return .unavailable }
        let fd = openat(parent, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        var item = stat()
        guard fstat(fd, &item) == 0, item.st_mode & S_IFMT == S_IFREG, item.st_uid == geteuid(),
              item.st_nlink == 1, item.st_mode & 0o077 == 0 else { close(fd); return .unavailable }
        if flock(fd, LOCK_EX | LOCK_NB) < 0 {
            let code = errno
            close(fd)
            return code == EWOULDBLOCK ? .otherEdition : .unavailable
        }
        descriptor = fd
        return .owned
    }

    func release() {
        if descriptor >= 0 { close(descriptor); descriptor = -1 }
    }
    deinit { release() }
}

struct FinderIntegrationState: Equatable {
    let accessibility: Bool
    let inputMonitoring: Bool
    let lease: FinderGestureLease.Availability?
    var registrationFailed = false
    var enabled: Bool { accessibility && lease == .owned && !registrationFailed }
    var explanation: String {
        if !accessibility { return "Enable Accessibility for this copy to use mode keys and Escape during a Finder drag. Home and the keyboard wheel are available." }
        if registrationFailed { return "macOS could not start the Finder event monitor. Reopen Accessibility settings and check this copy’s grant." }
        switch lease {
        case .owned: return "Ready for Finder drags. Tap a mode key while dragging files. Escape cancels the acquired drag."
        case .otherEdition: return "Another copy owns Finder gestures. Quit it when its jobs have finished. This copy will then take over."
        default: return "Finder gestures could not start. Check write access to your Application Support folder."
        }
    }

    static func read(using lease: FinderGestureLease) -> Self {
        let trusted = AXIsProcessTrusted()
        return Self(accessibility: trusted, inputMonitoring: CGPreflightListenEventAccess(),
                    lease: trusted ? lease.acquire() : nil)
    }
}
