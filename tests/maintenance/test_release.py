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
                if platform=="macos":
                    render=runpy.run_path(str(root/"scripts/macos-appcast.py"))["render"]
                    import base64
                    sig=base64.b64encode(b"a"*64).decode()
                    self.assertIn(b"release.invalid",render(receipt,sig,commit,16,rehearsal=True))
                    with self.assertRaises(ValueError): render(receipt,sig,commit,17,rehearsal=True)
                    with self.assertRaises(ValueError): render(receipt,sig,commit,16,rehearsal=False)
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
            preview = (folder/"out/release-preview.txt").read_text(encoding="utf-8")
            self.assertNotIn("](https://", preview)
            rows = json.loads((folder/"out/candidate.json").read_text())["assets"]
            live = release["release_page"](rows, commit, preview=False)
            for name in draft["inventory"](v)[:2]+draft["volumes"](v)+["SHA256SUMS"]:
                self.assertIn(f"https://github.com/{release['CONTRACT']['repository']}/releases/download/v{v}/{name}", live)
            with self.assertRaises(FileExistsError): release["combine"](*receipts,commit,folder/"out")

    def test_relink_inputs(self):
        verify = runpy.run_path(str(root / "scripts/index-materials.py"))["verify_relink"]
        codec = json.loads((root / "packaging/licenses/Magick-Native-sources.json").read_text())
        de265, = [e for e in codec["delegateSources"] if e["name"] == "de265"]
        report = dict(nativeSource=codec["commit"], replacementSource=de265["revision"],
                      sha256="a"*64, replacementMarker=True, heicDecode=True)
        verify(report)
        for key, value in (("nativeSource","b"*40), ("replacementSource","b"*40), ("sha256",""),
                           ("replacementMarker",False), ("heicDecode",False), ("privateData",1)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify({**report, key:value})

    def test_anonymous_download_policy(self):
        import io
        tool=runpy.run_path(str(root/"scripts/verify-downloads.py"))
        start=tool["ORIGIN"]+"v0.3.0/fixture"
        target="https://release-assets.githubusercontent.com/github-production-release-asset/1459015439/abc-123?test=1"
        digest=hashlib.sha256(b"abc").hexdigest()
        class Response(io.BytesIO):
            def __init__(self,status,headers,data=b""):
                super().__init__(data)
                self.status, self.getheader=status, headers.get
        def fetch(url):
            if url==start: return Response(302,{"Location":redirect})
            self.assertEqual(url,target)
            return Response(status,{"Content-Length":"3"},payload)
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            for redirect,status,payload in [(target.replace("1459015439","1"),200,b"abc"),
                    (target.replace("https:","http:"),200,b"abc"), (target+"#fragment",200,b"abc"),
                    (target,302,b"abc"),(target,200,b"xyz"),(target,200,b"ab"),(target,200,b"abcd")]:
                with self.assertRaises(ValueError): tool["receive"](start,folder/"asset",3,digest,fetch)
                self.assertFalse((folder/"asset").exists())
            redirect,status,payload=target,200,b"abc"
            tool["receive"](start,folder/"asset",3,digest,fetch)
            self.assertEqual((folder/"asset").read_bytes(),payload)
            with self.assertRaises(ValueError): tool["receive"](start,folder/"asset",3,digest,fetch)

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
            native = runpy.run_path(str(root/"scripts/native-report.py"))
            sources = draft["volumes"](v)
            import zipfile
            paths = ["artifacts/materials/libreoffice-26.8.3.1/fixture", "Tabrilo-source.zip", "THIRD_PARTY_NOTICES.txt",
                     "scripts/relink-magick.ps1", "apps/macos/sparkle-download-redirect.patch"]
            index = dict(source=commit,version=v,files={name:dict(bytes=3,sha256=sha(b"src")) for name in paths})
            for name, entries in zip(sources, [paths[:1],paths[1:]]):
                with zipfile.ZipFile(folder/name, "x") as archive:
                    archive.writestr("source-index.json",json.dumps(index))
                    archive.writestr("REBUILD.txt","Fixture only")
                    for entry in entries:
                        archive.writestr(entry,b"src")
            (folder/"release-notes.txt").write_text("Isolated fixture SHA256SUMS " + commit + " " + " ".join(names[:2]+sources))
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
                rss = ET.Element("rss", {"version":"2.0"})
                item = ET.SubElement(ET.SubElement(rss,"channel"),"item")
                sp = draft["SP"]
                ET.SubElement(item,sp+"channel").text = channel
                ET.SubElement(item,sp+"minimumSystemVersion").text = minimum
                attrs = {"url":url,"length":str(len(data)),sp+"edSignature":sig}
                if win: attrs.update({sp+"version":v,sp+"os":"windows-x64","flavor":"office","sha256":sha(data)})
                else:
                    ET.SubElement(item,sp+"version").text = build
                    ET.SubElement(item,sp+"shortVersionString").text = v
                ET.SubElement(item,"enclosure",attrs)
                body = ET.tostring(rss) + b"\n"
                fsig = key.sign(body)
                if win: (folder/names[3]).write_text(b64(fsig))
                else: body += f"<!-- sparkle-signatures:\nedSignature: {b64(fsig)}\nlength: {len(body)}\n-->\n".encode()
                (folder/feed).write_bytes(body)
                binding = dict(source=commit,version=v,platform=platform,architecture="x64" if win else "arm64",channel=channel,
                               minimumOS=minimum,url=url,assetSHA256=sha(data),feedSHA256=sha(body),publicKeySHA256=sha(pub),
                               feedSignatureSHA256=sha(fsig),assetSignatureSHA256=sha(base64.b64decode(sig)),build=build)
                previous = "20261101-010203-deadbeef" if win else "16"
                record = records[platform] = dict(binding, purpose=purpose, productVersion=v, previousBuild=previous,
                    publisherMode="isolated-test" if win else "ad-hoc",cdhash="a"*40,signerCertificateSHA256=sha(b"cert"),
                    timestampCertificateSHA256=sha(b"test timestamp"))
                for kind, field in (("upgrade","installedUpgradeReceiptSHA256"),("exports","offlineExportReceiptSHA256")):
                    page = dict(sourceBefore=sha(b"input"),sourceAfter=sha(b"input"),decodedPageSHA256=[sha(b"1"),sha(b"2")])
                    path = folder/f"{platform}-{kind}.json"
                    path.write_text(json.dumps(dict(binding,kind=kind,fromBuild=previous,fromVersion="0.2.0",relaunchedBuild=build,
                        beforeProfileSHA256=sha(b"profile"),afterProfileSHA256=sha(b"profile"),docx=page,pptx=page)))
                    record[field] = draft["digest"](path)
                wire = native["prepare"](folder,platform,record,b64(pub),rehearsal=True)
                signed_report = json.loads(native["finish"](wire,b64(pub),b64(key.sign(wire))))
                signed_report.pop("attestation")
                for field in signed_report:
                    self.assertEqual(record[field],signed_report[field])
                with self.assertRaises(ValueError):
                    native["finish"](wire+b"x",b64(pub),b64(key.sign(wire)))
            delivery = dict(purpose=purpose,source=commit,version=v,sha256={p:draft["digest"](folder/p) for p in names[:2]+sources},
                            components={k:dict(volumes=sources,instructions="Test only") for k in ("a","b")})
            (folder/"materials-delivery.json").write_text(json.dumps(delivery))
            (folder/"SHA256SUMS").write_bytes(draft["checksums"](folder,names[:2]+sources))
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
            self.assertEqual(check(approved),names[:2]+sources+["SHA256SUMS"])
            stage = runpy.run_path(str(root/"scripts/assemble-draft.py"))["assemble"]
            def stage_test(output):
                return stage(folder,folder,folder,folder,output,commit,v,materials,cfg,rehearsal=True)
            with tempfile.TemporaryDirectory() as output:
                self.assertEqual(approved,stage_test(Path(output)/"first"))
                self.assertEqual(approved,stage_test(Path(output)/"second"))
                with self.assertRaises(ValueError): stage_test(Path(output)/"first")
                with self.assertRaisesRegex(ValueError,"unconfigured Windows origin"):
                    stage(folder,folder,folder,folder,Path(output)/"wrong",commit,v,materials,cfg)
                self.assertFalse((Path(output)/"wrong").exists())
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
            for name in (names[0],names[1],names[2],names[3],names[4],"windows-upgrade.json",sources[0],
                         "materials-delivery.json","SHA256SUMS","macos-verification.json"):
                approved = assemble()
                path = folder/name
                old = path.read_bytes()
                path.write_bytes(old+b"x")
                with self.assertRaisesRegex(ValueError,"changed candidate"): check(approved)
                if name != "macos-verification.json":
                    with self.assertRaises(ValueError): check(assemble())
                path.write_bytes(old)
            for platform in ("windows","macos"):
                run = folder/f"{platform}-upgrade.json"
                prior = run.read_bytes()
                bad = json.loads(prior)
                bad["fromBuild"] = "unrelated"
                run.write_text(json.dumps(bad))
                records[platform]["installedUpgradeReceiptSHA256"] = draft["digest"](run)
                with self.assertRaisesRegex(ValueError,"predecessor"): check(assemble())
                run.write_bytes(prior)
                records[platform]["installedUpgradeReceiptSHA256"] = draft["digest"](run)
            (folder/"macos-exports.json").unlink()
            with self.assertRaises(ValueError): assemble()


if __name__ == "__main__":
    unittest.main()
