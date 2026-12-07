#!/usr/bin/env python3
"""Offline integrity check for the committed UI font bundle."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FONT_DIR = ROOT / "client" / "assets" / "fonts"
MANIFEST = FONT_DIR / "manifest.json"
EXPECTED = {
    "variable/Inter-VF.ttf",
    "variable/Inter-Italic-VF.ttf",
    "variable/NotoSansSC-VF.ttf",
    "native/Inter-400.ttf",
    "native/NotoSansSC-400.ttf",
    "native/native_font_families.h",
}
PIN = "4662aa00aa3cbe69de11428b65ead922c2ab9683"


def main() -> None:
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    if manifest.get("schema") != 1:
        raise SystemExit("Unsupported font manifest schema.")
    upstream = manifest.get("upstream", {})
    if upstream.get("repository") != "google/fonts" or upstream.get("commit") != PIN:
        raise SystemExit("Unexpected upstream font source.")
    if upstream.get("license") != "OFL-1.1":
        raise SystemExit("Unexpected font license.")
    assets = manifest.get("assets", {})
    if set(assets) != EXPECTED:
        raise SystemExit(f"Font asset set mismatch: {sorted(set(assets) ^ EXPECTED)}")
    for rel, expected in assets.items():
        path = FONT_DIR / rel
        if not path.is_file():
            raise SystemExit(f"Missing font asset: {rel}")
        data = path.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        if digest != expected.get("sha256") or len(data) != expected.get("size_bytes"):
            raise SystemExit(f"Font asset integrity failure: {rel}")
    for license_file in ("Inter-OFL.txt", "NotoSansSC-OFL.txt"):
        if not (FONT_DIR / license_file).is_file():
            raise SystemExit(f"Missing OFL license: {license_file}")
    for family in ("Inter", "Inter-Italic", "NotoSansSC"):
        axes = manifest.get("families", {}).get(family, {}).get("axes_after", {})
        if set(axes) != {"wght"}:
            raise SystemExit(f"{family} must retain only the wght axis: {axes}")
    inter_before = manifest["families"]["Inter"]["axes_before"]
    if "opsz" not in inter_before:
        raise SystemExit("Inter source must declare an opsz axis.")
    print(f"UI font bundle verified: {len(assets)} assets, "
          f"{sum(item['size_bytes'] for item in assets.values()):,} bytes; no network required.")


if __name__ == "__main__":
    main()
