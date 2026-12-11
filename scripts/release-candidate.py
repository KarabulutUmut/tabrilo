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
    write(dest/"release-preview.txt", release_page(rows, commit, preview=True))


def release_page(rows, commit, *, preview):
    version = CONTRACT["version"]
    windows, mac = rows
    def link(name):
        label = f"`{name}`"
        url = f"https://github.com/{CONTRACT['repository']}/releases/download/v{version}/{name}"
        return label if preview else f"[{label}]({url})"

    title = f"# Tabrilo {version}"
    if preview:
        title += " · Unpublished rehearsal"
    status = ("> Review only. No live downloads or updates. Setup is unsigned and the Mac app is ad hoc. "
              "Temporary updater signatures apply only to isolated tests.\n\n" if preview else "")
    return f"""{title}

{status}Drag a file in Explorer or Finder. Tap **Shift** to convert, **Control** for tools or **Alt / Option** for actions.
Release the key, then drop on a slice. Drop in the center, in a gap or outside the wheel to cancel. You can move back before you let go.

Work offline with images, PDFs, QR codes and archives. Both downloads include Word and PowerPoint conversion to PDF, PNG and JPG.
This build also improves cleanup after interrupted Windows update downloads and keeps one verified previous installation.

## Choose your download

| System | File | Size |
| --- | --- | ---: |
| Windows 10 build 19041 or newer · x64 | {link(windows['asset'])} | {windows['bytes']:,} bytes |
| macOS 15 or newer · Apple Silicon | {link(mac['asset'])} | {mac['bytes']:,} bytes |

## First launch

Start with a manual install. Compare SHA-256 with {link('SHA256SUMS')} from a trusted copy before opening either file.
On Windows, quit Tabrilo, run Setup as your user and open it from Start. On Mac, expand the ZIP and move Tabrilo.app
to ~/Applications. Grant Accessibility for global Finder gestures. The ad-hoc app is unnotarized. If macOS blocks launch,
verify provenance before considering Apple's per-app exception. Never override a malware or damage warning.

Conversions create new files beside the originals by default. Only choose Move when you intend to change a file's location.
For recovery, quit first. Use the retained Windows executable temporarily or restore your previous verified Mac app.
Keep your profile backup. Review builds have no production feed.

## Verify the files

- Windows build `{windows['build']}` · SHA-256 `{windows['sha256']}`
- Mac build `{mac['build']}` · SHA-256 `{mac['sha256']}`
- Source revision `{commit}`

## Matching sources and notices

Keep both source volumes with this release. {link(f'Tabrilo-{version}-materials-office.zip')} contains the Windows renderer sources and build inputs.
{link(f'Tabrilo-{version}-materials-native.zip')} contains the Mac renderer sources, native libraries, patches, codec link inputs and Tabrilo source.
See `REBUILD.txt`, `source-index.json` and the licenses shipped with each app. The source volumes are for rebuilding only.
"""


def delivery(windows, macos, sources, output, commit, *, preview):
    """Prepare notes and material bindings after native signing, or explicitly for a local preview."""
    version = CONTRACT["version"]
    names = [f"Tabrilo-{version}-materials-{part}.zip" for part in ("office", "native")]
    import runpy
    runpy.run_path(str(ROOT / "scripts/validate-draft.py"))["validate_sources"](sources, commit, version)
    files = {name: sha(sources / name) for name in names}
    rows = []
    for platform, path in zip(KEYS, (windows, macos)):
        if preview:
            row = verify_test_receipt(platform, path)
        else:
            report = json.loads((path / (platform + "-verification.json")).read_text(encoding="utf-8-sig"))
            asset = path / f"Tabrilo-{version}-{ASSETS[platform]}"
            require(report["purpose"] == "signed-draft" and report["assetSHA256"] == sha(asset),
                    "wrong signed input")
            row = dict(platform=report["platform"], source=report["source"], version=report["version"],
                       asset=asset.name, bytes=asset.stat().st_size, build=report["build"], sha256=report["assetSHA256"])
        require((row["source"], row["version"], row["platform"]) == (commit, version, platform), "mixed release inputs")
        files[row["asset"]] = row["sha256"]
        rows.append(row)
    materials = json.loads((ROOT / "packaging/materials.json").read_text())
    components = {k: {"volumes": names if k == "libreoffice" else names[1:],
                      "instructions": "See REBUILD.txt and the shipped notices for " + k + "."}
                  for k in sorted(set(materials["windows-x64"]["office"] + materials["macos-arm64"]["core"]))}
    output.mkdir(parents=True, exist_ok=False)
    write(output / ("release-preview.txt" if preview else "release-notes.txt"), release_page(rows, commit, preview=preview))
    write(output / "materials-delivery.json", json.dumps(dict(source=commit, version=version, sha256=files,
          purpose="unsigned-rehearsal" if preview else "signed-draft", components=components), sort_keys=True, indent=2)+"\n")
    write(output / "SHA256SUMS", "".join(f"{files[name]}  {name}\n" for name in [r["asset"] for r in rows] + names))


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
    materials=sub.add_parser("delivery")
    for field in ("windows", "macos", "sources", "output"):
        materials.add_argument(field,type=Path)
    materials.add_argument("commit")
    materials.add_argument("--preview",action="store_true")
    a=parser.parse_args()
    if a.action=="inspect":
        write(a.output,json.dumps(inspect(a.platform,a.receipt,a.commit),indent=2)+"\n")
    elif a.action=="verify":
        verify_test_receipt(a.platform,a.receipt)
    elif a.action=="delivery":
        delivery(a.windows,a.macos,a.sources,a.output,a.commit,preview=a.preview)
    else:
        combine(a.windows,a.mac,a.commit,a.output)
