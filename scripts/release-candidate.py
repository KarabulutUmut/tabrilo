"""Build unsigned local feed previews from independently inspected native packages."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
CONTRACT = json.loads((ROOT / "shared/contracts/release.json").read_text())
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
KEYS = {"windows": "windows-x64", "macos": "macos-arm64"}
ASSETS = {"windows": "win-x64-Setup.exe", "macos": "macos-arm64.zip"}


def require(value, message):
    if not value:
        raise ValueError(message)


def write(path, value):
    with path.open("x", encoding="utf-8", newline="\n") as out:
        out.write(value)


def sha(path):
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024*1024), b""):
            digest.update(block)
        return digest.hexdigest()


def inspect(platform, receipt, commit):
    data = json.loads(receipt.read_text(encoding="utf-8-sig"))
    ver = CONTRACT["version"]
    name = f"Tabrilo-{ver}-{ASSETS[platform]}"
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and re.fullmatch(r"(0|[1-9]\d*)(\.(0|[1-9]\d*)){2}", ver), "invalid source or version")
    asset = receipt.parent / name
    if platform == "windows":
        identity = data["identity"]
        require((identity["os"], identity["architecture"], identity["flavor"], identity["channel"], identity["minimumBuild"]) ==
                ("windows", "x64", "office", "local", 19041), "wrong Windows identity")
        require(data["selfCheckExit"] == 0 and Path(data["installer"]).name == name, "wrong inspected Setup")
        source, version, build, size = identity["sourceCommit"], identity["version"], identity["build"], data["installerBytes"]
        require(re.fullmatch(r"\d{8}-\d{6}-[a-f0-9]{8}", build), "invalid Windows build")
    else:
        require((data["platform"], data["architecture"], data["edition"], data["renderer"], data["channel"], data["minimumOS"]) ==
                ("macos", "arm64", "core", "bundled", "review", "15.0"), "wrong Mac identity")
        require(data["archive"] == name, "wrong inspected archive")
        require(data.get("publisherMode") == "ad-hoc" and re.fullmatch("[a-f0-9]{40}", data.get("cdhash","")),
                "unsupported recorded Mac signature")
        source, version, build, size = data["source"], data["version"], data["build"], data["archiveBytes"]
        require(str(build).isdigit() and int(build) > 0, "invalid Sparkle build")
    require((source, version) == (commit, ver), "cross-platform source or version drift")
    require(not asset.is_symlink() and asset.is_file() and asset.stat().st_size == size and size > 0, "wrong asset size")
    digest = sha(asset)
    require(digest == data["sha256"].lower(), "asset digest mismatch")
    return dict(platform=platform, asset=name, version=version, source=source, build=build, bytes=size, sha256=digest)


def verify_test_receipt(platform, path):
    row = json.loads(path.read_text(encoding="utf-8-sig"))
    receipt = path.with_name("signature-test.json")
    require(receipt.is_file() and not receipt.is_symlink(), "missing native signature receipt")
    test = json.loads(receipt.read_text(encoding="utf-8-sig"))
    windows = platform == "windows"
    identity = test["identity"] if windows else test
    require(row["platform"] == platform == identity["os" if windows else "platform"] and
            test["purpose"] == "native-signature-rehearsal" and
            test["channel"] == ("isolated-test" if windows else "rehearsal-core-arm64") and
            identity["architecture"] == ("x64" if windows else "arm64") and
            identity["sourceCommit" if windows else "source"] == row["source"] and
            identity["version"] == row["version"] and identity["build"] == row["build"] and
            test["url"] == f"https://release.invalid/v{row['version']}/{row['asset']}" and
            test["assetSHA256"].lower() == row["sha256"] and
            re.fullmatch("[0-9a-fA-F]{64}", test["feedSHA256"]) and
            test["publicKey"] and test["installerSignature" if windows else "archiveSignature"] and
            (not windows or test["feedSignature"]), "native signature receipt mismatch")
    return row


def combine(win, mac, commit, dest):
    rows = [verify_test_receipt(p, path) for p, path in zip(KEYS, (win, mac))]
    ver = CONTRACT["version"]
    require(re.fullmatch("[a-f0-9]{40}", commit), "invalid commit")
    for p,r in zip(KEYS, rows):
        require((r["source"],r["platform"],r["version"],r["asset"]) == (commit,p,ver,f"Tabrilo-{ver}-{ASSETS[p]}") and
                isinstance(r["bytes"],int) and r["bytes"] > 0 and re.fullmatch("[a-f0-9]{64}",r["sha256"]), "native receipts disagree")
    dest.mkdir(parents=True, exist_ok=False)
    write(dest/"candidate.json", json.dumps(dict(purpose="unsigned-rehearsal", source=commit, tag="v"+ver,
          version=ver, productionAuthorized=False, assets=rows), indent=2)+"\n")
    write(dest/"SHA256SUMS", "".join(f"{r['sha256']}  {r['asset']}\n" for r in rows))
    for r in rows:
        windows = r["platform"] == "windows"
        root = ET.Element("rss",version="2.0")
        item = ET.SubElement(ET.SubElement(root,"channel"),"item")
        for field,value in [("channel","stable" if windows else "stable-core-arm64"),("minimumSystemVersion","10.0.19041" if windows else "15.0")]:
            ET.SubElement(item,f"{{{NS}}}"+field).text = value
        url = f"https://github.com/{CONTRACT['repository']}/releases/download/v{ver}/{r['asset']}"
        attrs = {"url":url,"length":str(r["bytes"]),"type":"application/octet-stream" if windows else "application/zip"}
        if windows:
            attrs.update({"flavor":"office","sha256":r["sha256"],f"{{{NS}}}version":ver,f"{{{NS}}}os":"windows-x64"})
        else:
            ET.SubElement(item,f"{{{NS}}}version").text=str(r["build"])
            ET.SubElement(item,f"{{{NS}}}shortVersionString").text=ver
        ET.SubElement(item,"enclosure",attrs)
        ET.indent(root)
        write(dest/(KEYS[r["platform"]]+".preview.xml"),ET.tostring(root, encoding="unicode")+"\n")
    write(dest/"release-preview.txt", f"Tabrilo {ver} — unpublished review\n\n"
          f"Windows 10 build 19041+ x64: {rows[0]['asset']} ({rows[0]['bytes']:,} bytes). Run Setup as your user. Open Tabrilo from Start.\n"
          f"macOS 15+ Apple Silicon: {rows[1]['asset']} ({rows[1]['bytes']:,} bytes). Expand the ZIP and move Tabrilo.app to ~/Applications.\n"
          "Word and PowerPoint conversion is included and works offline. Quit Tabrilo before switching builds. "
          "Keep the inspected predecessor and back up your profile before recovery.\n"
          "Initial production setup will be manual. Review builds do not follow a production feed. "
          "Publisher identity and first-launch guidance require owner approval. Do not disable system security.\n")


if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    sub=parser.add_subparsers(dest="action",required=True)
    native=sub.add_parser("inspect")
    native.add_argument("platform",choices=KEYS)
    native.add_argument("receipt",type=Path)
    native.add_argument("commit")
    native.add_argument("output",type=Path)
    verify=sub.add_parser("verify")
    verify.add_argument("platform",choices=KEYS)
    verify.add_argument("receipt",type=Path)
    join=sub.add_parser("join")
    join.add_argument("windows",type=Path)
    join.add_argument("mac",type=Path)
    join.add_argument("commit")
    join.add_argument("output",type=Path)
    a=parser.parse_args()
    if a.action=="inspect":
        write(a.output,json.dumps(inspect(a.platform,a.receipt,a.commit),indent=2)+"\n")
    elif a.action=="verify":
        verify_test_receipt(a.platform,a.receipt)
    else:
        combine(a.windows,a.mac,a.commit,a.output)
