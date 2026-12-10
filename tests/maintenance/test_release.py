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


    def test_approved_bytes_and_changed_package(self):
        import base64
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            materials={"windows-x64":{"office":["a"]},"macos-arm64":{"core":["b"]},
                       "components":{"a":{"status":"approved"},"b":{"status":"approved"}}}
            key=base64.b64encode(bytes(range(32))).decode()
            config={"windows":{"publicKey":key,"feed":"https://karabulutumut.github.io/tabrilo/updates/windows-x64.xml",
                "installerOrigin":"https://github.com","installerRedirectOrigin":"https://release-assets.githubusercontent.com"},
                "macos":{"publicKey":key,"publisherMode":"ad-hoc"}}
            files=[f"Tabrilo-{v}-win-x64-Setup.exe",f"Tabrilo-{v}-macos-arm64.zip","windows-x64.xml",
                   "windows-x64.xml.signature","macos-arm64.xml","release-notes.txt"]
            for name in files: (folder/name).write_bytes(("fixture "+name).encode())
            checks=["publisher","timestamp","feedSignature","installerSignature","installedUpgrade","offlineExports",
                    "nestedSignatures","vendorEngine","archiveSignature","zipRoundTrip"]
            for os,asset in zip(("windows","macos"),files[:2]):
                name=os+"-verification.json"
                (folder/name).write_text(json.dumps(dict(source=commit,version=v,assetSHA256=draft["digest"](folder/asset),
                      channel="stable",checks=dict.fromkeys(checks,True))))
                files.append(name)
            m=folder/"signed-candidate.json"
            m.write_text(json.dumps(dict(purpose="signed-draft",source=commit,version=v,sha256={n:draft["digest"](folder/n) for n in files})))
            check=lambda: draft["check"](folder,commit,draft["digest"](m),materials,v,config)
            self.assertEqual(check(),files[:2])
            (folder/files[0]).write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError,"changed candidate bytes"):check()


if __name__=="__main__":
    unittest.main()
