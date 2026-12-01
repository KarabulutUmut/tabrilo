"""One-time owner migration. Both original preference files and defaults domains stay recoverable."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from promote_review import CORE, installation_lock, owned, require

EDITIONS = ("core", "office")
SUPPORT = Path.home() / "Library/Application Support"
BACKUP = SUPPORT / "Tabrilo Owner Migration"


def merge(primary, secondary):
    """Keep the live profile's schema and shortcuts. An opted-out profile contributes no history."""
    for profile in (primary, secondary):
        require(not profile or profile.get("version") in (1, 2, 3), "Unknown profile schema")
    result = dict(primary)
    seen = set()
    rows = []
    if primary.get("keepHistory", True):
        for profile in (primary, secondary):
            if profile.get("keepHistory", True):
                for row in profile.get("recent", []):
                    if row["path"] not in seen:
                        rows.append(row)
                        seen.add(row["path"])
    result["recent"] = rows[:50]
    return result


def profile(support, edition):
    return support / ("com.karabulutumut.tabrilo." + edition) / "preferences.json"


def snapshot(support, backup, primary):
    if backup.exists():
        owned(backup)
        require((backup / "primary").read_text() == primary, "An existing snapshot has a different primary edition")
        return
    with tempfile.TemporaryDirectory(dir=support, prefix=".tabrilo-profile-") as tmp:
        stage = Path(tmp) / "snapshot"
        stage.mkdir(mode=0o700)
        for edition in EDITIONS:
            source = profile(support, edition)
            if os.path.lexists(source):
                shutil.copyfile(owned(source), stage / (edition + ".json"))
            domain = "com.karabulutumut.tabrilo." + edition
            defaults = subprocess.run(["/usr/bin/defaults", "export", domain, "-"], capture_output=True)
            if defaults.returncode == 0:
                plistlib.loads(defaults.stdout)
                (stage / (edition + ".plist")).write_bytes(defaults.stdout)
            else:
                require(b"does not exist" in defaults.stderr or b"not found" in defaults.stderr, "Cannot read " + domain)
        (stage / "primary").write_text(primary)
        stage.rename(backup)


def migrate(support, backup, primary):
    snapshot(support, backup, primary)
    if (backup / "applied").exists():
        return
    saved = backup / (primary + ".json")
    other = backup / (("core" if primary == "office" else "office") + ".json")
    legacy = backup / (primary + ".plist")
    keys = plistlib.loads(legacy.read_bytes()).get("wheelBindings") if legacy.exists() else None
    if saved.exists() or other.exists() or keys:
        secondary = json.loads(other.read_bytes()) if other.exists() else {}
        active = json.loads(saved.read_bytes()) if saved.exists() else dict(secondary) or {"version": 3}
        if not saved.exists() and isinstance(keys, list) and sorted(keys) == ["Alt", "Ctrl", "Shift"]:
            active["modeKeys"] = keys
        result = merge(active, secondary)
        output = json.dumps(result, indent=2, ensure_ascii=False).encode()
        target = profile(support, "core")
        target.parent.mkdir(exist_ok=True, mode=0o700)
        owned(target.parent)
        old = backup / "core.json"
        current = owned(target).read_bytes() if os.path.lexists(target) else None
        require(current in (old.read_bytes() if old.exists() else None, output), "Core settings changed after snapshot")
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as staged:
            staged.write(output)
        os.replace(staged.name, target)
    (backup / "applied").touch(exist_ok=False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--primary", choices=EDITIONS, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    with installation_lock():
        migrate(SUPPORT, BACKUP, args.primary)
    print(f"Saved both profiles at {BACKUP}. Select the verified engine separately.")
