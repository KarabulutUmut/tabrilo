"""After publication only, check anonymous public assets without installing, sending credentials or following arbitrary redirects."""
import argparse
from contextlib import contextmanager
import hashlib
from http.client import HTTPSConnection
import json
from pathlib import Path
import re
import runpy
import tempfile

ROOT = Path(__file__).resolve().parents[1]
validator = runpy.run_path(str(ROOT / "scripts/validate-draft.py"))
require = validator["require"]
ORIGIN = "https://github.com/KarabulutUmut/tabrilo/releases/download/"
CDN = re.compile(r"https://release-assets\.githubusercontent\.com/github-production-release-asset/1459015439/[A-Za-z0-9-]+(?:\?[!-~]+)?\Z")


@contextmanager
def request(url):
    host, path = url.removeprefix("https://").split("/", 1)
    connection = HTTPSConnection(host, timeout=60)
    try:
        connection.request("GET", "/" + path, headers={"User-Agent":"Tabrilo-Public-Verification"})
        yield connection.getresponse()
    finally:
        connection.close()


def receive(url, destination, length, expected, fetch=request):
    require(url.startswith(ORIGIN) and 0 < length < 2**31, "invalid asset")
    with fetch(url) as first:
        target = first.getheader("Location") or ""
        require(first.status == 302 and "#" not in target and CDN.fullmatch(target), "unexpected download redirect")
    with fetch(target) as response:
        require(response.status == 200 and response.getheader("Content-Length") == str(length) and
                response.getheader("Content-Encoding") in (None, "identity"), "wrong status, encoding or length")
        h = hashlib.sha256()
        with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
            path = Path(temp)/"download"
            with path.open("xb") as f:
                while block := response.read(1024*1024):
                    require(f.tell() + len(block) <= length, "oversized download")
                    f.write(block)
                    h.update(block)
                require(f.tell() == length and h.hexdigest() == expected, "wrong received bytes")
            require(not destination.exists() and not destination.is_symlink(), "destination occupied")
            destination.hardlink_to(path)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("approved", type=Path)
    p.add_argument("commit")
    p.add_argument("approved_digest")
    p.add_argument("destination",type=Path)
    a = p.parse_args()
    version = json.loads((ROOT / "shared/contracts/release.json").read_text())["version"]
    names = validator["check"](a.approved, a.commit, a.approved_digest,
                               json.loads((ROOT/"packaging/materials.json").read_text()), version,
                               {k:json.loads((ROOT/f"shared/contracts/{k}-update.json").read_text())
                                for k in ("macos","windows")})
    manifest = json.loads((a.approved/"signed-candidate.json").read_text())
    a.destination.mkdir(parents=True, exist_ok=False)
    for name in names:
        try:
            receive(ORIGIN + f"v{version}/{name}", a.destination/name, (a.approved/name).stat().st_size,
                    manifest["sha256"][name])
        except Exception:
            raise SystemExit("Anonymous verification failed for " + name) from None
        print(name, manifest["sha256"][name])
