"""Shared source build checks and checkout-only development output."""
from contextlib import contextmanager
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

from source_bundle import ROOT, bundle_info, check_bundle, digest, owned, require

OUTPUT = ROOT / "artifacts/development.noindex"
TARGET = OUTPUT / "core"
MARKER = ".tabrilo-source.sha256"


def idle():
    # Match executable names only. A compiler's output argument can also end in /Tabrilo.
    busy = {"Tabrilo", "TabriloOfficeCommand", "TabriloOfficeWorker", "TabriloArchiveReader", "TabriloWebP"}
    processes = subprocess.check_output(["/bin/ps", "-ww", "-U", str(os.getuid()), "-o", "comm="])
    require(not any(os.path.basename(os.fsdecode(p)) in busy for p in processes.splitlines()),
            "Finish any active jobs and quit Tabrilo from the menu bar.")


def inventory(app, details=None):
    # Signatures alone don't identify our output or cover every possible extra entry.
    result = hashlib.sha256()
    volume = owned(app).stat().st_dev

    def visit(folder):
        for path in sorted(folder.iterdir()):
            info = path.lstat()
            require(info.st_dev == volume and info.st_uid == os.getuid() and not info.st_mode & 0o022,
                    f"Unsafe volume or ownership at {path}")
            if stat.S_ISLNK(info.st_mode):
                value = os.readlink(path)
                require(not os.path.isabs(value) and path.resolve().is_relative_to(app), "Link outside Tabrilo.app")
            elif stat.S_ISDIR(info.st_mode):
                value = None
                visit(path)
            else:
                require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, f"Unexpected file or hard link at {path}")
                value = digest(path)
            entry = [str(path.relative_to(app)), info.st_mode, value]
            result.update(json.dumps(entry).encode("ascii"))
            if details is not None:
                details[entry[0]] = [info.st_ino, info.st_mode, value]

    visit(app)
    if details is not None:
        details["."] = [app.stat().st_ino, app.stat().st_mode, None]
    return result.hexdigest()


def validate(folder, revision=None):
    app = owned(folder / "Tabrilo.app")
    info = bundle_info(app)
    require(not any(k in info for k in ("SUFeedURL", "SUPublicEDKey")), "Unexpected update configuration")
    check_bundle(app, revision or info["TabriloSourceRevision"])
    return inventory(app)


def previous():
    folder = TARGET
    if not os.path.lexists(folder):
        return None
    owned(folder)
    marker = folder / MARKER
    require({p.name for p in folder.iterdir()} == {"Tabrilo.app", MARKER}
            and stat.S_ISREG(marker.lstat().st_mode) and marker.stat().st_size == 64 and marker.stat().st_nlink == 1,
            "Unrecognized output directory")
    expected = owned(marker).read_text()
    require(validate(folder) == expected, "The existing local app has changed")
    return expected


@contextmanager
def checkout_lock():
    for path in (OUTPUT.parent, OUTPUT):
        path.mkdir(exist_ok=True)
        owned(path)
    # Serialize builders without creating locks or opening settings in the user's profile.
    lock = os.open(OUTPUT, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        idle()
        yield
    finally:
        os.close(lock)


def source_revision():
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=normal"]):
        revision += "-dirty"
    return revision


def check_new_output(app):
    # Only new compiler products must be free of updater code. Interrupted and
    # installed older builds still need full validation against their receipts.
    contents = app / "Contents"
    require(not any(k.startswith("SU") for k in bundle_info(app)), "Unexpected updater key")
    require(not os.path.lexists(contents / "Frameworks"), "Unexpected embedded frameworks")
    for folder in ("Helpers", "MacOS", "Resources/licenses"):
        for path in (contents / folder).iterdir():
            require("sparkle" not in path.name.lower() and path.name != "Updater.app", "Unexpected updater component")
    linked = subprocess.check_output(["/usr/bin/otool", "-L", contents / "MacOS/Tabrilo"])
    require(not any(b"sparkle" in line.lower() for line in linked.splitlines()[1:]), "Unexpected updater linkage")


def compile_app(stage):
    command = ["sh", "apps/macos/build.sh", "core", stage]
    locks = ()
    if stage.is_dir():
        # A surviving compiler must keep recovery out of its workspace even
        # after the parent installer is killed.
        from install_work import compiler_lock
        locks = (compiler_lock(stage),)
        command.append("--staged")
    try:
        subprocess.run(command, check=True, pass_fds=locks)
        check_new_output(stage / "Tabrilo.app")
    finally:
        for fd in locks:
            os.close(fd)


def publish(stage, target, exclusive):
    operation = ["xcrun", "swift", ROOT / "apps/macos/SwapReview.swift", stage, target]
    if exclusive:
        operation.append("--exclusive")
    subprocess.run(operation, check=True)


def build():
    with checkout_lock():
        prior = previous()
        revision = source_revision()
        with tempfile.TemporaryDirectory(prefix=".build-", dir=OUTPUT) as work:
            stage = Path(work) / "core"
            compile_app(stage)
            (stage / MARKER).write_text(validate(stage, revision))
            require(previous() == prior, "Output changed during build")
            idle()
            # On success the stage contains only the verified prior build, if any.
            publish(stage, TARGET, prior is None)
    print(TARGET / "Tabrilo.app")


if __name__ == "__main__":
    try:
        build()
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"{error}\nQuit Tabrilo. Inspect {TARGET} and move any unfamiliar output aside before retrying.")
