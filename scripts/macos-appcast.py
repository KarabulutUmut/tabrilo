"""Write the unsigned Sparkle XML around a natively signed ZIP. The feed itself must still be signed."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)


def render(review, signature, commit, prior, *, rehearsal):
    contract = json.loads((ROOT / "shared/contracts/release.json").read_text())
    version = contract["version"]
    record = json.loads(review.read_text())
    name = f"Tabrilo-{version}-macos-arm64.zip"
    asset = review.parent / name
    expected = dict(platform="macos", architecture="arm64", minimumOS="15.0", version=version,
                    channel="review" if rehearsal else "stable", edition="core", renderer="bundled",
                    source=commit, archive=name, publisherMode="ad-hoc")
    if (not all(record.get(k) == v for k,v in expected.items()) or not re.fullmatch("[a-f0-9]{40}",commit)
            or not str(record["build"]).isdecimal() or not int(record["build"]) > prior > 0
            or asset.is_symlink() or asset.stat().st_size != record["archiveBytes"]
            or len(base64.b64decode(signature,validate=True)) != 64):
        raise ValueError("Unexpected Mac identity, build or signature")
    with asset.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
        if digest.hexdigest() != record["sha256"]:
            raise ValueError("Changed native archive")
    rss = ET.Element("rss", version="2.0")
    item = ET.SubElement(ET.SubElement(rss,"channel"),"item")
    channel = "rehearsal-core-arm64" if rehearsal else "stable-core-arm64"
    for key, value in (("channel", channel), ("version", str(record["build"])),
                       ("shortVersionString",version), ("minimumSystemVersion","15.0")):
        ET.SubElement(item, f"{{{NS}}}"+key).text = value
    origin = "https://release.invalid" if rehearsal else f"https://github.com/{contract['repository']}/releases/download"
    ET.SubElement(item,"enclosure", {"url":f"{origin}/v{version}/{name}", "length":str(record["archiveBytes"]),
                                     f"{{{NS}}}edSignature":signature, "type":"application/zip"})
    return ET.tostring(rss) + b"\n"


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("review", type=Path)
    p.add_argument("signature", type=Path)
    p.add_argument("commit")
    p.add_argument("previous_build",type=int)
    p.add_argument("output", type=Path)
    p.add_argument("--rehearsal", action="store_true")
    args = p.parse_args()
    data = render(args.review,args.signature.read_text("ascii").strip(),args.commit,args.previous_build,
                  rehearsal=args.rehearsal)
    with args.output.open("xb") as out:
        out.write(data)
