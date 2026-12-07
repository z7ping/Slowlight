#!/usr/bin/env python3
"""Maintenance-only check that bundled fonts retain real wght outline variation."""
from __future__ import annotations

import hashlib
import importlib.metadata
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ROOT = Path(__file__).resolve().parents[2]
FONTTOOLS_VERSION = "4.63.0"
FONTS = {
    "Inter": ROOT / "client/assets/fonts/variable/Inter-VF.ttf",
    "Inter Italic": ROOT / "client/assets/fonts/variable/Inter-Italic-VF.ttf",
    "Noto Sans SC": ROOT / "client/assets/fonts/variable/NotoSansSC-VF.ttf",
}


def outline_signature(path: Path, weight: int) -> str:
    with TTFont(path, recalcTimestamp=False) as font:
        if "fvar" not in font:
            raise RuntimeError(f"{path.name}: missing fvar table")
        axes = {axis.axisTag for axis in font["fvar"].axes}
        if axes != {"wght"}:
            raise RuntimeError(f"{path.name}: expected only wght axis, got {axes}")
        if "glyf" not in font and "CFF2" not in font:
            raise RuntimeError(f"{path.name}: missing variable outline table")
        instantiateVariableFont(
            font,
            {"wght": float(weight)},
            inplace=True,
            updateFontNames=False,
        )
        outline_table = "glyf" if "glyf" in font else "CFF2"
        return hashlib.sha256(font.getTableData(outline_table)).hexdigest()


def main() -> None:
    version = importlib.metadata.version("fonttools")
    if version != FONTTOOLS_VERSION:
        raise RuntimeError(f"Expected fonttools {FONTTOOLS_VERSION}, got {version}")

    for family, path in FONTS.items():
        if not path.is_file():
            raise FileNotFoundError(path)
        light = outline_signature(path, 400)
        heavy = outline_signature(path, 800)
        if light == heavy:
            raise RuntimeError(f"{family}: wght=400 and wght=800 outlines are identical")
        print(f"{family}: wght 400/800 outlines differ ({light[:12]} / {heavy[:12]})")


if __name__ == "__main__":
    main()
