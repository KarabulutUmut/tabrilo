"""Install one source-built app with recoverable, same-volume publication."""
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile

import local_build as build
from promote_review import bundle_info, digest, installation_lock, owned, require

HOME = Path.home()
APPS = HOME / "Applications"
APP = APPS / "Tabrilo.app"
STATE = APPS / ".tabrilo-install.noindex"
SLOT = STATE / APP.name
RECEIPT = STATE / "receipt.json"
SUPPORT = HOME / "Library/Application Support"
LEGACY = SUPPORT / "Tabrilo Owner Migration/daily.json"
MIGRATION = ("Cannot verify this installation. Keep it intact. Restore its original receipt or "
             "move the entire app somewhere safe before a fresh install.")


def directory(path, private=False):
    mode = owned(path).lstat().st_mode
    require(stat.S_ISDIR(mode) and not mode & (0o077 if private else 0o022), f"Unsafe directory: {path}")
    return path


def read(path):
    if not os.path.lexists(path):
        return None
    directory(path.parent, private=True)
    s = path.lstat()
    require(stat.S_ISREG(s.st_mode) and s.st_nlink == 1 and not s.st_mode & 0o077
            and s.st_size <= 4096, f"Unsafe install receipt: {path}")
    data = json.loads(owned(path).read_bytes())
    require(isinstance(data, dict), "Invalid install receipt")
    return data


def write(current, spare=None):
    # The receipt is also the journal. Only 'current' is committed. A crash at
    # either rename leaves enough information to identify both directories.
    with tempfile.NamedTemporaryFile(mode="w", dir=directory(STATE, private=True), delete=False) as f:
        try:
            json.dump(dict(current=current, spare=spare), f)
            f.flush()
            os.fsync(f.fileno())
            os.replace(f.name, RECEIPT)
        except OSError:
            Path(f.name).unlink(missing_ok=True)
            raise


def identify(app, revision=None):
    inode = directory(app).stat().st_ino
    inventory = build.validate(app.parent, revision)
    info = bundle_info(app)
    source = info["TabriloSourceRevision"]
    require(re.fullmatch(r"[0-9a-f]{40}", source) and info["CFBundleVersion"].isdigit(),
            "Expected a clean source revision and build number")
    executable = digest(owned(app / "Contents/MacOS/Tabrilo"))
    require(directory(app).stat().st_ino == inode, "Bundle changed during validation")
    return dict(inode=inode, source=source, build=info["CFBundleVersion"],
                inventory=inventory, executable=executable)


def same(app, record):
    if not os.path.lexists(app):
        return record is None
    return isinstance(record, dict) and directory(app).stat().st_ino == record.get("inode")


def verify(app, record):
    require(same(app, record) and (record is None or identify(app) == record), MIGRATION)


def valid_record(record):
    return (record is None or
            isinstance(record, dict) and set(record) == {"inode", "source", "build", "inventory", "executable"}
            and type(record["inode"]) is int and record["inode"] > 0
            and isinstance(record["build"], str) and record["build"].isdigit()
            and all(isinstance(record[k], str) and re.fullmatch(r"[a-f0-9]+", record[k])
                    and len(record[k]) == length for k, length in (("source", 40), ("inventory", 64), ("executable", 64))))


def existing():
    legacy = read(LEGACY)
    require(not os.path.lexists(APPS / ".tabrilo-daily.noindex")
            and (legacy is None or set(legacy) == {"current"}),
            "An earlier installation is unfinished. Preserve both copies and resolve it first.")
    journal = read(RECEIPT)
    if journal is not None:
        require(set(journal) == {"current", "spare"}, "Invalid install journal")
        current, spare = journal["current"], journal["spare"]
        require(valid_record(current) and valid_record(spare), "Damaged install journal. Preserve both copies.")
        if spare is not None:
            recover(current, spare)
        else:
            require(not os.path.lexists(SLOT), "Unexpected staged app")
            if os.path.lexists(APP):
                verify(APP, current)
            else:
                return None
        return current

    require(not os.path.lexists(SLOT), "Missing install journal. Preserve the staged app.")
    if not os.path.lexists(APP):
        return None
    # The earlier receipt predates inode tracking. Require every original
    # field, including the independent executable hash and full inventory.
    require(legacy is not None, MIGRATION)
    record = identify(APP)
    require(legacy["current"] == {k: v for k, v in record.items() if k != "inode"}, MIGRATION)
    return record


def recover(current, spare):
    # Restore a displaced working copy even if validation of the new one failed.
    # An unexpected replacement or edited spare must survive for inspection.
    if not same(APP, current):
        require(same(APP, spare), "Unexpected app during recovery")
        verify(SLOT, current)
        build.idle()
        build.publish(APP, SLOT, exclusive=current is None)
    verify(APP, current)
    if os.path.lexists(SLOT):
        verify(SLOT, spare)
        build.idle()
        require(same(APP, current) and same(SLOT, spare), "Installation changed during cleanup")
        shutil.rmtree(SLOT)
    write(current)


def install():
    prior = existing()
    require(all(p == RECEIPT for p in STATE.iterdir()), f"Unrecognized staging files. Inspect {STATE} before retrying.")
    locations = APPS.stat(), STATE.stat()
    dev = build.previous()
    revision = build.source_revision()
    require(not revision.endswith("-dirty"), "Install from a clean Git checkout. Check git status.")
    initial = read(RECEIPT), read(LEGACY)
    # Only disposable compiler output enters this temporary directory. The
    # exchange below can never put the working app under automatic cleanup.
    with tempfile.TemporaryDirectory(prefix="compile-", dir=STATE) as folder:
        stage = Path(folder)
        build.compile_app(stage)
        candidate = identify(stage / APP.name, revision)
        require(build.source_revision() == revision, "Source changed while building")
        verify(APP, prior)
        require(os.path.samestat(directory(APPS).stat(), locations[0])
                and os.path.samestat(directory(STATE, private=True).stat(), locations[1]), "Staging path changed")
        require((read(RECEIPT), read(LEGACY)) == initial and not os.path.lexists(SLOT),
                "Install state changed during build")
        build.idle()
        write(prior, candidate)
        build.publish(stage / APP.name, SLOT, exclusive=True)

    try:
        require(same(APP, prior) and same(SLOT, candidate)
                and read(RECEIPT) == dict(current=prior, spare=candidate), "Installation changed before publication")
        build.idle()
        build.publish(SLOT, APP, exclusive=prior is None)
        verify(APP, candidate)
        verify(SLOT, prior)
        write(candidate, prior)
    except BaseException:
        # A signal may arrive just after the atomic receipt rename. Consult
        # disk before deciding which side is committed.
        existing()
        raise

    if prior is not None:
        build.idle()
        require(same(APP, candidate) and same(SLOT, prior), "Installation changed after publication")
        shutil.rmtree(SLOT)
        write(candidate)
    if dev is not None:
        require(build.previous() == dev, "Development output changed. Kept both apps.")
        build.idle()
        shutil.rmtree(build.TARGET)
    print(APP)


def main():
    directory(HOME)
    for path in (APPS, HOME / "Library", SUPPORT, SUPPORT / "com.karabulutumut.tabrilo.gestures"):
        path.mkdir(mode=0o700, exist_ok=True)
        directory(path)
    with build.checkout_lock(), installation_lock():
        STATE.mkdir(mode=0o700, exist_ok=True)
        directory(STATE, private=True)
        require(STATE.stat().st_dev == APPS.stat().st_dev, "Staging must share the Applications volume")
        install()


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
        sys.exit(f"{error}\nQuit Tabrilo fully and retry --install. Preserve {STATE} for recovery.")
