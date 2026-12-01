"""Developer-side promotion of a locally built and inspected review archive."""
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
PACKAGES = ROOT / "artifacts/package/macos"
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


def receipt(package):
    raw = json.loads(owned(package / "review.json").read_bytes())
    version, revision, edition = (raw[key] for key in ("version", "source", "edition"))
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){2}", version) and re.fullmatch(r"[a-f0-9]{40}", revision)
            and edition in ("core", "office") and package == PACKAGES / revision / edition,
            "Expected the original project package directory and revision")
    filename = f"Tabrilo-{version}-{edition}-macos-arm64.zip"
    if tuple(map(int, version.split("."))) >= (0, 2, 3):
        require(raw.get("renderer") == "bundled" and edition == "core", "Missing canonical bundled renderer receipt")
        filename = f"Tabrilo-{version}-macos-arm64.zip"
    require(raw["archive"] == filename and raw["architecture"] == "arm64" and raw["platform"] == "macos"
            and raw["channel"] == "review" and raw["minimumOS"] == "15.0", "Incompatible review receipt")
    return raw


def bundle_info(app):
    return plistlib.loads(owned(app / "Contents/Info.plist").read_bytes())


def packaged_renderer(app, raw):
    helpers = app / "Contents/Helpers/OfficeWorker.app/Contents/Helpers"
    # Early review receipts predate the private bundle name. Accept exactly one
    # historical layout, still covered by the signed app and receipt's archive digest.
    names = ("LibreOffice.app", "LibreOffice.bundle")
    present = [helpers / name for name in names if os.path.lexists(helpers / name)]
    require(len(present) == 1, "Missing or ambiguous bundled renderer")
    if "rendererBundle" in raw:
        require(raw["rendererBundle"] == present[0].name == "LibreOffice.bundle", "Renderer layout differs from receipt")
    return owned(present[0])


def check_bundle(app, raw):
    owned(app)
    p = bundle_info(app)
    edition = raw["edition"]
    identity = f"com.karabulutumut.tabrilo.{edition}"
    expected = dict(CFBundleIdentifier=identity, CFBundleExecutable="Tabrilo", TabriloEdition=edition,
                    CFBundleShortVersionString=raw["version"], CFBundleVersion=raw["build"],
                    TabriloSourceRevision=raw["source"], TabriloArchitecture="arm64", TabriloChannel="review",
                    LSMinimumSystemVersion="15.0")
    if raw.get("renderer") == "bundled":
        expected["TabriloRenderer"] = "bundled"
        renderer = packaged_renderer(app, raw)
        pin = json.loads(owned(app / "Contents/Resources/macos-dependencies.json").read_bytes())["assets"]["office"]
        require(bundle_info(renderer).get("CFBundleVersion") == pin["version"], "Incorrect bundled renderer version")
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R",
                        '=anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7"',
                        renderer], check=True)
    require(all(p.get(k) == v for k, v in expected.items()), "Review bundle identity or version mismatch")
    require(bundle_info(app / "Contents/Helpers/OfficeWorker.app")["CFBundleIdentifier"] == identity + ".office-worker",
            "Incorrect worker identity")
    binary = owned(app / "Contents/MacOS/Tabrilo")
    require(subprocess.check_output(["/usr/bin/lipo", "-archs", binary], text=True).strip() == "arm64",
            "Unexpected executable architecture")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R", f'=identifier "{identity}"', app], check=True)


