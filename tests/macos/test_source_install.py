"""Small disposable bundles exercise the real Mac exchange, journal and locks.

The hosted source job separately builds and launches the signed, full payload.
"""
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "apps/macos"))
import source_install as install
from source_install import build

OLD = "a" * 40
NEW = "b" * 40


def fixture(app, source):
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "MacOS/Tabrilo").write_text(source)
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleVersion="1", CFBundleShortVersionString="1.0", TabriloSourceRevision=source)))


class SourceInstall(unittest.TestCase):
    def replace(self, *args, **kwargs):
        change = patch.object(*args, **kwargs)
        self.addCleanup(change.stop)
        return change.start()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        env = patch.dict(os.environ, HOME=str(home))
        self.addCleanup(env.stop)
        env.start()
        apps = home / "Applications"
        state = apps / ".tabrilo-install.noindex"
        support = home / "Library/Application Support"
        for key, path in dict(HOME=home, APPS=apps, STATE=state, APP=apps / "Tabrilo.app",
                              SLOT=state / "Tabrilo.app", RECEIPT=state / "receipt.json", SUPPORT=support,
                              LEGACY=support / "Tabrilo Owner Migration/daily.json").items():
            self.replace(install, key, path)
        self.replace(build, "OUTPUT", home / "clone/artifacts/development.noindex")
        self.replace(build, "TARGET", build.OUTPUT / "core")
        build.OUTPUT.parent.parent.mkdir()
        self.replace(build, "check_bundle")
        self.replace(build, "source_revision", return_value=NEW)
        self.compile = self.replace(build, "compile_app", side_effect=lambda d: fixture(d / install.APP.name, NEW))
        state.mkdir(mode=0o700, parents=True)
        fixture(install.APP, OLD)
        self.old = install.identify(install.APP)
        install.write(self.old)

    def intact(self, revision=OLD):
        current = install.identify(install.APP)
        self.assertEqual(current["source"], revision)
        self.assertEqual(install.read(install.RECEIPT), dict(current=current, spare=None))
        self.assertEqual(list(install.STATE.iterdir()), [install.RECEIPT])

    def legacy(self, **fields):
        install.RECEIPT.unlink()
        install.LEGACY.parent.mkdir(mode=0o700, parents=True)
        record = {k: v for k, v in self.old.items() if k != "inode"}
        install.LEGACY.write_text(json.dumps(dict(current=record, **fields)))
        install.LEGACY.chmod(0o600)

    def test_legacy_and_checkout_adoption(self):
        self.legacy()
        before = install.LEGACY.read_bytes()
        fixture(build.TARGET / install.APP.name, OLD)
        (build.TARGET / build.MARKER).write_text(build.validate(build.TARGET))
        install.main()
        self.intact(NEW)
        self.assertFalse(build.TARGET.exists())
        self.assertEqual(install.LEGACY.read_bytes(), before)

    def test_pending_legacy(self):
        self.legacy(next=self.old)
        with self.assertRaisesRegex(ValueError, "unfinished"):
            install.main()
        self.assertEqual(install.identify(install.APP), self.old)

    def test_no_proof_or_wrong_legacy_hash(self):
        self.legacy()
        bad = self.old.copy()
        bad.pop("inode")
        bad["executable"] = "0" * 64
        install.LEGACY.write_text(json.dumps(dict(current=bad)))
        for _ in range(2):
            with self.assertRaisesRegex(ValueError, "Cannot verify"):
                install.main()
            install.LEGACY.unlink(missing_ok=True)
        self.assertEqual(install.identify(install.APP), self.old)

    def test_redirected_target_and_receipt(self):
        for path in (install.APP, install.RECEIPT, install.STATE, install.APPS):
            other = path.rename(path.with_suffix(".other"))
            path.symlink_to(other)
            with self.assertRaises(ValueError):
                install.main()
            self.assertTrue(path.is_symlink())
            path.unlink()
            other.rename(path)
        self.intact()

    def test_concurrent_checkout(self):
        install.SUPPORT.mkdir(parents=True)
        with install.installation_lock(), self.assertRaisesRegex(ValueError, "open"):
            install.main()
        self.compile.assert_not_called()
        self.intact()

    def test_hardlinked_receipt(self):
        os.link(install.RECEIPT, install.HOME / "other")
        with self.assertRaisesRegex(ValueError, "Unsafe install receipt"):
            install.main()
        self.assertEqual(install.identify(install.APP), self.old)

    def test_incomplete_journal_never_moves_the_app(self):
        install.write(None, dict(inode=self.old["inode"]))
        with self.assertRaisesRegex(ValueError, "Damaged"):
            install.main()
        self.assertEqual(install.identify(install.APP), self.old)

    def test_interrupted_first_install(self):
        install.write(None, self.old)
        self.assertIsNone(install.existing())
        self.assertFalse(install.APP.exists())
        self.assertFalse(install.SLOT.exists())
        install.main()
        self.intact(NEW)

    def test_unrecognized_developer_output(self):
        build.TARGET.mkdir(parents=True)
        note = build.TARGET / "keep"
        note.write_text("untouched")
        with self.assertRaisesRegex(ValueError, "Unrecognized"):
            install.main()
        self.assertEqual(note.read_text(), "untouched")
        self.intact()

    def test_changed_during_compile(self):
        note = install.APP / "keep"
        def change(stage):
            fixture(stage / install.APP.name, NEW)
            note.write_text("untouched")
        self.compile.side_effect = change
        with self.assertRaises(ValueError):
            install.main()
        self.assertEqual(note.read_text(), "untouched")
        note.unlink()
        self.intact()

    def test_failed_build(self):
        self.compile.side_effect = OSError("no space")
        with self.assertRaisesRegex(OSError, "no space"):
            install.main()
        self.intact()

    def test_failed_validation_after_swap(self):
        verify = install.verify
        def fail(app, record):
            if app == install.APP and record["source"] == NEW:
                self.assertEqual(install.identify(install.SLOT), self.old)
                raise ValueError("failed installed check")
            verify(app, record)
        with patch.object(install, "verify", side_effect=fail), self.assertRaisesRegex(ValueError, "installed check"):
            install.main()
        self.intact()

    def test_interruption_either_side_of_commit(self):
        for committed in (False, True):
            fixture(install.SLOT, NEW)
            candidate = install.identify(install.SLOT)
            install.write(self.old, candidate)
            build.publish(install.SLOT, install.APP, exclusive=False)
            if committed:
                install.write(candidate, self.old)
            install.existing()
            self.intact(NEW if committed else OLD)

    def test_failed_rollback_retains_both(self):
        fixture(install.SLOT, NEW)
        candidate = install.identify(install.SLOT)
        install.write(self.old, candidate)
        build.publish(install.SLOT, install.APP, exclusive=False)
        with patch.object(build, "publish", side_effect=OSError), self.assertRaises(OSError):
            install.existing()
        self.assertEqual(install.identify(install.SLOT), self.old)
        self.assertEqual(install.identify(install.APP), candidate)
        install.existing()
        self.intact()

    def test_unexpected_spare_preserved(self):
        fixture(install.SLOT, NEW)
        install.write(self.old, install.identify(install.SLOT))
        note = install.SLOT / "keep"
        note.write_text("untouched")
        with self.assertRaises(ValueError):
            install.main()
        self.assertEqual(note.read_text(), "untouched")
        self.assertEqual(install.identify(install.APP), self.old)


if __name__ == "__main__":
    unittest.main()
