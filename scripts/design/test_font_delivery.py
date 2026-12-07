"""Font preparation and native asset contract; no network or SDK required."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("prepare_fonts", ROOT / "scripts/fonts/prepare.py")
prepare = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(prepare)


class FontDeliveryTest(unittest.TestCase):
    def test_offline_cache_reuses_only_verified_source(self):
        data = b"verified font fixture"
        expected = prepare.git_blob(data)
        with tempfile.TemporaryDirectory() as tmp, patch.object(prepare, "CACHE", Path(tmp)), \
                patch.object(prepare, "OFFLINE", True), \
                patch.object(prepare.urllib.request, "urlopen") as network:
            cached = Path(tmp) / (expected + ".ttf")
            with self.assertRaisesRegex(RuntimeError, "Offline font cache missing or corrupt"):
                prepare.source("fixture.ttf", expected)
            cached.write_bytes(data)
            self.assertEqual(prepare.source("fixture.ttf", expected), cached)
            cached.write_bytes(b"corrupt")
            with self.assertRaisesRegex(RuntimeError, "Offline font cache missing or corrupt"):
                prepare.source("fixture.ttf", expected)
            network.assert_not_called()

    def test_manifest_requires_native_header_and_detects_corruption(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(prepare, "OUT", Path(tmp)):
            out = Path(tmp)
            for name in prepare.GENERATED:
                (out / name).write_bytes(name.encode())
            stamp = {"recipe": prepare.signature(), "files": {
                name: prepare.digest(out / name) for name in prepare.GENERATED}}
            (out / "manifest.json").write_text(json.dumps(stamp), encoding="utf-8")
            self.assertTrue(prepare.ready())
            (out / prepare.NATIVE_HEADER).unlink()
            self.assertFalse(prepare.ready())
            (out / prepare.NATIVE_HEADER).write_bytes(b"corrupt")
            self.assertFalse(prepare.ready())
            (out / prepare.NATIVE_HEADER).write_bytes(prepare.NATIVE_HEADER.encode())
            self.assertTrue(prepare.ready())

    def test_size_report_counts_only_packaged_ttf(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(prepare, "OUT", Path(tmp)):
            for name in prepare.GENERATED:
                (Path(tmp) / name).write_bytes(b"123")
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                prepare.report_sizes()
            self.assertIn("Inter=30 bytes, Noto Sans SC=15 bytes, total=45 bytes", output.getvalue())

    def test_native_reuses_packaged_regular_assets(self):
        pubspec = (ROOT / "client/pubspec.yaml").read_text(encoding="utf-8")
        native = (ROOT / "client/windows/keyhook/lock_overlay.cpp").read_text(encoding="utf-8")
        for name in ("Inter-400.ttf", "NotoSansSC-400.ttf"):
            self.assertIn("assets/fonts/generated/" + name, pubspec)
            self.assertIn(name, native)
        self.assertIn(prepare.NATIVE_HEADER, native)
        self.assertIn("AddFontResourceExW", native)
        self.assertIn("RemoveFontResourceExW", native)
        self.assertIn("FR_PRIVATE", native)
        self.assertNotIn("Microsoft YaHei", native)
        self.assertIn("if (!fonts.Load(hInst))", native)
        self.assertLess(native.index("if (!fonts.Load(hInst))"), native.index("EnumDisplayMonitors("))


if __name__ == "__main__":
    unittest.main()
