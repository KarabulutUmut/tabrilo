"""Seal and validate the exact independently signed native outputs. Never sign or publish."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import zipfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SP = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
MAC_BLOCK = re.compile(rb"<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n?\Z")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open("rb") as stream:
        value = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
        return value.hexdigest()


def volumes(version):
    return [f"Tabrilo-{version}-materials-{group}.zip" for group in ("office","native")]


def checksums(folder, assets):
    return "".join(f"{digest(folder / name)}  {name}\n" for name in assets).encode("ascii")


def validate_material_index(index, relink):
    """Check release source coverage independently of the archive's own index."""
    import runpy
    runpy.run_path(str(ROOT/"scripts/index-materials.py"))["verify_relink"](relink)
    def read(name):
        return json.loads((ROOT / "packaging/licenses" / name).read_text())
    def match(name, expected=None):
        row = index["files"][name]
        require(row["bytes"] > 0 and (not expected or row["sha256"] == expected.lower()), "wrong source " + name)
    office = read("LibreOffice-sources.json")
    external = read("LibreOffice-external.json")
    for item in office["archives"] + external["archives"]:
        match("artifacts/materials/libreoffice-" + office["version"] + "/" + item["url"].split("/")[-1], item["sha256"])
    mac = read("LibreOffice-macos-sources.json")
    for item in mac["sources"]:
        match(f"artifacts/materials/{mac['tag']}/{item['path']}-{item['revision']}.tar.gz")
    codec = read("Magick-Native-sources.json")
    base = "artifacts/materials/magick-" + codec["nativeVersion"] + "/"
    for item in codec["inputs"]:
        match(base + item["name"], item["sha256"])
    for item in codec["delegateSources"]:
        match(base + f"{item['name']}-{item['revision']}.tar.gz")
    for name,key in (("Magick.Native","commit"), ("ImageMagick","imageMagickCommit"), ("Dependencies","dependenciesCommit")):
        match(base + f"{name}-{codec[key]}.tar.gz")
    deps = json.loads((ROOT / "shared/macos-dependencies.json").read_text())["assets"]
    base = f"artifacts/materials/macos-native-{deps['qpdf']['version']}-{deps['sparkle']['version']}/"
    webp, = [r for r in external["archives"] if r["name"] == "LIBWEBP"]
    match(base + "Sparkle-source.tar.gz", deps["sparkle"]["sourceSHA256"])
    match(base + "libarchive-source.tar.xz", deps["archive"]["sha256"])
    match(base + "webp-source.tar.gz", webp["sha256"])
    match(base + "qpdf-source.tar.gz", "c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563")
    for name in ("THIRD_PARTY_NOTICES.txt","LICENSE","scripts/relink-magick.ps1","packaging/materials.json",
                 "apps/macos/libarchive-single-volume.patch","apps/macos/sparkle-download-redirect.patch",
                 "apps/macos/TabriloReleaseRedirect.h","apps/macos/build-downloader.sh","apps/macos/package.sh"):
        match(name, digest(ROOT/name))


def validate_sources(folder, commit, version, *, rehearsal=False):
    """Check both bounded source volumes without extracting or running any archive member."""
    index = None
    seen = set()
    for i, name in enumerate(volumes(version)):
        path = folder / name
        require(path.stat().st_size < 2**31, "oversized source volume")
        with zipfile.ZipFile(path) as archive:
            members = archive.infolist()
            require(len(members) <= 1024 and all(e.compress_type == zipfile.ZIP_STORED for e in members)
                    and len({e.filename for e in members}) == len(members), "unexpected source archive structure")
            require(archive.getinfo("source-index.json").file_size <= 1024*1024 and
                    0 < archive.getinfo("REBUILD.txt").file_size <= 65536, "missing source instructions")
            current = json.loads(archive.read("source-index.json"))
            require(current["source"] == commit and current["version"] == version and
                    (index is None or index == current), "source index drift")
            index = current
            if i == 1 and not rehearsal:
                require(archive.getinfo("codec-relink.json").file_size <= 4096, "oversized relink record")
                validate_material_index(index, json.loads(archive.read("codec-relink.json")))
                with archive.open("Tabrilo-source.zip") as stream, zipfile.ZipFile(stream) as project:
                    require(project.comment == commit.encode("ascii") and "LICENSE" in project.namelist(),
                            "wrong project archive revision")
            for entry in members:
                key = entry.filename
                if key in ("REBUILD.txt","source-index.json"):
                    continue
                require(re.fullmatch(r"[a-zA-Z0-9._+/ -]+",key) and
                        not any(p in ("",".","..") for p in key.split("/")) and key not in seen,
                        "unexpected source path")
                require((i == 0) == key.startswith("artifacts/materials/libreoffice-26.8.3.1/"),
                        "unexpected source volume")
                seen.add(key)
                with archive.open(entry) as stream:
                    require(index["files"].get(key) == dict(bytes=entry.file_size,
                            sha256=hashlib.file_digest(stream, "sha256").hexdigest()), "changed source entry")
    require(set(index["files"]) == seen and "Tabrilo-source.zip" in seen and "THIRD_PARTY_NOTICES.txt" in seen and
            "scripts/relink-magick.ps1" in seen and "apps/macos/sparkle-download-redirect.patch" in seen and
            any(k.startswith("artifacts/materials/libreoffice-26.8.3.1/") for k in seen),
            "incomplete indexed sources")


