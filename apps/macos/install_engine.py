import os
from pathlib import Path
import plistlib
import shutil
import json
import uuid
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from promote_review import CORE, ROOT, bundle_info, extract, installation_lock, owned, receipt, require, verify_installed

version = "26.8.3.1"
package = Path(sys.argv[1]).absolute()
raw = receipt(package)
require(raw["edition"] == "office", "Expected an offline Office fixture")
binary = owned(Path.home() / "Applications/Tabrilo.app/Contents/MacOS/Tabrilo")
folder = Path.home() / "Library/Application Scripts" / (CORE + ".office-worker")
folder.mkdir(exist_ok=True, mode=0o700)
owned(folder)
dest = folder / version
with installation_lock(), tempfile.TemporaryDirectory(dir=folder, prefix=".setup-") as scratch:
    work = Path(scratch)
    verify_installed(binary.parents[2], work)
    require(bundle_info(binary.parents[2]).get("TabriloSupportsEngineSelectionCLI") is True,
            "Promote the single-app review before installing its optional component")
    # Reuse a healthy installation only after verifying its provenance and materials.
    if os.path.lexists(dest):
        owned(dest)
        previous = json.loads(owned(dest / "package-receipt.json").read_bytes())
        require(previous.get("edition") == "office" and previous.get("platform") == "macos", "Unmanaged component directory")
        notices = ("LibreOffice-sources.json", "LibreOffice-external.json", "THIRD_PARTY_NOTICES.txt")
        if all((dest / "licenses" / name).is_file() for name in notices):
            selected = subprocess.run([binary, "--select-office-engine", dest / "LibreOffice.app"])
            if selected.returncode == 0:
                print(dest / "LibreOffice.app")
                sys.exit(0)
    bundle = extract(package, work)
    incoming = work / "component"
    incoming.mkdir()
    engine = bundle / "Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.app"
    subprocess.run(["/usr/bin/ditto", "--rsrc", "--extattr", owned(engine), incoming / "LibreOffice.app"], check=True)
    subprocess.run(["/usr/bin/ditto", bundle / "Contents/Resources/licenses", incoming / "licenses"], check=True)
    shutil.copyfile(package / "review.json", incoming / "package-receipt.json")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "-R",
                    '=anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7"',
                    incoming / "LibreOffice.app"], check=True)
    require(plistlib.loads((incoming / "LibreOffice.app/Contents/Info.plist").read_bytes())["CFBundleVersion"] == version,
            "Incompatible engine")
    if os.path.lexists(dest):
        # Preserve the damaged managed component for recovery.
        recovery = folder / (".repair-" + str(uuid.uuid4()))
        incoming.rename(recovery)
        subprocess.run(["/usr/bin/xcrun", "swift", ROOT / "apps/macos/SwapReview.swift", recovery, dest], check=True)
        print(f"Previous component preserved at {recovery}")
    else:
        incoming.rename(dest)
    engine = owned(dest / "LibreOffice.app")
    subprocess.run([binary, "--select-office-engine", engine], check=True)
    print(engine)
