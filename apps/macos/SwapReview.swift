import Darwin

// Both bundles live on the owner's Applications volume. A failed exchange leaves both names intact.
guard CommandLine.arguments.count == 3 else { exit(2) }
if renameatx_np(AT_FDCWD, CommandLine.arguments[1], AT_FDCWD, CommandLine.arguments[2], UInt32(RENAME_SWAP)) != 0 {
    perror("Exchange review bundles")
    exit(1)
}
