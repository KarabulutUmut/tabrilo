import CTabriloArchive
import Darwin
import Foundation

// This process receives one open regular file on stdin. It never chooses extraction
// paths. Its parent enforces the wall-clock deadline and owns every destination.
struct ReaderFailure: Error {}
let chunkSize = 65536
let totalLimit = 2 * 1024 * 1024 * 1024
let fileLimit = 512 * 1024 * 1024

func writeAll(_ fd: Int32, _ data: UnsafeRawBufferPointer) throws {
    var offset = 0
    while offset < data.count {
        let count = write(fd, data.baseAddress!.advanced(by: offset), data.count - offset)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { throw ReaderFailure() }
        offset += count
    }
}

func frame(_ tag: UInt8, _ bytes: UnsafeRawBufferPointer) throws {
    var header = [tag, 0, 0, 0, 0] as [UInt8]
    withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { header.replaceSubrange(1..., with: $0) }
    try header.withUnsafeBytes { try writeAll(STDOUT_FILENO, $0) }
    try writeAll(STDOUT_FILENO, bytes)
}

func frame(_ tag: UInt8, name: String = "") throws {
    let bytes = Array(name.utf8)
    guard bytes.count <= 2048 else { throw ReaderFailure() }
    try bytes.withUnsafeBytes { try frame(tag, $0) }
}

// zlib verifies each gzip trailer including CRC/size and reports truncated input.
// This workflow accepts one gzip member and requires exact consumption of the input.
func inflateGzip(_ emit: (UnsafeRawBufferPointer) throws -> Void) throws {
    var stream = z_stream()
    guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw ReaderFailure() }
    defer { inflateEnd(&stream) }
    var input = [UInt8](repeating: 0, count: chunkSize)
    var output = input
    while true {
        let count = read(STDIN_FILENO, &input, input.count)
        if count == -1 && errno == EINTR { continue }
        guard count > 0 else { throw ReaderFailure() }
        let finished = try input.withUnsafeMutableBufferPointer { buffer -> Bool in
            stream.next_in = buffer.baseAddress
            stream.avail_in = UInt32(count)
            repeat {
                let status = try output.withUnsafeMutableBufferPointer { dst -> Int32 in
                    stream.next_out = dst.baseAddress
                    stream.avail_out = UInt32(dst.count)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END, stream.total_out <= totalLimit else { throw ReaderFailure() }
                    try emit(UnsafeRawBufferPointer(start: dst.baseAddress, count: dst.count - Int(stream.avail_out)))
                    return status
                }
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw ReaderFailure() }
                    return true
                }
            } while stream.avail_in > 0
            return false
        }
        if finished {
            var extra: UInt8 = 0
            guard read(STDIN_FILENO, &extra, 1) == 0 else { throw ReaderFailure() }
            return
        }
    }
}

func decode(_ format: String) throws {
    guard let archive = archive_read_new() else { throw ReaderFailure() }
    defer { archive_read_free(archive) }
    var input = STDIN_FILENO
    var temporary: UnsafeMutablePointer<FILE>?
    defer { if let temporary { fclose(temporary) } }
    switch format {
    case "gz":
        guard CommandLine.arguments.count == 3 else { throw ReaderFailure() }
        try frame(2, name: CommandLine.arguments[2])
        var total = 0
        try inflateGzip { bytes in
            total += bytes.count
            guard total <= fileLimit else { throw ReaderFailure() }
            if !bytes.isEmpty { try frame(3, bytes) }
        }
        try frame(4)
        try frame(5)
        return
    case "tar", "tgz":
        if format == "tgz" {
            temporary = tmpfile()
            guard let temporary else { throw ReaderFailure() }
            input = fileno(temporary)
            try inflateGzip { bytes in
                var disk = statfs()
                guard fstatfs(input, &disk) == 0, disk.f_bavail > (64 << 20) / max(1, UInt64(disk.f_bsize)) + 16 else { throw ReaderFailure() }
                try writeAll(input, bytes)
            }
            guard lseek(input, 0, SEEK_SET) == 0 else { throw ReaderFailure() }
        }
        guard archive_read_support_format_tar(archive) == ARCHIVE_OK else { throw ReaderFailure() }
    case "zip":
        guard archive_read_support_format_zip_seekable(archive) == ARCHIVE_OK else { throw ReaderFailure() }
    case "rar":
        guard archive_read_support_format_rar(archive) == ARCHIVE_OK,
              archive_read_support_format_rar5(archive) == ARCHIVE_OK else { throw ReaderFailure() }
    default: throw ReaderFailure()
    }
    guard archive_read_open_fd(archive, input, chunkSize) == ARCHIVE_OK else { throw ReaderFailure() }
    var entry: OpaquePointer?
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    var entries = 0, total = 0
    while true {
        let status = archive_read_next_header(archive, &entry)
        if status == ARCHIVE_EOF { break }
        entries += 1
        guard status == ARCHIVE_OK, entries <= 10000, let entry,
              archive_entry_is_encrypted(entry) == 0,
              archive_entry_hardlink(entry) == nil, archive_entry_symlink(entry) == nil,
              archive_entry_sparse_count(entry) == 0,
              let name = archive_entry_pathname_utf8(entry), strnlen(name, 2049) <= 2048,
              let path = String(validatingUTF8: name) else { throw ReaderFailure() }
        let isDirectory = archive_entry_filetype(entry) == UInt16(S_IFDIR)
        let expected = archive_entry_size_is_set(entry) == 0 ? nil : archive_entry_size(entry)
        guard isDirectory || archive_entry_filetype(entry) == UInt16(S_IFREG),
              expected.map({ $0 >= 0 && $0 <= fileLimit && $0 <= totalLimit - total }) ?? true else { throw ReaderFailure() }
        try frame(isDirectory ? 1 : 2, name: path)
        var size = 0
        while true {
            let count = archive_read_data(archive, &buffer, chunkSize)
            guard count >= 0 else { throw ReaderFailure() }
            if count == 0 { break }
            total += count
            size += count
            guard !isDirectory, total <= totalLimit, size <= fileLimit else { throw ReaderFailure() }
            try buffer.withUnsafeBytes { try frame(3, UnsafeRawBufferPointer(rebasing: $0[..<count])) }
        }
        guard expected.map({ $0 == size }) ?? true else { throw ReaderFailure() }
        if !isDirectory { try frame(4) }
    }
    guard archive_read_has_encrypted_entries(archive) <= 0, archive_read_close(archive) == ARCHIVE_OK else { throw ReaderFailure() }
    try frame(5)
}

do {
    var cpu = rlimit(rlim_cur: 120, rlim_max: 120)
    var file = rlimit(rlim_cur: rlim_t(totalLimit), rlim_max: rlim_t(totalLimit))
    guard setrlimit(RLIMIT_CPU, &cpu) == 0, setrlimit(RLIMIT_FSIZE, &file) == 0,
          CommandLine.arguments.count >= 2 else { throw ReaderFailure() }
    _ = setlocale(LC_CTYPE, "en_US.UTF-8")
    try decode(CommandLine.arguments[1])
} catch {
    exit(1)
}
