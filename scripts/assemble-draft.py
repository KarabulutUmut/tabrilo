"""Assemble only verified inputs from two native signers. No keys, approval or publishing."""
import argparse
import json
from pathlib import Path
import runpy
import shutil
import tempfile

ROOT = Path(__file__).resolve().parents[1]
validator = runpy.run_path(str(ROOT / "scripts/validate-draft.py"))
sha, require = validator["digest"], validator["require"]


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def assemble(windows, macos, sources, delivery, dest, commit, version, materials, config, *, rehearsal=False):
    """Keep feeds and machine receipts separate from the public pair."""
    names = validator["inventory"](version)
    require(not dest.exists() and not dest.is_symlink(), "choose a fresh output directory")
    purpose = "isolated-signed-rehearsal" if rehearsal else "signed-draft"
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        stage = Path(temp) / "candidate"
        stage.mkdir()
        for name in names:
            if name == "SHA256SUMS":
                continue
            if name in validator["volumes"](version):
                src = sources
            elif name in ("release-notes.txt", "materials-delivery.json"):
                src = delivery
            elif name == names[0] or name.startswith("windows-"):
                src = windows
            else:
                src = macos
            path = src / name
            require(path.is_file() and not path.is_symlink() and path.stat().st_size, "missing input " + name)
            shutil.copyfile(path, stage / name)
        (stage / "SHA256SUMS").write_bytes(validator["checksums"](stage, names[:2] + validator["volumes"](version)))
        validator["seal"](stage, commit, version, purpose)
        digest = sha(stage / "signed-candidate.json")
        # This is consistency validation only. Draft CI requires the independent protected digest.
        validator["check"](stage, commit, digest, materials, version, config, rehearsal=rehearsal)
        stage.rename(dest)
        return digest


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for field in ("windows", "macos", "sources", "delivery", "dest"):
        parser.add_argument(field, type=Path)
    parser.add_argument("commit")
    args = parser.parse_args()
    digest = assemble(args.windows, args.macos, args.sources, args.delivery, args.dest, args.commit,
                      read(ROOT / "shared/contracts/release.json")["version"],
                      read(ROOT / "packaging/materials.json"),
                      {p: read(ROOT / f"shared/contracts/{p}-update.json") for p in ("windows", "macos")})
    print("Validated locally. Awaiting independent manifest approval.", digest)
