"""Inventory and reversibly archive project-owned builds, keeping two verified Core ZIPs."""
import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from promote_review import CORE, ROOT, PACKAGES, bundle_info, check_bundle, digest, installation_lock, owned, receipt, require

ARTIFACTS = ROOT / "artifacts"
ARCHIVE = Path.home() / "Library/Application Support/Tabrilo Build Archive.noindex"
CANONICAL = Path.home() / "Applications/Tabrilo.app"
IDENTITIES = {CORE, "com.karabulutumut.tabrilo.office", "com.karabulutumut.tabrilo", "com.karabulutumut.tabrilo.finder-diagnostic"}


def file_bytes(path):
    if path.is_file():
        return path.stat().st_size
    return sum(os.lstat(Path(directory) / name).st_size for directory, _, files in os.walk(path) for name in files)


def expanded():
    for directory, children, _ in os.walk(ARTIFACTS):
        for name in children[:]:
            if name.endswith(".app"):
                children.remove(name)
                if name == "Tabrilo.app":
                    yield Path(directory) / name


def owned_build(app):
    info = bundle_info(app)
    supported = info.get("CFBundleIdentifier") in IDENTITIES
    # The pre-identity media harness is identifiable only by its accompanying test source.
    if app == ARTIFACTS / "macos/media-dev/Tabrilo.app":
        supported = (app.parent / "contract.swift").is_file() and (app.parent / "PasteReceiver").is_file()
    return (supported and app.resolve() == app and app.is_relative_to(ARTIFACTS)
            and info.get("CFBundleExecutable") == "Tabrilo" and owned(app / "Contents/MacOS/Tabrilo").is_file())


REHEARSALS = Path.home() / "Applications/Tabrilo Rehearsals"


def synthetic_rehearsal(path):
    if not (path.parent == REHEARSALS and re.fullmatch(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}", path.name)):
        return False
    owned(path)
    children = list(path.iterdir())
    return (len(children) == 1 and children[0].name == "export.txt" and owned(children[0]).is_file()
            and children[0].stat().st_size == len(b"Synthetic preserved export.\n") and children[0].read_bytes() == b"Synthetic preserved export.\n")


def inventory(retained):
    rows = []
    for app in sorted(expanded()):
        try:
            info = bundle_info(app)
            action = "archive" if owned_build(app) else "preserve"
        except (OSError, ValueError, plistlib.InvalidFileException):
            info, action = {}, "preserve"
        review = app.parent / "review.json"
        rows.append(dict(path=str(app), category="expanded package" if review.exists() else "development build",
                         id=info.get("CFBundleIdentifier"), source=info.get("TabriloSourceRevision"), version=info.get("CFBundleShortVersionString"),
                         build=info.get("CFBundleVersion"), receipt=str(review) if review.exists() else None,
                         bytes=file_bytes(app) if action == "archive" else None, action=action))
    if REHEARSALS.is_dir() and REHEARSALS.resolve() == REHEARSALS:
        for folder in sorted(REHEARSALS.iterdir()):
            if folder.is_dir() and not folder.is_symlink() and synthetic_rehearsal(folder):
                evidence = ARTIFACTS / "macos/rehearsals" / folder.name / "result.json"
                rows.append(dict(path=str(folder), category="finished rehearsal directory", bytes=file_bytes(folder),
                                 receipt=str(evidence) if evidence.exists() else None, action="archive"))
    for edition in ("Core", "Office"):
        legacy = Path.home() / "Applications" / ("Tabrilo " + edition) / "Tabrilo.app"
        if os.path.lexists(legacy):
            # Legacy paths may belong to the owner. Never move an unverified installation.
            rows.append(dict(path=str(legacy), category="legacy owner installation", action="preserve",
                             bytes=file_bytes(legacy) if legacy.resolve() == legacy else None))
    rows.extend(package_rows(retained))
    return rows


def package_rows(retained, pattern="*/*/review.json", older_than=None):
    rows = []
    for file in sorted(PACKAGES.glob(pattern)):
        raw = receipt(file.parent)
        archive = file.parent / raw["archive"]
        if not archive.exists():
            continue
        if older_than is not None and int(raw["build"]) >= older_than:
            continue
        owned(archive)
        require(digest(archive) == raw["sha256"], f"Archive differs from receipt: {archive}")
        action = "keep" if raw["edition"] == "core" and raw["source"] in retained else "archive"
        rows.append(dict(path=str(archive), category="review ZIP", source=raw["source"], id="com.karabulutumut.tabrilo." + raw["edition"],
                         version=raw["version"], build=raw["build"], receipt=str(file), bytes=archive.stat().st_size, action=action))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rollback", required=True, help="Full source revision of the rollback Core ZIP")
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--keep-finder-copy", type=Path, help="Keep the last working bundle until the owner grants the new app Accessibility")
    args = parser.parse_args()
    require(re.fullmatch(r"[a-f0-9]{40}", args.rollback), "Expected a full rollback revision")
    current = bundle_info(CANONICAL)["TabriloSourceRevision"] if CANONICAL.exists() else None
    with installation_lock():
        rows = inventory({args.rollback, current})
        if args.keep_finder_copy:
            keep = owned(args.keep_finder_copy.absolute())
            matches = [row for row in rows if row["path"] == str(keep) and row["action"] == "archive" and keep.suffix == ".app"]
            require(len(matches) == 1, "The retained Finder copy must identify one inventoried project build")
            matches[0]["action"] = "keep for Finder permission"
        if not args.apply:
            print(json.dumps(rows, indent=2))
            return
        require(current and current != args.rollback, "Install the verified candidate and choose a distinct rollback package")
        check_bundle(CANONICAL, receipt(PACKAGES / current / "core"))
        require(sum(row["action"] == "keep" for row in rows) == 2, "Both retained review ZIPs must verify")
        archive_rows(rows)


def archive_rows(rows):
    ARCHIVE.mkdir(exist_ok=True, mode=0o700)
    owned(ARCHIVE)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    run = ARCHIVE / stamp
    run.mkdir(mode=0o700)
    journal = run / "manifest.json"
    for row in rows:
        if row["action"] == "archive":
            path = Path(row["path"])
            target = (run / "rehearsals" / path.name if path.parent == REHEARSALS else run / path.relative_to(ARTIFACTS))
            if path.suffix == ".app":
                target = target.with_suffix(".saved-bundle")
            row["recoverFrom"] = str(target)
    journal.write_text(json.dumps(rows, indent=2))
    for row in rows:
        if row["action"] != "archive":
            continue
        path = owned(Path(row["path"]))
        target = Path(row["recoverFrom"])
        target.parent.mkdir(parents=True, exist_ok=True)
        require(not os.path.lexists(target) and path.stat().st_dev == run.stat().st_dev, "Archive must be a new same-volume destination")
        if path.parent == REHEARSALS:
            require(synthetic_rehearsal(path), "Rehearsal contents changed")
        elif path.suffix == ".app":
            require(owned_build(path), "Build identity changed")
        else:
            require(digest(path) == receipt(path.parent)["sha256"], "Package bytes changed")
            # Keep the original small receipt alongside its moved ZIP as well.
            (target.parent / "review.json").write_bytes((path.parent / "review.json").read_bytes())
        path.rename(target)
    print(journal)


if __name__ == "__main__":
    main()
