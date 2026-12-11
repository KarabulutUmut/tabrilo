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
                      version=v,build="17",source=commit,archive=asset.name,archiveBytes=asset.stat().st_size,sha256=digest,
                      publisherMode="ad-hoc",cdhash="a"*40))
                receipt=folder/"review.json"
                receipt.write_text(json.dumps(doc))
                normalized=release["inspect"](platform,receipt,commit)
                native=folder/platform/(platform+".json")
                native.parent.mkdir()
                native.write_text(json.dumps(normalized))
                verify=release["verify_test_receipt"]
                with self.assertRaisesRegex(ValueError,"missing"): verify(platform,native)
                windows=platform=="windows"
                signature=dict(purpose="native-signature-rehearsal",publicKey="fixture",feedSHA256="a"*64,
                               channel="isolated-test" if windows else "rehearsal-core-arm64",
                               assetSHA256=digest,url=f"https://release.invalid/v{v}/{asset.name}")
                if windows: signature.update(identity=doc["identity"],installerSignature="fixture",feedSignature="fixture")
                else: signature.update(platform=platform,architecture="arm64",build="17",source=commit,version=v,archiveSignature="fixture")
                test=native.with_name("signature-test.json")
                for field in ("assetSHA256","platform","channel"):
                    bad=copy.deepcopy(signature)
                    if windows and field=="platform": bad["identity"]["os"]="macos"
                    else: bad[field]="invalid"
                    test.write_text(json.dumps(bad))
                    with self.assertRaisesRegex(ValueError,"mismatch"): verify(platform,native)
                test.write_text(json.dumps(signature))
                receipts.append(native)
                with self.assertRaises(ValueError): release["inspect"](platform,receipt,"b"*40)
                asset.write_bytes(b"x"*asset.stat().st_size)
                with self.assertRaisesRegex(ValueError,"digest"): release["inspect"](platform,receipt,commit)
            release["combine"](*receipts,commit,folder/"out")
            self.assertFalse(json.loads((folder/"out/candidate.json").read_text())["productionAuthorized"])
            with self.assertRaises(FileExistsError): release["combine"](*receipts,commit,folder/"out")

    def test_signed_handoff(self):
        import base64
        import xml.etree.ElementTree as ET
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
        b64 = lambda b: base64.b64encode(b).decode("ascii")
        sha = lambda b: hashlib.sha256(b).hexdigest()
        purpose = "isolated-signed-rehearsal"
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            materials = {"windows-x64":{"office":["a"]},"macos-arm64":{"core":["b"]},
                         "components":{"a":{"status":"approved"},"b":{"status":"approved"}}}
            cfg, records, keys = {}, {}, {}
            names = draft["inventory"](v)
            (folder/"release-notes.txt").write_text("Isolated, never publish.")
            for platform, asset, feed in [("windows",names[0],names[2]), ("macos",names[1],names[4])]:
                win = platform == "windows"
                key = keys[platform] = Ed25519PrivateKey.generate()
                pub = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
                cfg[platform] = {"publicKey":b64(pub),"publisherMode":"ad-hoc"}
                data = ("unlaunchable fixture "+platform).encode()
                (folder/asset).write_bytes(data)
                url = f"https://release.invalid/v{v}/{asset}"
                sig = b64(key.sign(data))
                channel = "isolated-test" if win else "rehearsal-core-arm64"
                minimum = "10.0.19041" if win else "15.0"
                build = "20261210-000000-12345678" if win else "17"
                root = ET.Element("rss", {"version":"2.0"})
                item = ET.SubElement(ET.SubElement(root,"channel"),"item")
                sp = draft["SP"]
                ET.SubElement(item,sp+"channel").text = channel
                ET.SubElement(item,sp+"minimumSystemVersion").text = minimum
                attrs = {"url":url,"length":str(len(data)),sp+"edSignature":sig}
                if win: attrs.update({sp+"version":v,sp+"os":"windows-x64","flavor":"office","sha256":sha(data)})
                else:
                    ET.SubElement(item,sp+"version").text = build
                    ET.SubElement(item,sp+"shortVersionString").text = v
                ET.SubElement(item,"enclosure",attrs)
                body = ET.tostring(root) + b"\n"
                fsig = key.sign(body)
                if win: (folder/names[3]).write_text(b64(fsig))
                else: body += f"<!-- sparkle-signatures:\nedSignature: {b64(fsig)}\nlength: {len(body)}\n-->\n".encode()
                (folder/feed).write_bytes(body)
                binding = dict(source=commit,version=v,platform=platform,architecture="x64" if win else "arm64",channel=channel,
                               minimumOS=minimum,url=url,assetSHA256=sha(data),feedSHA256=sha(body),publicKeySHA256=sha(pub),
                               feedSignatureSHA256=sha(fsig),assetSignatureSHA256=sha(base64.b64decode(sig)),build=build)
                record = records[platform] = dict(binding, purpose=purpose, productVersion=v, previousBuild="16",
                    publisherMode="isolated-test" if win else "ad-hoc",cdhash="a"*40,signerCertificateSHA256=sha(b"cert"),
                    timestampCertificateSHA256=sha(b"test timestamp"))
                for kind, field in (("upgrade","installedUpgradeReceiptSHA256"),("exports","offlineExportReceiptSHA256")):
                    page = dict(sourceBefore=sha(b"input"),sourceAfter=sha(b"input"),decodedPageSHA256=[sha(b"1"),sha(b"2")])
                    path = folder/f"{platform}-{kind}.json"
                    path.write_text(json.dumps(dict(binding,kind=kind,fromBuild="16",relaunchedBuild=build,
                        beforeProfileSHA256=sha(b"profile"),afterProfileSHA256=sha(b"profile"),docx=page,pptx=page)))
                    record[field] = draft["digest"](path)
            manifest = folder/"signed-candidate.json"
            def assemble():
                for os, report in records.items():
                    signed = b64(keys[os].sign(json.dumps(report,sort_keys=True,separators=(",",":")).encode()))
                    (folder/f"{os}-verification.json").write_text(json.dumps(dict(report,attestation=signed)))
                manifest.unlink(missing_ok=True)
                draft["seal"](folder,commit,v,purpose)
                return draft["digest"](manifest)
            check = lambda approval, mode=True: draft["check"](folder,commit,approval,materials,v,cfg,rehearsal=mode)
            approved = assemble()
            self.assertEqual(check(approved),names[:2])
            self.assertEqual(approved,assemble())
            with self.assertRaisesRegex(ValueError,"purpose"): check(approved,False)
            with self.assertRaisesRegex(ValueError,"authorization"): check("")
            with self.assertRaisesRegex(ValueError,"unapproved manifest"): check("0"*64)
            for status in ("pending","rejected"):
                materials["components"]["a"]["status"] = status
                with self.assertRaisesRegex(ValueError,"materials"): check(approved)
            materials["components"]["a"]["status"] = "approved"
            cfg["macos"]["publisherMode"] = "developer-id"
            with self.assertRaisesRegex(ValueError,"unsupported"): check(approved)
            cfg["macos"]["publisherMode"] = "ad-hoc"
            for field,value in (("build","16"),("previousBuild","17"),("architecture","x64"),("feedSHA256","0"*64),
                                ("publisherMode","developer-id"),("publicKeySHA256","0"*64)):
                old = records["macos"][field]
                records["macos"][field] = value
                with self.subTest(field=field), self.assertRaises(ValueError): check(assemble())
                records["macos"][field] = old
            for name in (names[0],names[1],names[2],names[3],names[4],"windows-upgrade.json"):
                approved = assemble()
                path = folder/name
                old = path.read_bytes()
                path.write_bytes(old+b"x")
                with self.assertRaisesRegex(ValueError,"changed candidate"): check(approved)
                with self.assertRaises(ValueError): check(assemble())
                path.write_bytes(old)
            (folder/"macos-exports.json").unlink()
            with self.assertRaises(ValueError): assemble()


if __name__ == "__main__":
    unittest.main()
