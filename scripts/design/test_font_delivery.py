"""System UI font delivery contract; no network or SDK required."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class FontDeliveryTest(unittest.TestCase):
    def test_no_application_ui_font_assets(self):
        pubspec = (ROOT / "client/pubspec.yaml").read_text(encoding="utf-8")
        self.assertNotIn("assets/fonts/", pubspec)
        self.assertNotRegex(pubspec, r"(?m)^  fonts:")
        self.assertFalse((ROOT / "scripts/fonts/prepare.py").exists())
        main = (ROOT / "client/lib/main.dart").read_text(encoding="utf-8")
        self.assertNotIn("assets/fonts/", main)

    def test_native_overlay_uses_installed_fonts_and_keeps_fallback(self):
        native = (ROOT / "client/windows/keyhook/lock_overlay.cpp").read_text(encoding="utf-8")
        self.assertIn('kOverlayFontFamily = L"Microsoft YaHei UI"', native)
        self.assertIn('CreateOverlayFont(-50, kOverlayFontFamily)', native)
        for forbidden in ('L"Segoe UI"', "native_font_families.h", "AddFontResourceExW",
                          "RemoveFontResourceExW", "assets/fonts"):
            self.assertNotIn(forbidden, native)
        self.assertIn("if (!CanSelectOverlayFont(kOverlayFontFamily)", native)
        self.assertIn("g_startup_status.store(-1)", native)
        self.assertLess(native.index("if (!CanSelectOverlayFont(kOverlayFontFamily)"),
                        native.index("EnumDisplayMonitors("))

    def test_build_entrypoints_do_not_prepare_ui_fonts(self):
        paths = list((ROOT / ".github/workflows").glob("*.yml"))
        paths += list((ROOT / "client/shell").glob("build_*"))
        paths.append(ROOT / ".agents/skills/slowlight-windows-installer/scripts/build_windows_installer.sh")
        for path in paths:
            if path.is_file():
                self.assertNotIn("scripts/fonts/prepare.py", path.read_text(encoding="utf-8"), str(path))


if __name__ == "__main__":
    unittest.main()
