"""Validate the owner-approved, already signed package set before creating a draft."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def check(folder, commit, approved_digest, materials, version, config):
    def require(condition, reason):
        if not condition:
            raise ValueError(reason)
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and re.fullmatch(r"[a-f0-9]{64}", approved_digest or ""), "missing protected authorization")
    manifest = folder / "signed-candidate.json"
    require(not manifest.is_symlink() and digest(manifest) == approved_digest, "unapproved manifest")
    m = json.loads(manifest.read_text())
    require(m["purpose"] == "signed-draft" and m["source"] == commit and m["version"] == version, "unreviewed source, version or purpose")
    for group, flavor in [("windows-x64","office"),("macos-arm64","core")]:
        require(all(materials["components"][c]["status"] == "approved" for c in materials[group][flavor]), "unapproved materials")
    require(config["windows"]["feed"] == "https://karabulutumut.github.io/tabrilo/updates/windows-x64.xml" and
            config["windows"]["installerOrigin"] == "https://github.com" and
            config["windows"]["installerRedirectOrigin"] == "https://release-assets.githubusercontent.com", "unconfigured Windows origin")
    import base64
    for channel in ("windows","macos"):
        require(len(base64.b64decode(config[channel]["publicKey"] or "",validate=True)) == 32, "unconfigured update key")
    require(config["macos"]["publisherMode"] in ("ad-hoc","developer-id"), "missing Mac publisher decision")
    assets = [f"Tabrilo-{version}-win-x64-Setup.exe", f"Tabrilo-{version}-macos-arm64.zip"]
    inputs = assets + ["windows-x64.xml","windows-x64.xml.signature","macos-arm64.xml","release-notes.txt",
                       "windows-verification.json","macos-verification.json"]
    require(set(m["sha256"]) == set(inputs), "incorrect candidate inventory")
    for name in inputs:
        path = folder / name
        require(not path.is_symlink() and path.is_file() and path.stat().st_size > 0 and
                digest(path) == m["sha256"][name], "changed candidate bytes: " + name)
    # The protected environment approves the digest of this exact set of native verification records.
    for os_name, file, checks in [
            ("windows",assets[0],["publisher","timestamp","feedSignature","installerSignature","installedUpgrade","offlineExports"]),
            ("macos",assets[1],["nestedSignatures","vendorEngine","feedSignature","archiveSignature","installedUpgrade","offlineExports","zipRoundTrip"])]:
        evidence=json.loads((folder/(os_name+"-verification.json")).read_text())
        require(evidence["source"] == commit and evidence["version"] == version and evidence["assetSHA256"] == digest(folder/file)
                and evidence["channel"] == "stable" and all(evidence["checks"].get(k) is True for k in checks), "missing native verification evidence")
    return assets


if __name__ == "__main__":
    p=argparse.ArgumentParser()
    p.add_argument("input",type=Path)
    p.add_argument("commit")
    a=p.parse_args()
    load=lambda f: json.loads((ROOT/f).read_text())
    if a.commit != os.environ.get("TABRILO_APPROVED_RELEASE_COMMIT"):
        sys.exit("Missing protected source approval.")
    for name in check(a.input,a.commit,os.environ.get("TABRILO_APPROVED_MANIFEST_SHA256",""),load("packaging/materials.json"),
                      load("shared/contracts/release.json")["version"],
                      {k:load("shared/contracts/"+k+"-update.json") for k in ("macos","windows")}):
        print(name)
