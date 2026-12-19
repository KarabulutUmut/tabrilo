"""Small disposable bundles exercise the real Mac exchange, journal and locks.

The hosted source job separately builds and launches the signed, full payload.
"""
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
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


def compiled(stage):
    product = stage / "build" / install.APP.name
    fixture(product, NEW)
    product.rename(stage / install.APP.name)


def crash(phase, home):
    # This entry point runs only in the synthetic child. Never aim fault
    # injection at the user's checkout, application or profile.
    assert install.HOME == Path(home) and install.HOME.parent == Path(tempfile.gettempdir()).resolve()
    assert (install.HOME / "clone").is_dir() and install.APP.stat().st_uid == os.getuid()
    build.OUTPUT = install.HOME / "clone/artifacts/development.noindex"
    build.TARGET = build.OUTPUT / "core"
    publish, verify, save, delete = build.publish, install.verify, install.work.save, install.shutil.rmtree

    def stop():
        os.kill(os.getpid(), signal.SIGKILL)

    def compile_app(stage):
        if phase == "compile":
            (stage / "build/object").write_bytes(b"partial")
            stop()
        compiled(stage)
        if phase == "compiled":
            stop()

    def write(path, raw):
        if ((phase == "receipt" and path.name.startswith("receipt-"))
                or (phase == "manifest" and path.name.startswith("remove-"))
                or (phase == "final" and path.name.startswith("receipt-") and json.loads(raw)["spare"] is None)):
            save(path, raw[:len(raw) // 2])
            stop()
        save(path, raw)

    swapped = False

    def exchange(stage, target, exclusive):
        nonlocal swapped
        publish(stage, target, exclusive)
        swapped = target == install.APP
        if (phase == "staged" and target == install.SLOT) or (phase == "exchange" and target == install.APP):
            stop()

    def validate(app, record):
        verify(app, record)
        if phase == "validation" and swapped and app == install.APP and record["source"] == NEW:
            stop()

    def remove(path, *args, **kwargs):
        if phase == "developer" and path == build.TARGET:
            (path / build.MARKER).unlink()
            stop()
        if phase == "cleanup" and path == install.SLOT:
            binary = path / "Contents/MacOS/Tabrilo"
            (binary if binary.exists() else path / "Contents/Info.plist").unlink()
            stop()
        delete(path, *args, **kwargs)

    def replace(src, dst):
        original(src, dst)
        if phase == "committed" and dst == install.RECEIPT and install.read(dst)["spare"] is None:
            stop()

    original = os.replace
    build.check_bundle = lambda *args: None
    build.compile_app, build.source_revision = compile_app, lambda: NEW
    build.publish, install.verify, install.work.save = exchange, validate, write
    install.shutil.rmtree, os.replace = remove, replace
    install.main()
    raise AssertionError("Missed interruption point")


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
        self.compile = self.replace(build, "compile_app", side_effect=compiled)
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

    def terminate(self, phase):
        command = "from test_source_install import crash; import sys; crash(*sys.argv[1:])"
        child = subprocess.run([sys.executable, "-B", "-c", command, phase, install.HOME],
                               cwd=Path(__file__).resolve().parent, timeout=60)
        self.assertEqual(child.returncode, -signal.SIGKILL)

    def test_process_death_and_repeat(self):
        for phase in ("compile", "compiled", "receipt", "staged", "exchange", "validation",
                      "manifest", "cleanup", "final", "committed"):
            with self.subTest(phase=phase):
                self.terminate(phase)
                committed = install.read(install.RECEIPT)["current"]
                self.assertIn(committed, [install.identify(p) for p in (install.APP, install.SLOT)
                                          if p.exists() and p.stat().st_ino == committed["inode"]])
                install.main()
                self.intact(NEW)
                for kind in ("receipt", "compile", "remove"):
                    self.assertIsNone(install.work.pending(install.STATE, kind))

    def test_repeated_kills_are_bounded(self):
        for phase in ("compile", "compile", "receipt", "receipt", "staged", "cleanup", "cleanup", "final"):
            self.terminate(phase)
            self.assertLessEqual(len(list(install.STATE.iterdir())), 3)
        install.main()
        self.intact(NEW)

    def test_changed_partial_spare_is_preserved(self):
        self.terminate("cleanup")
        current = install.identify(install.APP)
        note = install.SLOT / "Contents/Info.plist"
        note.write_text("changed")
        for _ in range(2):
            with self.assertRaisesRegex(ValueError, "changed entry"):
                install.main()
            self.assertEqual(note.read_text(), "changed")
            self.assertEqual(current, install.identify(install.APP))

    def test_interrupted_developer_cleanup(self):
        fixture(build.TARGET / install.APP.name, OLD)
        (build.TARGET / build.MARKER).write_text(build.validate(build.TARGET))
        self.terminate("developer")
        self.assertTrue(build.TARGET.is_dir())
        install.main()
        self.intact(NEW)
        self.assertEqual(list(build.OUTPUT.iterdir()), [])

    def test_partial_spare_requires_verified_current_and_manifest(self):
        self.terminate("cleanup")
        note = install.APP / "keep"
        note.write_text("changed")
        with self.assertRaises(ValueError):
            install.main()
        self.assertTrue(install.SLOT.is_dir())
        note.unlink()
        data = install.work.pending(install.STATE, "remove")
        path = install.work.path_for(install.STATE, "remove", data)
        path.write_text("unexpected")
        with self.assertRaisesRegex(ValueError, "Changed cleanup inventory"):
            install.main()
        self.assertTrue(install.SLOT.is_dir())
        self.assertEqual(path.read_text(), "unexpected")

    def test_surviving_compiler_and_foreign_app(self):
        self.terminate("compile")
        data = install.work.pending(install.STATE, "compile")
        stage = install.work.path_for(install.STATE, "compile", data)
        fd = install.work.compiler_lock(stage)
        try:
            with self.assertRaisesRegex(ValueError, "still active"):
                install.main()
        finally:
            os.close(fd)
        other = stage / "build/Unrelated.app"
        fixture(other, OLD)
        with self.assertRaisesRegex(ValueError, "Unexpected application"):
            install.main()
        self.assertTrue(other.is_dir())
        self.assertEqual(install.identify(install.APP), self.old)

    def test_xcode_compiler_directory_must_be_empty(self):
        self.terminate("compile")
        data = install.work.pending(install.STATE, "compile")
        stage = install.work.path_for(install.STATE, "compile", data)
        project = stage / "build/build.12345678" / ("Sparkle-" + OLD)
        folder = project / "Sparkle.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration"
        folder.mkdir(parents=True)
        folder.chmod(0o777)
        note = folder / "keep"
        note.write_text("changed")
        with self.assertRaisesRegex(ValueError, "Writable compiler item"):
            install.main()
        self.assertEqual(note.read_text(), "changed")
        note.unlink()
        install.main()
        self.intact(NEW)

    def test_unknown_lookalike_is_preserved(self):
        other = install.STATE / ("compile-" + "0" * 32)
        other.mkdir(mode=0o700)
        with self.assertRaisesRegex(ValueError, "Unknown staging item"):
            install.main()
        self.assertTrue(other.is_dir())
        self.compile.assert_not_called()

    def test_redirected_or_replaced_work(self):
        self.terminate("compile")
        data = install.work.pending(install.STATE, "compile")
        path = install.work.path_for(install.STATE, "compile", data)
        original = path.rename(install.HOME / "original")
        path.symlink_to(original)
        with self.assertRaises(ValueError):
            install.main()
        path.unlink()
        path.mkdir(mode=0o700)
        with self.assertRaises(ValueError):
            install.main()
        self.assertTrue(path.is_dir())
        self.assertTrue((original / "build/object").is_file())

    def test_changed_preparation_file(self):
        self.terminate("receipt")
        data = install.work.pending(install.STATE, "receipt")
        path = install.work.path_for(install.STATE, "receipt", data)
        os.link(path, install.HOME / "other")
        with self.assertRaises(ValueError):
            install.main()
        (install.HOME / "other").unlink()
        path.write_text("keep")
        with self.assertRaises(ValueError):
            install.main()
        self.assertEqual(path.read_text(), "keep")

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
            compiled(stage)
            note.write_text("untouched")
        self.compile.side_effect = change
        with self.assertRaises(ValueError):
            install.main()
        self.assertEqual(note.read_text(), "untouched")
        note.unlink()
        self.intact()

    def test_legacy_framework_requires_matching_proof(self):
        framework = install.APP / "Contents/Frameworks/Sparkle.framework"
        framework.mkdir(parents=True)
        helper = framework / "Sparkle"
        helper.write_bytes(b"old")
        with self.assertRaisesRegex(ValueError, "embedded frameworks"):
            build.check_new_output(install.APP)
        install.write(install.identify(install.APP))
        helper.write_bytes(b"changed")
        with self.assertRaises(ValueError):
            install.main()
        self.compile.assert_not_called()
        self.assertEqual(helper.read_bytes(), b"changed")
        helper.write_bytes(b"old")
        install.main()
        self.intact(NEW)
        self.assertFalse(framework.exists())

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
