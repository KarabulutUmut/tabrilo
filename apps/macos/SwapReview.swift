import Darwin

// Same-volume publication. Leave both names intact on a failed exchange.
let args = CommandLine.arguments
let exclusive = args.count == 4 && args[3] == "--exclusive"
guard args.count == 3 || exclusive else { exit(2) }
let mode = exclusive ? UInt32(RENAME_EXCL) : UInt32(RENAME_SWAP)
if renameatx_np(AT_FDCWD, args[1], AT_FDCWD, args[2], mode) != 0 {
    perror("Publish Tabrilo")
    exit(1)
}
