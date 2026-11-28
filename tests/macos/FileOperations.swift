import CryptoKit
import Darwin
import Foundation

struct FailedCheck: Error, CustomStringConvertible { let description: String }
func expect(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
    guard try condition() else { throw FailedCheck(description: name) }
}
func rejects(_ title: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw FailedCheck(description: "Expected rejection: " + title)
}
func data(_ url: URL) throws -> Data { try Data(contentsOf: url) }
func list(_ url: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

@main struct FileOperationsTest {
    static func main() async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let archives = base.appendingPathComponent("inputs")
        let dest = base.appendingPathComponent("receiving")
        try fm.createDirectory(at: dest, withIntermediateDirectories: false)
        let content = Data("verified archive entry\n".utf8)
        for name in ["sample.zip", "sample.tar", "sample.gz", "sample.tar.gz", "sample.tgz", "entry.rar"] {
            let input = archives.appendingPathComponent(name)
            let before = SHA256.hash(data: try data(input))
            let folder = try MacArchive.extract(input, to: dest)
            let file = folder.appendingPathComponent(name == "entry.rar" ? "helloworld.txt" : name == "sample.gz" ? "sample" : "sample.txt")
            let expected = name == "entry.rar" ? Data("hello libarchive test suite!\n".utf8) : content
            try expect(try data(file) == expected, "Extracted bytes in " + name)
            try expect(SHA256.hash(data: try data(input)) == before, "Archive source preservation")
            print("Decoded \(name) -> \(file.lastPathComponent) (\(expected.count) bytes)")
        }
        let originalNames = try list(dest)
        for name in ["broken.zip", "broken.gz", "invalid.tar", "linked.tar", "case.zip", "unicode.zip", "repeat.zip"] {
            try rejects(name) { _ = try MacArchive.extract(archives.appendingPathComponent(name), to: dest) }
            try expect(try list(dest) == originalNames, "Rollback after " + name)
        }
        let pathStage = try StagedTree(in: DirectoryPin(dest))
        for name in ["..", "/absolute", "C:\\file", "file:stream", "CON", "bad//entry", "a/../b"] {
            var paths = ArchivePath()
            try rejects("path policy") { _ = try paths.create(name, directory: false, in: pathStage, limit: 100) }
        }
        try pathStage.rollback()
        try expect(try list(dest) == originalNames, "Unsafe name validation only touches owned stage")
        let archive = archives.appendingPathComponent("sample.zip")
        for budget in [ArchiveBudget(entries: 0), ArchiveBudget(perFile: 2), ArchiveBudget(total: 3),
                       ArchiveBudget(reserve: Int.max / 2), ArchiveBudget(seconds: 0)] {
            try rejects("stream budget") { _ = try MacArchive.extract(archive, to: dest, budget: budget) }
            try expect(try list(dest) == originalNames, "Budget rollback")
        }
        let task = Task.detached { () throws -> URL in
            withUnsafeCurrentTask { $0?.cancel() }
            return try MacArchive.extract(archive, to: dest)
        }
        do { _ = try await task.value; throw FailedCheck(description: "Cancelled extraction succeeded") } catch is CancellationError { }
        try expect(try list(dest) == originalNames, "Cancellation rollback")

        let redirected = base.appendingPathComponent("redirected")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: dest)
        try rejects("destination symlink") { _ = try MacArchive.extract(archive, to: redirected) }
        let swap = base.appendingPathComponent("swap")
        try fm.createDirectory(at: swap, withIntermediateDirectories: false)
        let pinned = try DirectoryPin(swap)
        let staged = try StagedTree(in: pinned)
        let own = try staged.create("owned", parent: "", directory: false)
        try staged.sealFile("owned", own)
        let stageRoot = swap.appendingPathComponent(staged.name)
        try fm.moveItem(at: stageRoot.appendingPathComponent("owned"), to: stageRoot.appendingPathComponent("old"))
        try Data("unrelated".utf8).write(to: stageRoot.appendingPathComponent("owned"))
        try rejects("staged replacement publication") { _ = try staged.publish(stem: "result") }
        try rejects("staged replacement cleanup") { try staged.rollback() }
        try expect(try data(stageRoot.appendingPathComponent("owned")) == Data("unrelated".utf8), "Replacement retained")
        let saved = base.appendingPathComponent("previous")
        try fm.moveItem(at: swap, to: saved)
        try fm.createSymbolicLink(at: swap, withDestinationURL: dest)
        try rejects("destination replacement") { _ = try staged.publish(stem: "result") }
        try expect(try list(dest) == originalNames, "Redirected target unaffected")
        print("Verified archive failures, cancellation, resource limits and replacement guards.")

        let moves = base.appendingPathComponent("move")
        try fm.createDirectory(at: moves, withIntermediateDirectories: false)
        let file = moves.appendingPathComponent("Ünicode 😀.txt")
        try content.write(to: file)
        let output = try MacMove.transfer(file, to: dest)
        try expect(try data(output) == content && !fm.fileExists(atPath: file.path), "File move")
        try content.write(to: file)
        try rejects("destination collision") { _ = try MacMove.transfer(file, to: dest) }
        try expect(try data(file) == content && data(output) == content, "Collision preserved both files")
        let folder = moves.appendingPathComponent("folder")
        let nested = folder.appendingPathComponent("nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try rejects("descendant") { _ = try MacMove.transfer(folder, to: nested) }
        try rejects("self") { _ = try MacMove.transfer(folder, to: folder) }
        let publishedFolder = try MacMove.transfer(folder, to: dest)
        try expect(try list(publishedFolder) == ["nested"] && !fm.fileExists(atPath: folder.path), "Folder move")
        print("Verified atomic file/folder Move, Unicode names, collision and descendant rejection.")

        // Exercise the publish/retire boundary with a changed copy. Source
        // contents must survive, including when an entire published root moves.
        for replaceRoot in [false, true] {
            let inputTree = moves.appendingPathComponent(replaceRoot ? "root-replaced" : "file-modified")
            try fm.createDirectory(at: inputTree, withIntermediateDirectories: false)
            try content.write(to: inputTree.appendingPathComponent("child"))
            let from = try DirectoryPin(moves), target = try DirectoryPin(dest)
            let stage = try StagedTree(in: target)
            let info = try from.handle.namedInfo(inputTree.lastPathComponent)
            var copy = CrossVolumeTransfer(origin: from, stage: stage, volume: info.st_dev)
            try copy.copy(parent: from.handle, name: inputTree.lastPathComponent, key: "", expected: info)
            let published = try stage.publishItem("item", as: inputTree.lastPathComponent)
            try published.verify()
            let moved = dest.appendingPathComponent(inputTree.lastPathComponent)
            if replaceRoot {
                try fm.moveItem(at: moved, to: dest.appendingPathComponent("displaced"))
                try fm.createDirectory(at: moved, withIntermediateDirectories: false)
                try content.write(to: moved.appendingPathComponent("child"))
            } else {
                try Data("changed".utf8).write(to: moved.appendingPathComponent("child"))
            }
            try rejects("retire after published destination changed") {
                try copy.retire(inputTree.lastPathComponent, after: published)
            }
            try expect(try data(inputTree.appendingPathComponent("child")) == content, "Retirement must retain original tree")
            try stage.rollback()
        }
        print("Verified post-publication content and root replacements both preserve the original source tree.")

        if CommandLine.arguments.count == 3 {
            let second = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let from = try DirectoryPin(moves), to = try DirectoryPin(second)
            try expect(from.identity.volume != to.identity.volume, "Real second device")
            print("Cross-volume fixture source st_dev \(from.identity.volume), destination st_dev \(to.identity.volume).")
            let transferred = try MacMove.transfer(file, to: second)
            try expect(try data(transferred) == content && !fm.fileExists(atPath: file.path), "Cross-device file")
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            try content.write(to: nested.appendingPathComponent("sample"))
            let movedFolder = try MacMove.transfer(folder, to: second)
            try expect(try data(movedFolder.appendingPathComponent("nested/sample")) == content && !fm.fileExists(atPath: folder.path), "Cross-device folder")
            let large = moves.appendingPathComponent("cancel-source")
            try Data().write(to: large)
            let fixture = try FileHandle(forWritingTo: large)
            try fixture.truncate(atOffset: 64 << 20)
            try fixture.close()
            let expected = SHA256.hash(data: try data(large))
            let transfer = Task.detached { try MacMove.transfer(large, to: second) }
            let deadline = Date().addingTimeInterval(10)
            var active = false
            while Date() < deadline {
                for stage in try list(second) where stage.hasPrefix(".tabrilo-") {
                    let tmp = second.appendingPathComponent(stage + "/item")
                    if (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 { active = true; break }
                }
                if active { break }
                try await Task.sleep(nanoseconds: 500_000)
            }
            transfer.cancel()
            do { _ = try await transfer.value; throw FailedCheck(description: "Cross-device cancellation succeeded") } catch is CancellationError { }
            try expect(active && SHA256.hash(data: try data(large)) == expected, "Active transfer cancelled with intact source")
            try expect(try !list(second).contains { $0.hasPrefix(".tabrilo") || $0 == "cancel-source" }, "Cross-device rollback")
            print("Verified cross-volume files/folders, SHA-256 and active 64 MiB copy cancellation.")
        }
    }
}
