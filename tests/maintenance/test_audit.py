import contextlib
import io
import json
from pathlib import Path
import runpy
import unittest
from unittest.mock import patch
from urllib.error import HTTPError

audit = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/audit-native.py"))


class AuditTest(unittest.TestCase):
    def test_scoped_token_and_retry(self):
        calls = []
        def request(req, timeout):
            calls.append(req.get_header("Authorization"))
            if len(calls) == 1:
                raise HTTPError(req.full_url, 503, "", {}, None)
            return io.BytesIO(b"ok")
        with patch.dict("os.environ", {"GITHUB_TOKEN": "fixture"}):
            self.assertEqual(audit["fetch"](audit["API"] + "qpdf/qpdf/releases/latest", request, lambda _: None), "ok")
            audit["fetch"]("https://download.documentfoundation.org/", request)
        self.assertEqual(calls, ["Bearer fixture", "Bearer fixture", None])

    def test_denial_vs_rate_limit(self):
        for headers, expected in [({}, "HTTP 403$"), ({"X-RateLimit-Remaining": "0"}, "rate limit")]:
            def deny(req, timeout):
                raise HTTPError(req.full_url, 403, "", headers, None)
            with self.assertRaisesRegex(ValueError, expected):
                audit["fetch"](audit["API"] + "qpdf/qpdf/releases/latest", deny, lambda _: None)

    def test_reports_every_component(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(audit["main"](lambda _: "{}"), 1)
        rows = {r["component"] for r in json.loads(output.getvalue())}
        self.assertEqual(rows, {"windows-qpdf","macos-qpdf","windows-office","macos-office",
                                "windows-office-bytes","macos-office-bytes","actionlint","archive","webp","windows-sdk","windows-runtime"})


if __name__ == "__main__":
    unittest.main()
