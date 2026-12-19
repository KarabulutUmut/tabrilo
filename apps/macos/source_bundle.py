"""Ownership, signature and launch checks shared by source builds and recovery."""
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess

ROOT = Path(__file__).resolve().parents[2]
CORE = "com.karabulutumut.tabrilo.core"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def owned(path):
    require(path.is_absolute() and path.resolve() == path and path.stat().st_uid == os.getuid(),
            f"Expected an owned physical path: {path}")
    return path


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def bundle_info(app):
    return plistlib.loads(owned(app / "Contents/Info.plist").read_bytes())


def packaged_renderer(app):
    helpers = app / "Contents/Helpers/OfficeWorker.app/Contents/Helpers"
    require(not os.path.lexists(helpers / "LibreOffice.app"), "Unexpected renderer application")
    return owned(helpers / "LibreOffice.bundle")


def check_bundle(app, revision):
    owned(app)
    p = bundle_info(app)
    identity = CORE
    expected = dict(CFBundleIdentifier=identity, CFBundleExecutable="Tabrilo", TabriloEdition="core",
                    TabriloSourceRevision=revision, TabriloArchitecture="arm64", TabriloChannel="review",
                    TabriloRenderer="bundled", LSMinimumSystemVersion="15.0")
    require(p["CFBundleShortVersionString"] and p["CFBundleVersion"], "Missing version or build")
    renderer = packaged_renderer(app)
    pin = json.loads(owned(app / "Contents/Resources/macos-dependencies.json").read_bytes())["assets"]["office"]
    require(bundle_info(renderer).get("CFBundleVersion") == pin["version"], "Incorrect bundled renderer version")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R",
                    '=anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7"',
                    renderer], check=True)
    require(all(p.get(k) == v for k, v in expected.items()), "Source bundle identity or version mismatch")
    require(bundle_info(app / "Contents/Helpers/OfficeWorker.app")["CFBundleIdentifier"] == identity + ".office-worker",
            "Incorrect worker identity")
    binary = owned(app / "Contents/MacOS/Tabrilo")
    require(subprocess.check_output(["/usr/bin/lipo", "-archs", binary], text=True).strip() == "arm64",
            "Unexpected executable architecture")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R", f'=identifier "{identity}"', app], check=True)


@contextlib.contextmanager
def installation_lock():
    directory = Path.home() / "Library/Application Support/com.karabulutumut.tabrilo.gestures"
    directory.mkdir(mode=0o700, exist_ok=True)
    owned(directory)
    with os.fdopen(os.open(directory / "installation.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600), "r+") as lock:
        info = os.fstat(lock.fileno())
        require(info.st_uid == os.getuid() and stat.S_ISREG(info.st_mode) and info.st_nlink == 1
                and not info.st_mode & 0o077, "Unsafe installation lock")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Tabrilo is open. Finish active jobs in Jobs and quit before building.")
        running = subprocess.run(["/usr/bin/pgrep", "-u", str(os.getuid()), "-x", "Tabrilo"], capture_output=True)
        require(running.returncode == 1, "Finish active jobs and quit the running Tabrilo copy before building.")
        yield