def extract(package, work):
    raw = receipt(package)
    archive = owned(package / raw["archive"])
    approved = work / "package.zip"
    shutil.copyfile(archive, approved)
    require(approved.stat().st_size == raw["archiveBytes"] and digest(approved) == raw["sha256"],
            "Review ZIP does not match receipt")
    # Re-emit a single bounded stream to normalize local/central headers before ditto
    # restores AppleDouble metadata. Constrain its filesystem writes to a new directory.
    clean = work / "checked.zip"
    payload = work / "expanded"
    payload.mkdir()
    with zipfile.ZipFile(approved) as z, zipfile.ZipFile(clean, "w") as archive_out:
        links, paths = set(), set()
        size = 0
        for item in z.infolist():
            p = PurePosixPath(item.filename)
            key = PurePosixPath(unicodedata.normalize("NFD", str(p)).casefold())
            require(p.parts and p.parts[0] in ("Tabrilo.app", "__MACOSX") and ".." not in p.parts
                    and str(p) == item.filename.rstrip("/") and key not in paths, "Unexpected ZIP entry")
            paths.add(key)
            require(len(paths) <= 100000, "Review ZIP contains too many entries")
            mode = stat.S_IFMT(item.external_attr >> 16)
            require(mode in (0, stat.S_IFREG, stat.S_IFDIR, stat.S_IFLNK), "Unsupported package entry")
            entry = zipfile.ZipInfo(item.filename, item.date_time)
            entry.external_attr, entry.create_system = item.external_attr, item.create_system
            with z.open(item) as source, archive_out.open(entry, "w") as sink:
                if mode == stat.S_IFLNK:
                    value = source.read(4097)
                    require(0 < len(value) <= 4096, "Invalid archive link")
                    target = Path(os.fsdecode(value))
                    require(not target.is_absolute() and (payload / p.parent / target).resolve().is_relative_to(payload / p.parts[0]),
                            "Archive link leaves the bundle")
                    links.add(key)
                    sink.write(value)
                    size += len(value)
                else:
                    for chunk in iter(lambda: source.read(1 << 20), b""):
                        size += len(chunk)
                        require(size <= 2 << 30, "Review ZIP exceeds extraction limit")
                        sink.write(chunk)
        require(not any(parent in links for p in paths for parent in p.parents), "Archive entry below a symlink")
    policy = '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath (param "STAGE")))'
    subprocess.run(["/usr/bin/sandbox-exec", "-D", f"STAGE={payload}", "-p", policy,
                    "/usr/bin/ditto", "-x", "-k", clean, payload], check=True)
    app = payload / "Tabrilo.app"
    for parent, directories, files in os.walk(app):
        for name in directories + files:
            child = Path(parent) / name
            if child.is_symlink():
                require(child.resolve().is_relative_to(app), "Expanded link leaves the signed bundle")
    check_bundle(app, raw)
    return app.rename(work / "Tabrilo.app")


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
            raise ValueError("Tabrilo is open. Finish active jobs in Jobs and quit before promotion.")
        running = subprocess.run(["/usr/bin/pgrep", "-u", str(os.getuid()), "-x", "Tabrilo"], capture_output=True)
        require(running.returncode == 1, "Finish active jobs and quit the running Tabrilo copy before promotion.")
        yield


def verify_installed(app, work):
    source = bundle_info(app).get("TabriloSourceRevision", "")
    require(re.fullmatch(r"[0-9a-f]{40}", source), "Unknown canonical installation")
    package = PACKAGES / source / "core"
    check_bundle(app, receipt(package))
    with tempfile.TemporaryDirectory(dir=work) as temporary:
        reference = extract(package, Path(temporary))
        require(digest(reference / "Contents/MacOS/Tabrilo") == digest(app / "Contents/MacOS/Tabrilo"),
                "Installed signed executable differs from its verified review archive")


def promote(package):
    raw = receipt(package)
    require(platform.machine() == "arm64" and raw["edition"] == "core", "Use the native Core identity for promotion")
    apps = Path.home() / "Applications"
    apps.mkdir(exist_ok=True)
    owned(apps)
    destination = apps / "Tabrilo.app"
    with installation_lock(), tempfile.TemporaryDirectory(prefix=".tabrilo-", suffix=".noindex", dir=apps) as tmp:
        work = Path(tmp)
        candidate = extract(package, work)
        existing = os.path.lexists(destination)
        if existing:
            verify_installed(destination, work)
            previous = bundle_info(destination)
            if digest(candidate / "Contents/MacOS/Tabrilo") == digest(destination / "Contents/MacOS/Tabrilo"):
                print(destination)
                return
        def exchange():
            subprocess.run(["/usr/bin/xcrun", "swift", ROOT / "apps/macos/SwapReview.swift", candidate, destination], check=True)
        if existing:
            exchange()
        else:
            candidate.rename(destination)
        try:
            check_bundle(destination, raw)
        except BaseException:
            if existing:
                exchange()
            else:
                destination.rename(candidate)
            raise
        if existing:
            # Bound routine upgrades to the installed review and its known-good predecessor.
            sys.path.insert(0, str(ROOT / "apps/macos"))
            from clean_review import archive_rows, package_rows
            # Keep the actual external-renderer migration fixture available across bundled review rebuilds.
            retained = {previous["TabriloSourceRevision"], raw["source"], "3fcf7a2bb347b63e1a9469f043bed1e053fd8e10"}
            older = package_rows(retained, "*/core/review.json",
                                 older_than=int(raw["build"]))
            if any(row["action"] == "archive" for row in older):
                archive_rows(older)
    print(destination)


if __name__ == "__main__":
    try:
        promote(Path(sys.argv[1]).absolute())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
