import hashlib
import http.client
import importlib.util
import io
import os
import ssl
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).with_name("install_model.py")
spec = importlib.util.spec_from_file_location("install_model", SCRIPT)
install_model = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(install_model)


class FakeResponse:
    def __init__(self, status: int, data: bytes, headers: dict[str, str]):
        self.status = status
        self._buf = io.BytesIO(data)
        self.headers = headers

    def getcode(self):
        return self.status

    def read(self, n=-1):
        return self._buf.read(n)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class FakeOpener:
    def __init__(self, handler):
        self._handler = handler

    def open(self, req, timeout=60):
        return self._handler(req, timeout)


class InstallModelTests(unittest.TestCase):
    def test_ssl_fallback_when_cert_store_empty(self):
        fake_ctx = mock.MagicMock()
        fake_ctx.cert_store_stats.side_effect = [
            {"x509_ca": 0},
            {"x509_ca": 120},
        ]
        with mock.patch.dict(os.environ, {"SSL_CERT_FILE": ""}, clear=False), \
             mock.patch.object(ssl, "create_default_context", return_value=fake_ctx), \
             mock.patch.object(os.path, "isfile", side_effect=lambda p: p == "/etc/ssl/cert.pem"):
            ctx = install_model.build_ssl_context()
        self.assertIs(ctx, fake_ctx)
        fake_ctx.load_verify_locations.assert_called_once_with(cafile="/etc/ssl/cert.pem")

    def test_resumable_download_resets_no_progress_attempts_on_progress(self):
        payload = b"A" * 1024 + b"B" * 1024 + b"C" * 1024 + b"D" * 1024 + b"E" * 1024
        sha = hashlib.sha256(payload).hexdigest()
        total = len(payload)
        calls = {"n": 0}

        def handler(req, timeout):
            calls["n"] += 1
            rng = req.get_header("Range")
            start = 0
            if rng and rng.startswith("bytes="):
                start = int(rng[6:].split("-")[0])
            # Deliver only 1024 bytes per attempt while claiming full total -> forces IncompleteRead
            end = min(total, start + 1024)
            chunk = payload[start:end]
            status = 206 if start > 0 else 200
            hdrs = {"Content-Length": str(total - start)}
            if status == 206:
                hdrs["Content-Range"] = f"bytes {start}-{total - 1}/{total}"
            return FakeResponse(status, chunk, hdrs)

        with tempfile.TemporaryDirectory() as td:
            dest = Path(td) / "model.bin"
            part = Path(td) / "model.bin.part"
            with mock.patch.object(install_model.urllib.request, "build_opener", return_value=FakeOpener(handler)):
                used = install_model.download_file_resumable(
                    ["https://example.com/model.bin"],
                    dest_path=dest,
                    part_path=part,
                    expected_sha=sha,
                    label="测试文件",
                    attempts_per_url=2,
                    retry_delay=0.0,
                )
            self.assertEqual(used, "https://example.com/model.bin")
            self.assertEqual(dest.read_bytes(), payload)
            self.assertFalse(part.exists())
            self.assertGreaterEqual(calls["n"], 5)

    def test_existing_complete_part_is_promoted_without_redownload(self):
        payload = b"complete-part-data-12345"
        sha = hashlib.sha256(payload).hexdigest()

        def fail_if_called(req, timeout):
            raise AssertionError("network should not be called when .part already matches sha")

        with tempfile.TemporaryDirectory() as td:
            dest = Path(td) / "adapter.zip"
            part = Path(td) / "adapter.zip.part"
            part.write_bytes(payload)
            with mock.patch.object(install_model.urllib.request, "build_opener", return_value=FakeOpener(fail_if_called)):
                install_model.download_file_resumable(
                    ["https://example.com/adapter.zip"],
                    dest_path=dest,
                    part_path=part,
                    expected_sha=sha,
                    label="适配器",
                    attempts_per_url=2,
                    retry_delay=0.0,
                )
            self.assertEqual(dest.read_bytes(), payload)
            self.assertFalse(part.exists())

    def test_phos_ready_marker_present_in_script(self):
        src = SCRIPT.read_text(encoding="utf-8")
        self.assertIn(".phos-ready", src)


if __name__ == "__main__":
    unittest.main(verbosity=2)
