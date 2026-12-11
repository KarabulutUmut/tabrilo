"""Verify the recipient source index against the staged caches and the pinned revisions."""
import hashlib
import json
import re
from pathlib import Path
import sys
import tarfile


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def verify_relink(receipt):
    codec = read(Path(__file__).resolve().parents[1] / "packaging/licenses/Magick-Native-sources.json")
    de265, = [item["revision"] for item in codec["delegateSources"] if item["name"] == "de265"]
    if (set(receipt) != {"nativeSource","replacementSource","sha256","replacementMarker","heicDecode"} or
            receipt["nativeSource"] != codec["commit"] or receipt["replacementSource"] != de265 or
            not re.fullmatch("[0-9A-Fa-f]{64}", receipt["sha256"]) or
            receipt["replacementMarker"] is not True or receipt["heicDecode"] is not True):
        raise ValueError("Unexpected codec replacement evidence")


def index():
    files = {}
    base = Path.cwd()
    cache = base / "artifacts/materials"
    terms = base / "packaging/licenses"

    def record(path, expected=None, revision=None):
        name = path.relative_to(base).as_posix()
        if path.resolve() != path or not path.is_file() or name in files:
            raise ValueError(f"Missing, redirected or repeated material {name}")
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        if expected and digest != expected.lower():
            raise ValueError(f"Changed input {name}")
        if revision:
            with tarfile.open(path, "r:gz") as archive:
                if archive.pax_headers.get("comment") != revision:
                    raise ValueError(f"Wrong source revision {name}")
        files[name] = dict(bytes=path.stat().st_size, sha256=digest)

    office = read(terms / "LibreOffice-sources.json")
    external = read(terms / "LibreOffice-external.json")
    if external["sourceCommit"] != office["sourceCommit"]:
        raise ValueError("Mismatched renderer sources")
    folder = cache / ("libreoffice-" + office["version"])
    for row in office["archives"] + external["archives"]:
        record(folder / row["url"].split("/")[-1], row["sha256"])
    mac = read(terms / "LibreOffice-macos-sources.json")
    folder = cache / mac["tag"]
    renderer = {r["path"]: r for r in read(folder / "source-delivery.json")}
    for item in mac["sources"]:
        name = item["path"]
        record(folder / f"{name}-{item['revision']}.tar.gz", renderer[name]["sha256"], item["revision"])
    codec = read(terms / "Magick-Native-sources.json")
    folder = cache / ("magick-" + codec["nativeVersion"])
    vendor = {r["file"]: r for r in read(folder / "source-delivery.json")}
    revs = {s["name"]: s["revision"] for s in codec["delegateSources"]}
    revs.update({"Magick.Native": codec["commit"], "ImageMagick": codec["imageMagickCommit"],
                 "Dependencies": codec["dependenciesCommit"]})
    for name, revision in revs.items():
        filename = f"{name}-{revision}.tar.gz"
        record(folder / filename, vendor[filename]["sha256"], revision)
    for item in codec["inputs"]:
        record(folder / item["name"], item["sha256"])
    native = read(base / "shared/macos-dependencies.json")["assets"]
    folder = cache / ("macos-native-" + native["qpdf"]["version"] + "-" + native["sparkle"]["version"])
    delivery = {r["file"]: r["sha256"] for r in read(folder / "source-delivery.json")}
    for filename in ("Sparkle-source.tar.gz", "libarchive-source.tar.xz", "webp-source.tar.gz", "qpdf-source.tar.gz"):
        record(folder / filename, delivery[filename])
    for name in ("libarchive-single-volume.patch", "sparkle-download-redirect.patch", "TabriloReleaseRedirect.h",
                 "build-downloader.sh", "build.sh", "restore-runtime.sh", "restore-archive.sh", "fetch-dependency.sh"):
        filename = "apps/macos/" + name
        record(base / filename, delivery[filename])
    record(base / "shared/macos-dependencies.json", delivery["shared/macos-dependencies.json"])
    for name in ("scripts/relink-magick.ps1", "apps/macos/install-media-tools.sh", "apps/macos/package.sh",
                 "scripts/restore-mac-native-materials.ps1", "LICENSE", "THIRD_PARTY_NOTICES.txt",
                 "packaging/materials.json", "tests/fixtures/libarchive-COPYING.txt"):
        record(base / name)
    import subprocess
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "packaging/licenses"])
    for filename in tracked.decode("utf-8").split("\0"):
        if filename:
            record(base / filename)
    return dict(purpose="source-staging-only", files=files)


