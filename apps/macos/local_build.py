"""Build the checkout's app without installing or registering it."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile

from promote_review import ROOT, bundle_info, check_bundle, digest, owned, require

OUTPUT = ROOT / "artifacts/development.noindex"
TARGET = OUTPUT / "core"
MARKER = ".tabrilo-source.sha256"


def idle():
    running = subprocess.run(["pgrep", "-x", "-u", str(os.getuid()), "Tabrilo"], capture_output=True)
    require(running.returncode == 1, "Finish any active jobs and quit Tabrilo from the menu bar.")


def inventory(app):
    # Signatures alone don't identify our output or cover every possible extra entry.
    result = hashlib.sha256()

    def visit(folder):
        for path in sorted(folder.iterdir()):
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                value = os.readlink(path)
                require(path.resolve().is_relative_to(app), "Link outside Tabrilo.app")
            elif stat.S_ISDIR(info.st_mode):
                value = None
                visit(path)
            else:
                require(stat.S_ISREG(info.st_mode), f"Unexpected file type at {path}")
                value = digest(path)
            entry = [str(path.relative_to(app)), info.st_mode, value]
            result.update(json.dumps(entry).encode("ascii"))

    visit(owned(app))
    return result.hexdigest()


def validate(folder, revision=None):
    app = owned(folder / "Tabrilo.app")
    info = bundle_info(app)
    require(not any(k in info for k in ("SUFeedURL", "SUPublicEDKey")), "Unexpected update configuration")
    check_bundle(app, dict(edition="core", renderer="bundled", rendererBundle="LibreOffice.bundle",
                           version=info["CFBundleShortVersionString"], build=info["CFBundleVersion"],
                           source=revision or info["TabriloSourceRevision"]))
    return inventory(app)


def previous():
    if not os.path.lexists(TARGET):
        return None
    owned(TARGET)
    marker = TARGET / MARKER
    require({p.name for p in TARGET.iterdir()} == {"Tabrilo.app", MARKER}
            and stat.S_ISREG(marker.lstat().st_mode) and marker.stat().st_size == 64,
            "Unrecognized output directory")
    expected = owned(marker).read_text()
    require(validate(TARGET) == expected, "The existing local app has changed")
    return expected


def build():
    for path in (OUTPUT.parent, OUTPUT):
        path.mkdir(exist_ok=True)
        owned(path)
    # Serialize builders without creating locks or opening settings in the user's profile.
    lock = os.open(OUTPUT, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        idle()
        prior = previous()
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
        if subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=normal"]):
            revision += "-dirty"
        with tempfile.TemporaryDirectory(prefix=".build-", dir=OUTPUT) as work:
            stage = Path(work) / "core"
            subprocess.run(["sh", "apps/macos/build.sh", "core", stage], check=True,
                           env=dict(os.environ, TABRILO_PACKAGE_CHANNEL="review", TABRILO_COORDINATED="0"))
            (stage / MARKER).write_text(validate(stage, revision))
            require(previous() == prior, "Output changed during build")
            idle()
            # On success the stage contains only the verified prior build, if any.
            operation = ["xcrun", "swift", "apps/macos/SwapReview.swift", stage, TARGET]
            if prior is None:
                operation.append("--exclusive")
            subprocess.run(operation, check=True)
    finally:
        os.close(lock)
    print(TARGET / "Tabrilo.app")


if __name__ == "__main__":
    try:
        build()
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"{error}\nQuit Tabrilo. Inspect {TARGET} and move any unfamiliar output aside before retrying.")