def validate_delivery(folder, assets, commit, version, materials, purpose):
    delivery = json.loads((folder / "materials-delivery.json").read_text(encoding="utf-8-sig"))
    expected = set(materials["windows-x64"]["office"] + materials["macos-arm64"]["core"])
    sources = volumes(version)
    require(delivery["purpose"] == purpose and delivery["source"] == commit and delivery["version"] == version and
            set(delivery["components"]) == expected and
            delivery["sha256"] == {name: digest(folder / name) for name in assets + sources},
            "wrong material delivery scope")
    validate_sources(folder, commit, version, rehearsal=purpose == "isolated-signed-rehearsal")
    for group, entry in delivery["components"].items():
        require(entry["volumes"] and set(entry["volumes"]) <= set(sources) and
                (group != "libreoffice" or set(entry["volumes"]) == set(sources)) and
                entry["instructions"].strip(), "missing material access or replacement instructions")
    notes = (folder / "release-notes.txt").read_text(encoding="utf-8-sig")
    require(version in notes and commit in notes and "SHA256SUMS" in notes and
            all(name in notes for name in assets + sources) and
            (folder / "SHA256SUMS").read_bytes() == checksums(folder, assets + sources), "incorrect release notes or checksums")


def inventory(version):
    assets = [f"Tabrilo-{version}-win-x64-Setup.exe", f"Tabrilo-{version}-macos-arm64.zip"]
    return assets + ["windows-x64.xml", "windows-x64.xml.signature", "macos-arm64.xml", "release-notes.txt",
                     "windows-verification.json", "macos-verification.json"] + [
                         f"{platform}-{kind}.json" for platform in ("windows","macos") for kind in ("upgrade","exports")] + ["SHA256SUMS", "materials-delivery.json"] + volumes(version)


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
    require(rehearsal or (config["windows"].get("channel") == "stable" and config["windows"]["platform"] == "windows-x64" and
            config["windows"]["feed"] == contract["windowsFeed"] and
            config["windows"]["installerOrigin"] == "https://github.com" and
            config["windows"]["installerRedirectOrigin"] == "https://release-assets.githubusercontent.com"), "unconfigured Windows origin")
    names = inventory(version)
    require(set(m["sha256"]) == set(names) and {p.name for p in folder.iterdir()} == set(names + [manifest.name]),
            "incorrect candidate inventory")
    for name in names:
        path = folder / name
        require(not path.is_symlink() and path.is_file() and path.stat().st_size and digest(path) == m["sha256"][name],
                "changed candidate bytes: " + name)
    validate_delivery(folder, names[:2], commit, version, materials, purpose)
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
                require(run["fromBuild"] == report["previousBuild"] and bool(run["fromBuild"]), "predecessor mismatch")
                require(run["fromBuild"] != report["build"] and run["relaunchedBuild"] == report["build"] and
                        run["beforeProfileSHA256"] == run["afterProfileSHA256"] and
                        re.fullmatch("[a-f0-9]{64}",run["beforeProfileSHA256"]), "missing installed upgrade evidence")
                if win:
                    require(re.fullmatch(r"\d{8}-\d{6}-[a-f0-9]{8}",run["fromBuild"]) and
                            tuple(map(int,run["fromVersion"].split("."))) < tuple(map(int,version.split("."))) and
                            re.fullmatch(r"\d+\.\d+\.\d+", run["fromVersion"]), "invalid Windows predecessor")
            else:
                for ext in ("docx","pptx"):
                    pages = run[ext]["decodedPageSHA256"]
                    require(run[ext]["sourceBefore"] == run[ext]["sourceAfter"] and
                            re.fullmatch("[a-f0-9]{64}",run[ext]["sourceBefore"]) and
                            len(pages) == 2 and pages[0] != pages[1] and
                            all(re.fullmatch("[a-f0-9]{64}",h) for h in pages), "incomplete offline export evidence")
    return names[:2] + volumes(version) + ["SHA256SUMS"]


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
