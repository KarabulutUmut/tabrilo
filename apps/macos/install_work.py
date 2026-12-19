"""Crash bookkeeping for the private install directory on macOS."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import stat
import subprocess

from source_bundle import owned, require

# Small atomic extended attributes avoid a second set of temporary journal
# files. Reserve a random name before creation and bind its inode before use.
PREFIX = "com.karabulutumut.tabrilo.install."
LIMIT = 32 * 1024 * 1024


def attribute(root, *args):
    owned(root)
    return subprocess.check_output(["/usr/bin/xattr", *args, root])


def pending(root, kind):
    key = PREFIX + kind
    if key.encode() not in attribute(root).splitlines():
        return None
    raw = bytes.fromhex(attribute(root, "-px", key).decode("ascii"))
    data = json.loads(raw)
    require(isinstance(data, dict) and data.get("parent") == root.stat().st_ino
            and isinstance(data.get("token"), str) and len(data["token"]) == 32
            and all(c in "0123456789abcdef" for c in data["token"]), f"Invalid {kind} record in {root}")
    return data


def mark(root, kind, data):
    attribute(root, "-w", PREFIX + kind, json.dumps(data, separators=(",", ":")))


def clear(root, kind):
    attribute(root, "-d", PREFIX + kind)


def path_for(root, kind, data):
    return root / (kind + "-" + data["token"])


def reserve(root, kind, **metadata):
    require(pending(root, kind) is None, f"Unfinished {kind} in {root}")
    data = dict(parent=root.stat().st_ino, token=secrets.token_hex(16), **metadata)
    path = path_for(root, kind, data)
    require(not os.path.lexists(path), f"Unexpected path: {path}")
    mark(root, kind, data)
    if kind == "compile":
        path.mkdir(mode=0o700)
    else:
        os.close(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600))
    data["inode"] = path.lstat().st_ino
    mark(root, kind, data)
    return path, data


def checked(root, kind, data):
    path = path_for(root, kind, data)
    s = path.lstat()
    directory = kind == "compile"
    require(s.st_uid == os.getuid() and s.st_dev == root.stat().st_dev and not s.st_mode & 0o077
            and (stat.S_ISDIR(s.st_mode) if directory else stat.S_ISREG(s.st_mode) and s.st_nlink == 1)
            and (s.st_ino == data.get("inode") if "inode" in data else
                 (not any(path.iterdir()) if directory else s.st_size == 0)), f"Unexpected work item: {path}")
    return path


def save(path, raw):
    with os.fdopen(os.open(path, os.O_RDWR | os.O_NOFOLLOW), "r+b") as stream:
        info = os.fstat(stream.fileno())
        require(info.st_nlink == 1 and os.path.samestat(info, path.lstat()), f"Replaced work file: {path}")
        stream.write(raw)
        stream.flush()
        os.fsync(stream.fileno())


def finish_receipt(root):
    data = pending(root, "receipt")
    if data is None:
        return
    if os.path.lexists(path_for(root, "receipt", data)):
        path = checked(root, "receipt", data)
        require(path.stat().st_size <= 4096 and data["payload"].encode().startswith(path.read_bytes()),
                f"Changed receipt preparation file: {path}")
        path.unlink()
    clear(root, "receipt")


def replace_receipt(target, record):
    payload = json.dumps(record)
    path, data = reserve(target.parent, "receipt", payload=payload)
    save(checked(target.parent, "receipt", data), payload.encode())
    require(path.read_bytes() == payload.encode(), f"Receipt write failed: {path}")
    os.replace(checked(target.parent, "receipt", data), target)
    clear(target.parent, "receipt")


def compiler_lock(stage):
    fd = os.open(stage, os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        raise ValueError(f"Compilation still active in {stage}. Wait for it to finish and retry.")
    return fd


def check_scratch(root):
    """Only compiler intermediates, never an exchanged or completed app."""
    device = owned(root).stat().st_dev
    # Old interrupted builds may include these helpers inside the reserved scratch tree.
    sparkle = r"Sparkle\.framework/(Versions/B/)?Updater\.app"
    worker = r"Tabrilo\.app/Contents/Helpers/OfficeWorker\.app"
    office = worker + r"/Contents/Helpers/LibreOffice\.(app|bundle)"
    python = office + r"/Contents/Frameworks/LibreOfficePython\.framework/Versions/[0-9.]+/Resources/Python\.app"
    expected = (r"Tabrilo\.app", worker, office, python, r"Tabrilo\.app/Contents/Frameworks/" + sparkle,
                r"build\.[a-zA-Z0-9]+/sparkle/" + sparkle)

    def visit(folder):
        for item in folder.iterdir():
            info = item.lstat()
            name = str(item.relative_to(root))
            require(info.st_uid == os.getuid() and info.st_dev == device, f"Unsafe compiler item: {item}")
            # Xcode creates this empty SwiftPM directory with mode 0777.
            if info.st_mode & 0o022:
                require(stat.S_ISDIR(info.st_mode) and not any(item.iterdir()) and re.fullmatch(
                    r"build\.[a-zA-Z0-9]+/Sparkle-[a-f0-9]{40}/Sparkle\.xcodeproj/project\.xcworkspace/"
                    r"xcshareddata/swiftpm/configuration", name), f"Writable compiler item: {item}")
            if item.suffix.lower() == ".app":
                require(any(re.fullmatch(pattern, name) for pattern in expected), f"Unexpected application: {item}")
            if stat.S_ISDIR(info.st_mode):
                visit(item)
            elif stat.S_ISLNK(info.st_mode):
                require(not Path(os.readlink(item)).is_absolute() and item.resolve().is_relative_to(root),
                        f"Redirected compiler item: {item}")
            else:
                require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, f"Unexpected compiler file: {item}")

    visit(root)


def prepare_inventory(root, record, entries, state):
    raw = json.dumps(entries, sort_keys=True, separators=(",", ":")).encode()
    require(len(raw) <= LIMIT, f"Cleanup inventory too large in {root}")
    digest = hashlib.sha256(raw).hexdigest()
    if state:
        require(digest == state["digest"], f"Changed tree during cleanup preparation in {root}")
        path = path_for(root, "remove", state)
        if os.path.lexists(path):
            checked(root, "remove", state)
            require(path.stat().st_size <= LIMIT and raw.startswith(path.read_bytes()),
                    f"Unexpected partial inventory: {path}")
            state["inode"] = path.stat().st_ino
            mark(root, "remove", state)
        else:
            require("inode" not in state, f"Missing cleanup inventory: {path}")
            clear(root, "remove")
            state = None
    if not state:
        _, state = reserve(root, "remove", record=record, digest=digest)
    save(checked(root, "remove", state), raw)
    state["ready"] = True
    mark(root, "remove", state)
    return state


def inventory_file(root, state):
    path = checked(root, "remove", state)
    require(path.stat().st_size <= LIMIT, f"Oversize cleanup inventory: {path}")
    raw = path.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == state["digest"], f"Changed cleanup inventory: {path}")
    return path, raw


def remove_tree(root, path, entries, record, guard):
    """Resume deletion only against a complete, verified pre-deletion inventory.

    Compare untrusted names as data, never as paths to delete. Absences are
    expected. Remaining inodes, modes, link values and contents must match.
    """
    state = pending(root, "remove")
    if state:
        require(state["record"] == record, f"Cleanup proof differs from the receipt for {path}")
    if os.path.lexists(path):
        require(owned(path).stat().st_ino == record["inode"], f"Different directory at {path}")
        ready = bool(state and state.get("ready"))
        remaining = entries(path, ready)
        if not ready:
            state = prepare_inventory(root, record, remaining, state)
        _, raw = inventory_file(root, state)
        expected = json.loads(raw)
        for name, value in remaining.items():
            require(expected.get(name) == value, f"Unexpected or changed entry: {path / name}")
        guard()
        require(owned(path).stat().st_ino == record["inode"], f"Replaced directory: {path}")
        shutil.rmtree(path)
    if state:
        if os.path.lexists(path_for(root, "remove", state)):
            inventory_file(root, state)[0].unlink()
        clear(root, "remove")
