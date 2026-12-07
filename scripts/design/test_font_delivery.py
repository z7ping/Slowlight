"""Offline contract tests for the bundled variable UI fonts and native GDI fallbacks."""
import importlib.util
import json
import re
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
VERIFY_SPEC = importlib.util.spec_from_file_location("verify_fonts", ROOT / "scripts/fonts/verify.py")
verify = importlib.util.module_from_spec(VERIFY_SPEC)
VERIFY_SPEC.loader.exec_module(verify)


class FontDeliveryTest(unittest.TestCase):
    def test_committed_bundle_passes_offline_integrity_check(self):
        verify.main()

    def test_manifest_pins_sources_axes_licenses_and_asset_sizes(self):
        manifest = json.loads((ROOT / "client/assets/fonts/manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["upstream"]["repository"], "google/fonts")
        self.assertEqual(manifest["upstream"]["commit"], "4662aa00aa3cbe69de11428b65ead922c2ab9683")
        self.assertEqual(manifest["upstream"]["license"], "OFL-1.1")
        self.assertEqual(manifest["builder"]["fonttools"], "4.63.0")
        self.assertEqual(set(manifest["assets"]), verify.EXPECTED)
        for family in ("Inter", "Inter-Italic", "NotoSansSC"):
            self.assertEqual(set(manifest["families"][family]["axes_after"]), {"wght"})
        for family in ("Inter", "Inter-Italic"):
            self.assertEqual(manifest["families"][family]["axes_before"]["opsz"], [14.0, 14.0, 32.0])
        self.assertEqual(manifest["families"]["NotoSansSC"]["axes_before"]["wght"], [100.0, 100.0, 900.0])

    def test_pubspec_uses_only_three_variable_fonts(self):
        pubspec = (ROOT / "client/pubspec.yaml").read_text(encoding="utf-8")
        for asset in (
            "assets/fonts/variable/Inter-VF.ttf",
            "assets/fonts/variable/Inter-Italic-VF.ttf",
            "assets/fonts/variable/NotoSansSC-VF.ttf",
        ):
            self.assertIn(asset, pubspec)
        self.assertNotIn("assets/fonts/native/", pubspec)
        self.assertNotIn("assets/fonts/generated/", pubspec)
        self.assertIn("family: Inter", pubspec)
        self.assertIn("family: Noto Sans SC", pubspec)

    def test_windows_gdi_overlay_uses_only_native_static_400_fallbacks(self):
        native = (ROOT / "client/windows/keyhook/lock_overlay.cpp").read_text(encoding="utf-8")
        self.assertIn("../../assets/fonts/native/native_font_families.h", native)
        self.assertIn("slowlight_native_fonts", native)
        self.assertIn("Inter-400.ttf", native)
        self.assertIn("NotoSansSC-400.ttf", native)
        self.assertIn("AddFontResourceExW", native)
        self.assertIn("RemoveFontResourceExW", native)
        self.assertIn("FR_PRIVATE", native)
        self.assertNotIn("Microsoft YaHei", native)

    def test_native_fallbacks_are_installed_only_by_windows_cmake(self):
        cmake = (ROOT / "client/windows/CMakeLists.txt").read_text(encoding="utf-8")
        self.assertIn("assets/fonts/native/Inter-400.ttf", cmake)
        self.assertIn("assets/fonts/native/NotoSansSC-400.ttf", cmake)
        self.assertIn("slowlight_native_fonts", cmake)

    def test_font_assets_keep_cross_platform_byte_identity(self):
        attributes = (ROOT / ".gitattributes").read_text(encoding="utf-8")
        self.assertIn("client/assets/fonts/native/native_font_families.h text eol=lf", attributes)
        self.assertIn("client/assets/fonts/native/*.ttf binary", attributes)
        self.assertIn("client/assets/fonts/variable/*.ttf binary", attributes)

    def test_flutter_ui_uses_only_ui04_font_weights(self):
        allowed = {400, 500, 600, 700, 800}
        dart_files = sorted((ROOT / "client/lib").rglob("*.dart"))
        self.assertTrue(dart_files, "Flutter UI source must exist")

        for path in dart_files:
            source = path.read_text(encoding="utf-8")
            for match in re.finditer(r"FontWeight\\.w(\\d{3})", source):
                weight = int(match.group(1))
                line = source.count("\\n", 0, match.start()) + 1
                self.assertIn(
                    weight,
                    allowed,
                    f"{path.relative_to(ROOT)}:{line} uses UI-04 disallowed FontWeight.w{weight}",
                )

    def test_normal_builds_only_verify_committed_assets(self):
        paths = [
            "client/shell/build_android.sh",
            "client/shell/build_linux.sh",
            "client/shell/build_macos.sh",
            "client/shell/build_ios.sh",
            "client/shell/build_windows.ps1",
            ".github/workflows/ci.yml",
            ".github/workflows/dogfood.yml",
            ".github/workflows/release.yml",
            ".github/workflows/windows-smoke.yml",
        ]
        for relative in paths:
            content = (ROOT / relative).read_text(encoding="utf-8")
            self.assertIn("scripts/fonts/verify.py", content, relative)
            self.assertNotIn("scripts/fonts/prepare.py", content, relative)
            self.assertNotIn("scripts/fonts/build_bundle.py", content, relative)


if __name__ == "__main__":
    unittest.main()
