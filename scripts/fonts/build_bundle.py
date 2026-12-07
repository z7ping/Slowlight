#!/usr/bin/env python3
"""One-time, reproducible UI font bundle builder. Not part of normal builds."""
from __future__ import annotations

import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import tempfile
import urllib.parse
import urllib.request

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "client" / "assets" / "fonts"
CACHE = Path(os.environ.get("SLOWLIGHT_FONT_CACHE", str(ROOT / "client" / ".dart_tool" / "slowlight-fonts"))).expanduser()
PIN = "4662aa00aa3cbe69de11428b65ead922c2ab9683"
FONTTOOLS = "4.63.0"
SOURCES = {
    "Inter": ("ofl/inter/Inter[opsz,wght].ttf", "047c92f6e2212473dc436020afed689527076d44"),
    "Inter-Italic": ("ofl/inter/Inter-Italic[opsz,wght].ttf", "c177578428248f08eedcc60e292acc6f414c2167"),
    "NotoSansSC": ("ofl/notosanssc/NotoSansSC[wght].ttf", "fb0637bafbcd804fe32152370a1225990745b4bc"),
}


def git_blob(data: bytes) -> str:
    return hashlib.sha1(f"blob {len(data)}\\0".encode() + data).hexdigest()


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source(name: str) -> Path:
    path, expected = SOURCES[name]
    CACHE.mkdir(parents=True, exist_ok=True)
    cached = CACHE / (expected + ".ttf")
    if cached.is_file() and git_blob(cached.read_bytes()) == expected:
        return cached
    url = f"https://raw.githubusercontent.com/google/fonts/{PIN}/ofl/{urllib.parse.quote(path)}"
    with urllib.request.urlopen(url, timeout=120) as response:
        data = response.read(30_000_001)
    if len(data) > 30_000_000 or git_blob(data) != expected:
        raise RuntimeError(f"Source font SHA mismatch: {path}")
    cached.write_bytes(data)
    return cached


def axes(font: TTFont) -> dict[str, tuple[float, float, float]]:
    return {
        axis.axisTag: (float(axis.minValue), float(axis.defaultValue), float(axis.maxValue))
        for axis in font["fvar"].axes
    }


def native_family(font: TTFont) -> str:
    record = font["name"].getName(1, 3, 1, 0x409) or font["name"].getName(1, 3, 10, 0x409)
    family = record.toUnicode() if record else font["name"].getDebugName(1)
    if not family or len(family.encode("utf-16-le")) // 2 >= 32:
        raise RuntimeError(f"Invalid GDI family name: {family!r}")
    return family


def save_variable(src: Path, target: Path, *, pin_optical_size: bool) -> dict:
    target.parent.mkdir(parents=True, exist_ok=True)
    with TTFont(src, recalcTimestamp=False) as font:
        before = axes(font)
        if "wght" not in before:
            raise RuntimeError(f"Missing wght axis: {src.name}")
        limits = {}
        if pin_optical_size:
            if "opsz" not in before:
                raise RuntimeError(f"Expected opsz axis: {src.name}")
            limits["opsz"] = before["opsz"][1]
        instantiateVariableFont(font, limits, inplace=True, updateFontNames=True)
        after = axes(font)
        if set(after) != {"wght"}:
            raise RuntimeError(f"Expected only wght axis after normalization: {after}")
        font.save(target)
    return {"axes_before": before, "axes_after": after}


def save_native_static(src: Path, target: Path, weight: int) -> str:
    target.parent.mkdir(parents=True, exist_ok=True)
    with TTFont(src, recalcTimestamp=False) as font:
        current = axes(font)
        limits = {axis: values[1] for axis, values in current.items()}
        limits["wght"] = float(weight)
        instantiateVariableFont(font, limits, inplace=True, updateFontNames=True)
        if "fvar" in font or font["OS/2"].usWeightClass != weight:
            raise RuntimeError(f"Invalid native static instance: {target.name}")
        family = native_family(font)
        font.save(target)
    return family


def main() -> None:
    installed = importlib.metadata.version("fonttools")
    if installed != FONTTOOLS:
        raise RuntimeError(f"Expected fonttools {FONTTOOLS}, got {installed}")

    sources = {name: source(name) for name in SOURCES}
    variable_dir = OUT / "variable"
    native_dir = OUT / "native"
    metadata = {
        "schema": 1,
        "upstream": {
            "repository": "google/fonts",
            "commit": PIN,
            "license": "OFL-1.1",
            "files": {
                name: {"path": SOURCES[name][0], "git_blob_sha1": SOURCES[name][1]}
                for name in SOURCES
            },
        },
        "builder": {"fonttools": FONTTOOLS},
        "families": {},
        "assets": {},
    }

    variable_specs = [
        ("Inter", "Inter-VF.ttf", True),
        ("Inter-Italic", "Inter-Italic-VF.ttf", True),
        ("NotoSansSC", "NotoSansSC-VF.ttf", False),
    ]
    for name, filename, pin_optical_size in variable_specs:
        target = variable_dir / filename
        axis_info = save_variable(sources[name], target, pin_optical_size=pin_optical_size)
        metadata["families"][name] = axis_info

    native_families = {
        "Inter": save_native_static(sources["Inter"], native_dir / "Inter-400.ttf", 400),
        "NotoSansSC": save_native_static(sources["NotoSansSC"], native_dir / "NotoSansSC-400.ttf", 400),
    }
    header = (
        "#pragma once\\n"
        + f"constexpr wchar_t kInterFamily[] = L{json.dumps(native_families['Inter'])};\\n"
        + f"constexpr wchar_t kNotoSansSCFamily[] = L{json.dumps(native_families['NotoSansSC'])};\\n"
    )
    (native_dir / "native_font_families.h").write_text(header, encoding="utf-8")

    for path in sorted((*variable_dir.glob("*.ttf"), *native_dir.glob("*"))):
        if path.is_file():
            rel = path.relative_to(OUT).as_posix()
            metadata["assets"][rel] = {"sha256": sha256(path), "size_bytes": path.stat().st_size}
    (OUT / "manifest.json").write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\\n", encoding="utf-8")

    total = sum(item["size_bytes"] for item in metadata["assets"].values())
    print(f"Generated {len(metadata['assets'])} assets; total={total:,} bytes.")
    print(json.dumps(metadata, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
