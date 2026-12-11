"""Collect or recheck synthetic export and file inventories for an unsigned rehearsal."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import runpy
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
draft = runpy.run_path(str(ROOT / "scripts/validate-draft.py"))
sha, require, sp = draft["digest"], draft["require"], draft["SP"]


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def inspect_inventory(path, platform):
    lines = path.read_text(encoding="utf-8-sig").splitlines()
    win = platform == "windows"
    if win:
        require(lines.pop(0) == "office", "wrong Setup inventory")
    files = {}
    for line in lines:
        digest, name = line.split("\t" if win else "  ./", 1)
        if win and digest == "dir":
            continue
        name = name.replace("\\", "/")
        require(re.fullmatch("[a-fA-F0-9]{64}", digest) and name not in files, "invalid inventory")
        files[name] = digest.lower()
    if win:
        required = ["Tabrilo.exe", "tools/qpdf/qpdf.exe", "tools/office/program/soffice.com",
                    "licenses/NSIS-COPYING.txt", "licenses/components.json", "licenses/THIRD_PARTY_NOTICES.txt",
                    "licenses/magick.net-q8-x64-Notice.txt", "licenses/Upstream/qpdf-NOTICE.txt",
                    "tools/office/LICENSE.html", "tools/office/license.txt", "tools/office/NOTICE",
                    "tools/office/CREDITS.fodt", "licenses/microsoft.windowsappsdk.interactiveexperiences-license.txt",
                    "licenses/microsoft.windowsappsdk.base-license.txt"]
        require(files["licenses/materials.json"] == sha(ROOT / "packaging/materials.json"), "material drift")
        runtime = read(ROOT / "packaging/materials.json")["components"]["runtime"]
        for exceptions in runtime["exceptions"].values():
            required.extend(exceptions)
        require(files["licenses/THIRD_PARTY_NOTICES.txt"] == sha(ROOT/"THIRD_PARTY_NOTICES.txt"), "notice drift")
    else:
        required = ["Contents/MacOS/Tabrilo", "Contents/Helpers/qpdf/bin/qpdf", "Contents/Helpers/TabriloWebP",
                    "Contents/MacOS/TabriloArchiveReader",
                    "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"]
        required += ["Contents/Resources/licenses/" + name for name in
                     ("Sparkle-LICENSE.txt", "libarchive-COPYING.txt", "libarchive-notices.txt", "webp/COPYING",
                      "qpdf-NOTICE.txt", "THIRD_PARTY_NOTICES.txt", "LibreOffice-macos-sources.json")]
        prefix = "Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.bundle/Contents/"
        required += [prefix + name for name in ("MacOS/soffice", "Resources/LICENSE", "Resources/NOTICE")]
        require(files["Contents/Resources/licenses/THIRD_PARTY_NOTICES.txt"] == sha(ROOT/"THIRD_PARTY_NOTICES.txt"),
                "notice drift")
    keys = {key.casefold() for key in files} if win else set(files)
    for name in required:
        require((name.casefold() if win else name) in keys, "missing package file " + name)
    return len(files)


def collect(platform, package, outputs):
    win = platform == "windows"
    review = read(package / "review.json")
    inventory = package / ("payload/payload.receipt" if win else "inventory.sha256")
    if win:
        require(sha(inventory) == review["receiptSha256"].lower(), "wrong payload receipt")
    files = inspect_inventory(inventory, platform)
    exports = {}
    for ext, count in (("pdf", 2), ("png", 2 if win else 4), ("jpg", 2 if win else 4)):
        rows = [sha(p) for p in sorted(outputs.rglob("*." + ext)) if p.is_file()]
        require(len(set(rows)) >= count, "missing or repeated page exports " + ext)
        exports[ext] = rows
    data = dict(platform=platform, source=review["identity"]["sourceCommit"] if win else review["source"],
                build=review["identity"]["build"] if win else review["build"], sha256=review["sha256"].lower(),
                inventorySHA256=sha(inventory), files=files, exports=exports,
                inputs={e: sha(ROOT / f"tests/fixtures/hyperlink.{e}") for e in ("docx","pptx")})
    if win:
        with Path("inventory.txt").open("xb") as out:
            out.write(inventory.read_bytes())
    else:
        data["symlinksSHA256"] = sha(package / "symlinks.txt")
    with ((Path.cwd() if win else package) / "exports.json").open("x", encoding="utf-8") as out:
        json.dump(data, out, sort_keys=True, indent=2)


def verify(folder, platform):
    win = platform == "windows"
    release = runpy.run_path(str(ROOT / "scripts/release-candidate.py"))
    row = release["verify_test_receipt"](platform, folder / (platform + ".json"))
    test = read(folder / "signature-test.json")
    require(test["publisherStatus"] == "NotSigned" if win else
            test["publisherMode"] == "ad-hoc" and re.fullmatch("[a-f0-9]{40}", test["cdhash"]),
            "unexpected rehearsal publisher")
    exports = read(folder / "exports.json")
    inventory = folder / "inventory.txt"
    require(all(exports[k] == row[k] for k in ("platform", "source", "build", "sha256")) and
            sha(inventory) == exports["inventorySHA256"] and
            inspect_inventory(inventory, platform) == exports["files"], "wrong native inventory or export evidence")
    if win:
        files = {line.split("\t")[1].replace("\\","/"): line.split("\t")[0].lower()
                 for line in inventory.read_text(encoding="utf-8-sig").splitlines()[1:]}
        require(files["licenses/components.json"] == sha(folder / "components.json"), "changed component list")
        deployed = read(folder / "windows-appsdk.json")
        require(deployed and all(files[r["file"]] == r["sha256"].lower() for r in deployed), "App SDK drift")
    else:
        require(exports["symlinksSHA256"] == sha(folder / "symlinks.txt"), "changed bundle link list")
    for e in ("docx", "pptx"):
        require(exports["inputs"][e] == sha(ROOT / f"tests/fixtures/hyperlink.{e}"), "fixture drift")
    for ext in ("pdf","png","jpg"):
        hashes = exports["exports"][ext]
        require(len(set(hashes)) >= (2 if win or ext == "pdf" else 4) and
                all(re.fullmatch("[a-f0-9]{64}", h) for h in hashes), "missing offline evidence")
    feed = folder / "test-feed.xml"
    require(feed.stat().st_size <= 1024*1024 and sha(feed) == test["feedSHA256"].lower(), "changed native test feed")
    body = feed.read_bytes()
    if win:
        signature = test["feedSignature"]
    else:
        block = draft["MAC_BLOCK"].search(body)
        require(block and int(block[2]) == block.start(), "invalid Sparkle envelope")
        signature, body = block[1], body[:block.start()]
    draft["verify"](base64.b64decode(test["publicKey"], validate=True), signature, body)
    item, = ET.fromstring(body).findall("./channel/item")
    enclosure, = item.findall("enclosure")
    require(item.findtext(sp+"minimumSystemVersion") == ("10.0.19041" if win else "15.0") and
            item.findtext(sp+"channel") == test["channel"] and enclosure.get("url") == test["url"] and
            int(enclosure.get("length")) == row["bytes"] and
            enclosure.get(sp+"edSignature") == test["installerSignature" if win else "archiveSignature"],
            "wrong native test offer")
    if win:
        require(enclosure.get("flavor") == "office" and enclosure.get(sp+"os") == "windows-x64" and
                enclosure.get("sha256").lower() == row["sha256"] and
                enclosure.get(sp+"version") == row["version"], "wrong test installer")
    else:
        require(item.findtext(sp+"version") == row["build"] and int(row["build"]) > 1796149906 and
                item.findtext(sp+"shortVersionString") == row["version"], "wrong or stale ZIP")
    return test["publicKey"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    actions = parser.add_subparsers(dest="action", required=True)
    capture = actions.add_parser("collect")
    capture.add_argument("platform", choices=("windows","macos"))
    capture.add_argument("package", type=Path)
    capture.add_argument("exports", type=Path)
    check = actions.add_parser("verify")
    check.add_argument("receipts", type=Path)
    args = parser.parse_args()
    if args.action == "collect":
        collect(args.platform, args.package, args.exports)
    else:
        keys = [verify(args.receipts / ("rehearsal-" + p), p) for p in ("windows","macos")]
        require(keys[0] != keys[1], "reused rehearsal key")
        print("Verified both isolated signed feeds, native inventories and offline export evidence.")
