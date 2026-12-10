"""Seal and validate the exact independently signed native outputs. Never sign or publish."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SP = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
MAC_BLOCK = re.compile(rb"<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n?\Z")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def inventory(version):
    assets = [f"Tabrilo-{version}-win-x64-Setup.exe", f"Tabrilo-{version}-macos-arm64.zip"]
    return assets + ["windows-x64.xml", "windows-x64.xml.signature", "macos-arm64.xml", "release-notes.txt",
                     "windows-verification.json", "macos-verification.json"] + [
                         f"{platform}-{kind}.json" for platform in ("windows","macos") for kind in ("upgrade","exports")]


def seal(folder, commit, version, purpose):
    """The output digest still needs separate, protected owner approval."""
    hashes = {}
    for name in inventory(version):
        path = folder / name
        require(not path.is_symlink() and path.is_file() and path.stat().st_size, "missing candidate input " + name)
        hashes[name] = digest(path)
    data = dict(purpose=purpose, source=commit, version=version, sha256=hashes)
    with (folder / "signed-candidate.json").open("x", encoding="utf-8", newline="\n") as out:
        out.write(json.dumps(data, sort_keys=True, indent=2) + "\n")


def verify(public_key, signature, data):
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    try:
        Ed25519PublicKey.from_public_bytes(public_key).verify(base64.b64decode(signature, validate=True), data)
    except (InvalidSignature, ValueError) as e:
        raise ValueError("invalid Ed25519 signature") from e


def check(folder, commit, approved_digest, materials, version, config, *, rehearsal=False):
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and re.fullmatch(r"[a-f0-9]{64}", approved_digest or ""),
            "missing protected authorization")
    manifest = folder / "signed-candidate.json"
    require(not manifest.is_symlink() and digest(manifest) == approved_digest, "unapproved manifest")
    m = json.loads(manifest.read_text())
    purpose = "isolated-signed-rehearsal" if rehearsal else "signed-draft"
    require((m["purpose"], m["source"], m["version"]) == (purpose, commit, version), "unreviewed source, version or purpose")
    for group, flavor in [("windows-x64","office"), ("macos-arm64","core")]:
        components = materials[group][flavor]
        require(components and all(materials["components"][c]["status"] == "approved" for c in components), "unapproved materials")
    require(config["macos"]["publisherMode"] == "ad-hoc", "unsupported Mac publisher mode")
    require(config["windows"]["publicKey"] != config["macos"]["publicKey"], "use independent update keys")
    contract = json.loads((ROOT / "shared/contracts/release.json").read_text())
    require(rehearsal or (config["windows"]["feed"] == contract["windowsFeed"] and
            config["windows"]["installerOrigin"] == "https://github.com" and
            config["windows"]["installerRedirectOrigin"] == "https://release-assets.githubusercontent.com"), "unconfigured Windows origin")
    names = inventory(version)
    require(set(m["sha256"]) == set(names) and {p.name for p in folder.iterdir()} == set(names + [manifest.name]),
            "incorrect candidate inventory")
    for name in names:
        path = folder / name
        require(not path.is_symlink() and path.is_file() and path.stat().st_size and digest(path) == m["sha256"][name],
                "changed candidate bytes: " + name)
    for platform, asset, feed in [("windows",names[0],names[2]), ("macos",names[1],names[4])]:
        win = platform == "windows"
        report = json.loads((folder / (platform+"-verification.json")).read_text(encoding="utf-8-sig"))
        key = base64.b64decode(config[platform]["publicKey"] or "", validate=True)
        require(len(key) == 32, "unconfigured update key")
        # A reviewed native verifier signs the canonical record after collecting its actual
        # platform outputs. Protected manifest approval binds both these records and their inputs.
        attestation = report.pop("attestation")
        verify(key, attestation, json.dumps(report, sort_keys=True, separators=(",",":")).encode())
        require((folder/feed).stat().st_size <= 1024*1024, "oversized feed")
        body = (folder/feed).read_bytes()
        if win:
            sig = (folder/names[3]).read_text("ascii").strip()
        else:
            match = MAC_BLOCK.search(body)
            require(match and int(match[2]) == match.start(), "invalid Sparkle signed-feed envelope")
            sig, body = match[1], body[:match.start()]
        verify(key, sig, body)
        require(b"<!DOCTYPE" not in body.upper(), "unsupported feed DTD")
        rss = ET.fromstring(body)
        item, = rss.findall("./channel/item")
        enclosure, = item.findall("enclosure")
        attrs = enclosure.attrib
        channel = ("isolated-test" if win else "rehearsal-core-arm64") if rehearsal else ("stable" if win else "stable-core-arm64")
        minimum = "10.0.19041" if win else "15.0"
        origin = "https://release.invalid" if rehearsal else "https://github.com/"+contract["repository"]+"/releases/download"
        url = f"{origin}/v{version}/{asset}"
        require(item.findtext(SP+"channel") == channel and item.findtext(SP+"minimumSystemVersion") == minimum and
                attrs["url"] == url and int(attrs["length"]) == (folder/asset).stat().st_size, "incompatible feed identity")
        verify(key, attrs[SP+"edSignature"], (folder/asset).read_bytes())
        expected = dict(source=commit,version=version,platform=platform,architecture="x64" if win else "arm64",
                        channel=channel,minimumOS=minimum,url=url,assetSHA256=m["sha256"][asset],feedSHA256=m["sha256"][feed],
                        publicKeySHA256=hashlib.sha256(key).hexdigest(),
                        feedSignatureSHA256=hashlib.sha256(base64.b64decode(sig,validate=True)).hexdigest(),
                        assetSignatureSHA256=hashlib.sha256(base64.b64decode(attrs[SP+"edSignature"],validate=True)).hexdigest())
        require(all(report.get(k) == v for k,v in expected.items()), "native evidence does not match signed bytes")
        require(report.get("purpose") == purpose, "native verification purpose mismatch")
        if win:
            require(attrs.get("flavor") == "office" and attrs.get(SP+"os") == "windows-x64" and
                    attrs.get(SP+"version") == version and attrs["sha256"].lower() == expected["assetSHA256"] and
                    report.get("productVersion") == version and re.fullmatch(r"\d{8}-\d{6}-[a-f0-9]{8}",report["build"]),
                    "wrong Windows version, edition or build")
            require(report.get("publisherMode") == ("isolated-test" if rehearsal else "authenticode") and
                    re.fullmatch("[A-Fa-f0-9]{64}",report.get("signerCertificateSHA256","")) and
                    re.fullmatch("[A-Fa-f0-9]{64}",report.get("timestampCertificateSHA256","")), "missing native publisher evidence")
            require(rehearsal or report["signerCertificateSHA256"].upper() ==
                    (config["windows"].get("publisherCertificateSHA256") or "").upper(), "unapproved Windows publisher certificate")
        else:
            require(report.get("publisherMode") == config[platform]["publisherMode"] and
                    re.fullmatch("[a-f0-9]{40}",report.get("cdhash","")), "wrong native Mac signature mode")
            require(item.findtext(SP+"shortVersionString") == version and report["build"] == item.findtext(SP+"version") and
                    str(report["build"]).isdecimal() and int(report["build"]) > int(report["previousBuild"]) > 0,
                    "stale Sparkle build or version")
        for kind, field in (("upgrade","installedUpgradeReceiptSHA256"), ("exports","offlineExportReceiptSHA256")):
            name = f"{platform}-{kind}.json"
            require(report.get(field) == m["sha256"][name], "missing native run receipts")
            run = json.loads((folder/name).read_text(encoding="utf-8-sig"))
            require(all(run.get(k) == v for k,v in {**expected,"build":report["build"],"kind":kind}.items()),
                    "native run is bound to another candidate")
            if kind == "upgrade":
                require(run["fromBuild"] != report["build"] and run["relaunchedBuild"] == report["build"] and
                        run["beforeProfileSHA256"] == run["afterProfileSHA256"] and
                        re.fullmatch("[a-f0-9]{64}",run["beforeProfileSHA256"]), "missing installed upgrade evidence")
                if not win:
                    require(run["fromBuild"] == report["previousBuild"], "Sparkle predecessor mismatch")
            else:
                for ext in ("docx","pptx"):
                    pages = run[ext]["decodedPageSHA256"]
                    require(run[ext]["sourceBefore"] == run[ext]["sourceAfter"] and
                            re.fullmatch("[a-f0-9]{64}",run[ext]["sourceBefore"]) and
                            len(pages) == 2 and pages[0] != pages[1] and
                            all(re.fullmatch("[a-f0-9]{64}",h) for h in pages), "incomplete offline export evidence")
    return names[:2]


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("input",type=Path)
    p.add_argument("commit")
    p.add_argument("--seal", choices=["isolated-signed-rehearsal","signed-draft"])
    a = p.parse_args()
    load = lambda f: json.loads((ROOT/f).read_text())
    version = load("shared/contracts/release.json")["version"]
    if a.seal:
        seal(a.input,a.commit,version,a.seal)
        print(digest(a.input/"signed-candidate.json"))
    else:
        if a.commit != os.environ.get("TABRILO_APPROVED_RELEASE_COMMIT"):
            sys.exit("Missing protected source approval.")
        for name in check(a.input,a.commit,os.environ.get("TABRILO_APPROVED_MANIFEST_SHA256",""),load("packaging/materials.json"),
                          version, {k:load("shared/contracts/"+k+"-update.json") for k in ("macos","windows")}):
            print(name)
