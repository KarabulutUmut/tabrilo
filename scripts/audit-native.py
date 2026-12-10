"""Compare checked-in pins with upstream release metadata. Never change a pin."""
import json
import os
from pathlib import Path
import re
import sys
import time
import urllib.error
import urllib.request
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
API = "https://api.github.com/repos/"
RELEASE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")


class HttpsRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme != "https" or req.full_url.startswith(API):
            raise ValueError("unexpected redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url, opener=None, pause=time.sleep):
    request = urllib.request.Request(url, headers={"User-Agent": "Tabrilo-dependency-audit"})
    if url.startswith(API) and os.environ.get("GITHUB_TOKEN"):
        request.add_unredirected_header("Authorization", "Bearer " + os.environ["GITHUB_TOKEN"])
    open_url = opener or urllib.request.build_opener(HttpsRedirect()).open
    for attempt in range(3):
        try:
            with open_url(request, timeout=20) as response:
                body = response.read(8_000_001)
                if len(body) > 8_000_000:
                    raise ValueError("oversized release metadata")
                return body.decode("utf-8")
        except urllib.error.HTTPError as error:
            limited = error.code == 429 or (error.code == 403 and
                (error.headers.get("X-RateLimit-Remaining") == "0" or "Retry-After" in error.headers))
            retry = error.headers.get("Retry-After", "")
            delay = int(retry) if retry.isdecimal() else 2 ** attempt
            if attempt == 2 or delay > 10 or not (limited or error.code in (408, 500, 502, 503, 504)):
                raise ValueError(f"HTTP {error.code}" + (" (rate limit)" if limited else "")) from None
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise ValueError("network timeout or connection failure") from None
            delay = 2 ** attempt
        pause(delay)


def newest(versions):
    return max(versions, key=lambda version: tuple(map(int, version.split("."))))


def main(read=fetch):
    mac = json.loads((ROOT / "shared/macos-dependencies.json").read_text())["assets"]
    win = json.loads((ROOT / "shared/dependencies.json").read_text())["assets"]
    rows = []

    def compare(name, pin, url, parse):
        try:
            version = parse(read(url))
            if not RELEASE.fullmatch(version):
                raise ValueError("unknown release identifier")
            status = "current" if pin == version else "review upstream change"
        except (KeyError, ValueError, TypeError, IndexError) as error:
            version = None
            status = str(error) if str(error).startswith("HTTP ") else "unavailable or invalid metadata"
        rows.append(dict(component=name, pinned=pin, upstream=version, status=status, endpoint=url))

    for label, pin, repo in [("sparkle", mac["sparkle"], "sparkle-project/Sparkle"),
                            ("archive", mac["archive"], "libarchive/libarchive"),
                            ("macos-qpdf", mac["qpdf"], "qpdf/qpdf"), ("windows-qpdf", win["qpdf"], "qpdf/qpdf")]:
        compare(label, pin["version"], API + repo + "/releases/latest",
                lambda data: json.loads(data)["tag_name"].removeprefix("v"))
    compare("webp", mac["webp"]["version"], "https://chromium.googlesource.com/webm/libwebp/+refs/tags?format=JSON",
            lambda data: newest(v[1:] for v in json.loads(data.split("\n", 1)[1]) if v.startswith("v") and RELEASE.fullmatch(v[1:])))
    for label, pin in [("windows-office", win["office"]), ("macos-office", mac["office"])]:
        # Mac has a separate rebuild revision. Compare its public release series, then its actual bytes below.
        compare(label, ".".join(pin["version"].split(".")[:3]), "https://download.documentfoundation.org/libreoffice/stable/",
                lambda data: newest(re.findall(r'href="([0-9]+\.[0-9]+\.[0-9]+)/"', data)))
        import xml.etree.ElementTree as ET
        url = pin["url"] + ".meta4"
        try:
            doc = ET.fromstring(read(url))
            entry, = [f for f in doc.findall("{*}file") if f.get("name") == pin["url"].rsplit("/", 1)[1]]
            upstream, = [h.text.lower() for h in entry.findall("{*}hash") if h.get("type") == "sha-256"]
            status = "current" if upstream == pin["sha256"].lower() else "review upstream change"
        except (ValueError, KeyError, AttributeError, ET.ParseError) as error:
            upstream, status = None, str(error) if str(error).startswith("HTTP ") else "unavailable or invalid metadata"
        rows.append(dict(component=label+"-bytes", pinned=pin["sha256"], upstream=upstream, status=status, endpoint=url))
    dotnet = "https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json"
    for name in ("sdk", "runtime"):
        compare("windows-" + name, win["sdk"]["version" if name == "sdk" else "runtime"], dotnet,
                lambda data: json.loads(data)["latest-" + name])
    print(json.dumps(rows, indent=2))
    return int(any(row["status"] != "current" for row in rows))


if __name__ == "__main__":
    sys.exit(main())
