"""Install one source-built app with recoverable, same-volume publication."""
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

import install_work as work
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
    work.replace_receipt(RECEIPT, dict(current=current, spare=spare))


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
    work.finish_receipt(STATE)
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
            # A kill immediately after staging can leave an empty compiler
            # directory. Close it before starting any new cleanup operation.
            finish_compile()
            recover(current, spare)
        else:
            require(not os.path.lexists(SLOT) and not work.pending(STATE, "remove"),
                    f"Unexpected staged app or cleanup proof in {STATE}")
            if os.path.lexists(APP):
                verify(APP, current)
            else:
                return None
        return current

    require(not os.path.lexists(SLOT) and not work.pending(STATE, "remove"),
            f"Missing install journal. Preserve {STATE}.")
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
    retire(current, spare)


def dispose(parent, bundle, record, guard):
    def entries(path, resuming):
        details = {}
        inventory = build.inventory(path, details)
        if not resuming:
            require(inventory == record["inventory"], f"Changed staged app: {path}")
            verify(path, record)
        return details

    work.remove_tree(parent, bundle, entries, record, guard)


def retire(current, spare):
    def guard():
        build.idle()
        require(same(APP, current) and same(SLOT, spare) and read(RECEIPT) == dict(current=current, spare=spare),
                "Installation changed during cleanup")

    dispose(STATE, SLOT, spare, guard)
    write(current)


def finish_compile():
    data = work.pending(STATE, "compile")
    if data is None:
        return
    stage = work.path_for(STATE, "compile", data)
    if os.path.lexists(stage):
        stage = work.checked(STATE, "compile", data)
        fd = work.compiler_lock(stage)
        try:
            scratch, bundle = stage / "build", stage / APP.name
            removal = work.pending(stage, "remove")
            proof = work.path_for(stage, "remove", removal) if removal else None
            for item in stage.iterdir():
                require(item in (scratch, bundle, proof), f"Unexpected compile output: {item}")
            if os.path.lexists(bundle) or removal:
                # This candidate never entered the exchange. A completed
                # application still needs its own proof, even inside scratch.
                if "candidate" not in data:
                    require(directory(bundle).stat().st_ino == data.get("product"),
                            f"Unrecognized completed product: {bundle}")
                    data["candidate"] = identify(bundle, data["source"])
                    work.mark(STATE, "compile", data)
                dispose(stage, bundle, data["candidate"], build.idle)
            if os.path.lexists(scratch):
                require(directory(scratch, private=True).stat().st_ino == data.get("scratch")
                        or ("scratch" not in data and not any(scratch.iterdir())), f"Unknown compiler tree: {scratch}")
                # Only this reserved, inode-bound compiler tree is disposable.
                # Reject redirects, external links, hard links and special files.
                product = scratch / APP.name
                if os.path.lexists(product):
                    require(directory(product).stat().st_ino == data.get("product")
                            or ("product" not in data and not any(product.iterdir())), f"Unknown product: {product}")
                files = {}
                build.inventory(scratch, files)
                for name in files:
                    if name.lower().endswith(".app"):
                        require(name == APP.name or name.startswith(APP.name + "/Contents/")
                                and Path(name).name in ("OfficeWorker.app", "Updater.app", "LibreOffice.app"),
                                f"Unexpected application: {scratch / name}")
                shutil.rmtree(scratch)
            stage.rmdir()
        finally:
            os.close(fd)
    work.clear(STATE, "compile")


def stage_build(prior, revision):
    locations = APPS.stat(), STATE.stat()
    initial = read(RECEIPT), read(LEGACY)
    stage, data = work.reserve(STATE, "compile", source=revision)
    scratch = stage / "build"
    scratch.mkdir(mode=0o700)
    data["scratch"] = scratch.stat().st_ino
    work.mark(STATE, "compile", data)
    product = scratch / APP.name
    product.mkdir()
    data["product"] = product.stat().st_ino
    work.mark(STATE, "compile", data)
    try:
        build.compile_app(stage)
    except BaseException:
        finish_compile()
        raise
    candidate = identify(stage / APP.name, revision)
    require(candidate["inode"] == data["product"], "Compiler product was replaced")
    data["candidate"] = candidate
    work.mark(STATE, "compile", data)
    require(build.source_revision() == revision, "Source changed while building")
    try:
        verify(APP, prior)
    except BaseException:
        finish_compile()
        raise
    require(os.path.samestat(directory(APPS).stat(), locations[0])
            and os.path.samestat(directory(STATE, private=True).stat(), locations[1]), "Staging path changed")
    require((read(RECEIPT), read(LEGACY)) == initial and not os.path.lexists(SLOT),
            "Install state changed during build")
    build.idle()
    write(prior, candidate)
    build.publish(stage / APP.name, SLOT, exclusive=True)
    finish_compile()
    return candidate


def retire_development(current, record):
    # Keep checkout-specific cleanup evidence in that checkout, even when
    # the user's Applications folder lives on another volume.
    def entries(path, resuming):
        if not resuming:
            require(build.previous() == record["inventory"], "Changed developer output. Kept both apps.")
        details = {}
        build.inventory(path, details)
        return details

    def guard():
        build.idle()
        require(current and same(APP, current), "Missing committed app. Keep the development build.")

    work.remove_tree(build.OUTPUT, build.TARGET, entries, record, guard)


def install():
    prior = existing()
    finish_compile()
    for item in STATE.iterdir():
        require(item == RECEIPT, f"Unknown staging item: {item}. Keep it intact and move it aside after inspection.")
    interrupted = work.pending(build.OUTPUT, "remove")
    if interrupted:
        retire_development(prior, interrupted["record"])
    dev = build.previous()
    if dev:
        dev = dict(inode=build.TARGET.stat().st_ino, inventory=dev)
    revision = build.source_revision()
    require(not revision.endswith("-dirty"), "Install from a clean Git checkout. Check git status.")
    candidate = stage_build(prior, revision)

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
        retire(candidate, prior)
    if dev:
        retire_development(candidate, dev)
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
        sys.exit(f"{error}\nQuit Tabrilo fully and retry --install. Keep {APP} and {STATE} intact. "
                 "If recovery stops again, back up both and restore the changed item from a verified copy "
                 "or get help before moving any recovery files.")
