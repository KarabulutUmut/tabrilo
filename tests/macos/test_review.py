"""Exercise preference conflicts, history opt-out, idempotence and cleanup boundaries in disposable directories."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "apps/macos"))
from migrate_profile import merge, migrate, profile
from promote_review import owned, packaged_renderer
from clean_review import package_rows
from unittest.mock import patch
import hashlib


class OwnerReview(unittest.TestCase):
    def test_merge_and_privacy(self):
        item = {"path": "/test", "operation": "convert.pdf", "created": "2026-01-01T00:00:00Z"}
        primary = dict(version=3, appearance="Dark", keepHistory=True, recent=[item], shortcuts={"wheel": "Primary+J"})
        secondary = dict(version=3, appearance="Light", keepHistory=True, recent=[item, dict(item, path="/test2")])
        merged = merge(primary, secondary)
        self.assertEqual(len(merged["recent"]), 2)
        self.assertEqual(merge(merged, secondary), merged)
        self.assertEqual(merged["shortcuts"], primary["shortcuts"])
        self.assertEqual(merged["appearance"], "Dark")
        self.assertEqual(merge(dict(primary, keepHistory=False), secondary)["recent"], [])
        self.assertEqual(merge(primary, dict(secondary, keepHistory=False))["recent"], [item])

    def test_backup_and_repeat(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            for edition, theme in (("core", "Light"), ("office", "Dark")):
                dest = profile(root, edition)
                dest.parent.mkdir()
                dest.write_text(json.dumps(dict(version=3, appearance=theme, keepHistory=False)))
            backup = root / "backup"
            migrate(root, backup, "office")
            self.assertEqual(json.loads((backup / "core.json").read_bytes())["appearance"], "Light")
            self.assertEqual(json.loads(profile(root, "core").read_bytes())["appearance"], "Dark")
            profile(root, "core").write_text('{"version":3,"appearance":"System"}')
            migrate(root, backup, "office")
            self.assertEqual(json.loads(profile(root, "core").read_bytes())["appearance"], "System")
            self.assertEqual((backup / "office.json").read_bytes(), profile(root, "office").read_bytes())

    def test_package_retention(self):
        with tempfile.TemporaryDirectory() as tmp:
            packages = Path(tmp).resolve()
            revisions = [str(n) * 40 for n in range(1, 5)]
            for build, revision in enumerate(revisions, 1):
                package = packages / revision / "core"
                package.mkdir(parents=True)
                name = "Tabrilo-0.2.2-core-macos-arm64.zip"
                data = revision.encode()
                (package / name).write_bytes(data)
                (package / "review.json").write_text(json.dumps(dict(source=revision, edition="core", version="0.2.2",
                    build=str(build), archive=name, platform="macos", architecture="arm64", minimumOS="15.0",
                    channel="review", sha256=hashlib.sha256(data).hexdigest())))
            with patch("clean_review.PACKAGES", packages), patch("promote_review.PACKAGES", packages):
                rows = package_rows(set(revisions[1:3]), "*/core/review.json", older_than=3)
            self.assertEqual([(r["source"], r["action"]) for r in rows], [(revisions[0], "archive"), (revisions[1], "keep")])

    def test_renderer_layout_receipts(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp).resolve()
            helpers = app / "Contents/Helpers/OfficeWorker.app/Contents/Helpers"
            helpers.mkdir(parents=True)
            legacy, private = helpers / "LibreOffice.app", helpers / "LibreOffice.bundle"
            legacy.mkdir()
            self.assertEqual(packaged_renderer(app, {}), legacy)
            with self.assertRaises(ValueError):
                packaged_renderer(app, {"rendererBundle": private.name})
            private.mkdir()
            with self.assertRaises(ValueError):
                packaged_renderer(app, {})
            legacy.rmdir()
            self.assertEqual(packaged_renderer(app, {"rendererBundle": private.name}), private)

    def test_symlink_boundary(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp).resolve()
            (directory / "real").mkdir()
            (directory / "alias").symlink_to(directory / "real")
            with self.assertRaises(ValueError):
                owned(directory / "alias")


if __name__ == "__main__":
    unittest.main()
