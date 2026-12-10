import copy
import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import unittest

root=Path(__file__).resolve().parents[2]
release=runpy.run_path(str(root/"scripts/release-candidate.py"))
draft=runpy.run_path(str(root/"scripts/validate-draft.py"))
commit="a"*40
v=release["CONTRACT"]["version"]


class ReleaseTests(unittest.TestCase):
    def test_native_candidate_and_drift(self):
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            receipts=[]
            for platform in ("windows","macos"):
                asset=folder/f"Tabrilo-{v}-{release['ASSETS'][platform]}"
                asset.write_bytes(platform.encode())
                digest=release["sha"](asset)
                doc=({"identity":dict(channel="local",os=platform,architecture="x64",flavor="office",minimumBuild=19041,
                      version=v,build="20261210-000000-12345678",sourceCommit=commit), "selfCheckExit":0,"sha256":digest,
                      "installer":str(asset),"installerBytes":asset.stat().st_size} if platform=="windows" else dict(
                      channel="review",platform=platform,architecture="arm64",edition="core",renderer="bundled",minimumOS="15.0",
                      version=v,build="17",source=commit,archive=asset.name,archiveBytes=asset.stat().st_size,sha256=digest))
                receipt=folder/"review.json"
                receipt.write_text(json.dumps(doc))
                normalized=release["inspect"](platform,receipt,commit)
                native=folder/(platform+".json")
                native.write_text(json.dumps(normalized))
                receipts.append(native)
                with self.assertRaises(ValueError): release["inspect"](platform,receipt,"b"*40)
                asset.write_bytes(b"x"*asset.stat().st_size)
                with self.assertRaisesRegex(ValueError,"digest"): release["inspect"](platform,receipt,commit)
            release["combine"](*receipts,commit,folder/"out")
            self.assertFalse(json.loads((folder/"out/candidate.json").read_text())["productionAuthorized"])
            with self.assertRaises(FileExistsError): release["combine"](*receipts,commit,folder/"out")

    def test_draft_requires_bound_approval_and_materials(self):
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            cfg={"windows":dict(feed=release["CONTRACT"]["windowsFeed"],installerOrigin="https://github.com",
                     installerRedirectOrigin="https://release-assets.githubusercontent.com",publicKey=None),"macos":dict(publicKey=None)}
            materials=json.loads((root/"packaging/materials.json").read_text())
            check=lambda approval: draft["check"](folder,commit,approval,materials,v,cfg)
            with self.assertRaisesRegex(ValueError,"authorization"): check("")
            manifest=folder/"signed-candidate.json"
            manifest.write_text(json.dumps(dict(purpose="signed-draft",source=commit,version=v)))
            with self.assertRaisesRegex(ValueError,"unapproved manifest"): check("0"*64)
            with self.assertRaisesRegex(ValueError,"materials"): check(release["sha"](manifest))
            manifest.write_text(json.dumps(dict(purpose="unsigned-rehearsal",source=commit,version=v)))
            with self.assertRaisesRegex(ValueError,"purpose"): check(release["sha"](manifest))


if __name__=="__main__":
    unittest.main()