def package_sources(dest, commit, version, relink):
    """Make two review-only source volumes. Never walk the owner's cache or include Git metadata."""
    import subprocess
    import zipfile
    from tempfile import TemporaryDirectory
    from shutil import copyfileobj

    def git(*args):
        return subprocess.check_output(["git", *args])

    def clean():
        if git("rev-parse", "HEAD").decode().strip() != commit or git("status", "--porcelain"):
            raise ValueError("A clean recorded revision is required")

    clean()
    result = read(relink)
    verify_relink(result)
    data = index()
    data.update(source=commit, version=version)
    files = data["files"]
    dest.mkdir(parents=True, exist_ok=False)
    with TemporaryDirectory(dir=dest) as tmp:
        project = Path(tmp) / "Tabrilo-source.zip"
        report = Path(tmp) / "codec-relink.json"
        report.write_bytes((json.dumps(result, sort_keys=True, indent=2)+"\n").encode())
        files[report.name] = dict(bytes=report.stat().st_size, sha256=hashlib.sha256(report.read_bytes()).hexdigest())
        git("archive", "--format=zip", "--output=" + str(project), commit)
        with project.open("rb") as stream:
            files[project.name] = dict(bytes=project.stat().st_size, sha256=hashlib.file_digest(stream,"sha256").hexdigest())
        for group in ("office", "native"):
            path = dest / f"Tabrilo-{version}-materials-{group}.zip"
            with zipfile.ZipFile(path, "x") as archive:
                def add(name, source):
                    info = zipfile.ZipInfo(name)
                    info.create_system = 3
                    info.external_attr = 0o100644 << 16
                    with archive.open(info, "w") as out:
                        if isinstance(source, bytes):
                            out.write(source)
                        else:
                            with source.open("rb") as stream:
                                copyfileobj(stream, out, length=1024*1024)

                add("source-index.json", (json.dumps(data, sort_keys=True, indent=2)+"\n").encode())
                add("REBUILD.txt", (INSTRUCTIONS + "\nRevision " + commit + "\n").encode())
                if group == "native":
                    add(project.name, project)
                    add(report.name, report)
                for name in sorted(files):
                    if name not in (project.name, report.name) and name.startswith("artifacts/materials/libreoffice-26.8.3.1/") == (group == "office"):
                        add(name, Path(name))
            if path.stat().st_size >= 2**31:
                raise ValueError("Source volume exceeds release asset limit")
            with zipfile.ZipFile(path) as archive:
                for name in archive.namelist():
                    with archive.open(name) as stream:
                        digest = hashlib.file_digest(stream, "sha256").hexdigest()
                    if name in files and digest != files[name]["sha256"]:
                        raise ValueError("Source volume drift " + name)
            print(path.name, path.stat().st_size, "bytes")
    clean()


INSTRUCTIONS = """Use both volumes together with the application notices and the matching Git revision.
Verify SHA256SUMS before use. Unpack each into a fresh directory. The two index files must agree.
Tabrilo-source.zip holds the tracked source and tests. Use README.md for the native tools.
Never modify an installed app. Build a separate development copy and keep signing identities private.

The office volume supplies the Windows LibreOffice release and upstream external archive cache.
For the Mac rebuild use the native volume's macfix1 core tree with dictionaries, helpcontent2
and translations at the revisions in LibreOffice-macos-sources.json. Use the upstream build
instructions and external tarball cache. Keep the renderer notices and sandbox boundaries.
Use replacement renderers only in a local source build with new reviewed hashes and identities.

For Windows see packaging/licenses/Magick-Native-sources.json and scripts/relink-magick.ps1.
The native volume contains matching sources, Configure, files.zip and the static link inputs.
In a development tree substitute your libde265 source in the script's de265 checkout,
build the Release x64 static target with the specified runtime, replace CORE_RL_de265_.lib,
then run the vendor build.cmd Release Q8 x64 noHdri noOpenMP. Retain the test marker for
the HEIC decode check. See codec-relink.json for the replacement test result. Load the rebuilt DLL only in a private development copy.
For Mac use restore-archive.sh with the libarchive patch, install-media-tools.sh with WebP
and qpdf, and build-downloader.sh with the Sparkle patch and redirect header. Build with
apps/macos/build.sh, re-sign your own development code and verify nested signatures.
See THIRD_PARTY_NOTICES.txt and each upstream license before redistribution."""

if __name__ == "__main__":
    version = read(Path("shared/contracts/release.json"))["version"]
    if len(sys.argv) != 4:
        sys.exit("Usage: index-materials.py OUTPUT REVISION CODEC_VERIFICATION_JSON")
    package_sources(Path(sys.argv[1]), sys.argv[2], version, Path(sys.argv[3]))
