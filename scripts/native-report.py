"""Bind two measured run receipts to final bytes. Never generate, import or use a signing key."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import runpy
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
validator = runpy.run_path(str(ROOT / "scripts/validate-draft.py"))
sha, require, sp = validator["digest"], validator["require"], validator["SP"]


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def canonical(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":")).encode()


def prepare(folder, platform, publisher, public, *, rehearsal=False):
    """Return canonical bytes to the native signer after verification. No placeholder observations."""
    win = platform == "windows"
    version = read(ROOT / "shared/contracts/release.json")["version"]
    names = validator["inventory"](version)
    asset, feed = (names[0], names[2]) if win else (names[1], names[4])
    if not win and "archive" in publisher:
        require(publisher["channel"] == ("review" if rehearsal else "stable") and
                publisher["archive"] == asset, "unexpected Mac readback")
        publisher = dict(publisher, assetSHA256=publisher["sha256"])
    key = base64.b64decode(public, validate=True)
    require(len(key) == 32, "missing platform key")
    require((folder/feed).stat().st_size <= 1024*1024, "oversized feed")
    data = (folder/feed).read_bytes()
    if win:
        sig = (folder/names[3]).read_text("ascii").strip()
    else:
        match = validator["MAC_BLOCK"].search(data)
        require(match and int(match[2]) == match.start(), "invalid Sparkle envelope")
        sig, data = match[1], data[:match.start()]
    validator["verify"](key, sig, data)
    item, = ET.fromstring(data).findall("./channel/item")
    offer, = item.findall("enclosure")
    signature = offer.get(sp+"edSignature")
    validator["verify"](key, signature, (folder/asset).read_bytes())

    def encoded_hash(value):
        return hashlib.sha256(base64.b64decode(value, validate=True)).hexdigest()

    purpose = "isolated-signed-rehearsal" if rehearsal else "signed-draft"
    common = dict(version=version, platform=platform, architecture="x64" if win else "arm64",
                  source=publisher["source"], build=publisher["build"], url=offer.get("url"),
                  channel=item.findtext(sp+"channel"), minimumOS=item.findtext(sp+"minimumSystemVersion"),
                  assetSHA256=sha(folder/asset), feedSHA256=sha(folder/feed), publicKeySHA256=encoded_hash(public),
                  feedSignatureSHA256=encoded_hash(sig), assetSignatureSHA256=encoded_hash(signature))
    for k in ("version", "platform", "architecture", "assetSHA256"):
        require(publisher[k] == common[k], "wrong publisher readback")
    record = dict(common, purpose=purpose, publisherMode=publisher["publisherMode"])
    require(publisher["publisherMode"] == (("isolated-test" if rehearsal else "authenticode") if win else "ad-hoc"),
            "unexpected publisher mode")
    for field in (("productVersion","signerCertificateSHA256","timestampCertificateSHA256") if win else ("cdhash",)):
        record[field] = publisher[field]
    for kind, field in (("upgrade","installedUpgradeReceiptSHA256"), ("exports","offlineExportReceiptSHA256")):
        path = folder / f"{platform}-{kind}.json"
        run = read(path)
        require(run["kind"] == kind and all(run[k] == value for k, value in common.items()), "unrelated native run")
        if kind == "upgrade":
            record["previousBuild"] = run["fromBuild"]
        record[field] = sha(path)
    return canonical(record)


def finish(data, public, signature):
    validator["verify"](base64.b64decode(public, validate=True), signature, data)
    return canonical(dict(json.loads(data), attestation=signature)) + b"\n"


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("platform", choices=("windows","macos"))
    p.add_argument("folder", type=Path)
    p.add_argument("publisher", type=Path)
    p.add_argument("--signature", type=Path, help="Detached base64 Ed25519 signature from native signer")
    a = p.parse_args()
    public = read(ROOT / f"shared/contracts/{a.platform}-update.json")["publicKey"]
    body = prepare(a.folder, a.platform, read(a.publisher), public)
    path = a.folder / f"{a.platform}-attest.json"
    if a.signature:
        require(path.read_bytes() == body, "changed native report")
        body = finish(body, public, a.signature.read_text("ascii").strip())
        path = a.folder / f"{a.platform}-verification.json"
    with path.open("xb") as output:
        output.write(body)
