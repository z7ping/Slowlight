#!/usr/bin/env python3
"""Build-time static UI font assets; no runtime network or OS-font dependency."""
from __future__ import annotations

import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
import venv

ROOT = Path(__file__).resolve().parents[2]
CLIENT = ROOT / "client"
OUT = CLIENT / "assets" / "fonts" / "generated"
CACHE = CLIENT / ".dart_tool" / "slowlight-fonts"
PIN = "4662aa00aa3cbe69de11428b65ead922c2ab9683"
FONTTOOLS = "4.63.0"
WEIGHTS = (400, 500, 600, 700, 800)
SOURCES = (
    ("Inter", "inter/Inter[opsz,wght].ttf", "047c92f6e2212473dc436020afed689527076d44", ""),
    ("Inter", "inter/Inter-Italic[opsz,wght].ttf", "c177578428248f08eedcc60e292acc6f414c2167", "-Italic"),
    ("NotoSansSC", "notosanssc/NotoSansSC[wght].ttf", "fb0637bafbcd804fe32152370a1225990745b4bc", ""),
)
NAMES = tuple(f"{family}-{weight}{suffix}.ttf" for family, _, _, suffix in SOURCES for weight in WEIGHTS)


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git_blob(data: bytes) -> str:
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()


def signature() -> str:
    return digest(Path(__file__))


def ready() -> bool:
    try:
        stamp = json.loads((OUT / "manifest.json").read_text(encoding="utf-8"))
        return (stamp["recipe"] == signature() and set(stamp["files"]) == set(NAMES)
                and all((OUT / name).is_file() and digest(OUT / name) == sha
                        for name, sha in stamp["files"].items()))
    except (OSError, ValueError, KeyError, TypeError):
        return False


def ensure_tool() -> None:
    try:
        if importlib.metadata.version("fonttools") == FONTTOOLS:
            return
    except importlib.metadata.PackageNotFoundError:
        pass
    env = CACHE / "venv"
    python = env / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
    if not python.exists():
        venv.EnvBuilder(with_pip=True).create(env)
    subprocess.run([str(python), "-m", "pip", "install", f"fonttools=={FONTTOOLS}"], check=True)
    subprocess.run([str(python), str(Path(__file__).resolve())], check=True)
    raise SystemExit(0)


def source(path: str, expected: str) -> Path:
    dest = CACHE / (expected + ".ttf")
    if dest.exists() and git_blob(dest.read_bytes()) == expected:
        return dest
    url = f"https://raw.githubusercontent.com/google/fonts/{PIN}/ofl/{urllib.parse.quote(path)}"
    print(f"Fetching {path}", flush=True)
    with urllib.request.urlopen(url, timeout=120) as response:
        data = response.read(25_000_001)
    if len(data) > 25_000_000 or git_blob(data) != expected:
        raise RuntimeError(f"Font source hash mismatch: {path}")
    with tempfile.NamedTemporaryFile(dir=CACHE, delete=False) as tmp:
        tmp.write(data)
        temp = Path(tmp.name)
    temp.replace(dest)
    return dest


def main() -> None:
    if ready():
        print("Bundled UI fonts already prepared.")
        return
    CACHE.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    ensure_tool()
    from fontTools.ttLib import TTFont
    from fontTools.varLib.instancer import instantiateVariableFont
    # Full glyph sets are retained, including uncommon Chinese characters.
    # Flutter 3.29 selects registered static weights without explicit VF axes.
    with tempfile.TemporaryDirectory(dir=OUT) as stage:
        stage = Path(stage)
        for family, path, expected, suffix in SOURCES:
            original = source(path, expected)
            for weight in WEIGHTS:
                name = f"{family}-{weight}{suffix}.ttf"
                print(f"Preparing {name}", flush=True)
                with TTFont(original, recalcTimestamp=False) as font:
                    axes = {a.axisTag: a.defaultValue for a in font["fvar"].axes}
                    axes["wght"] = weight
                    instantiateVariableFont(font, axes, inplace=True, updateFontNames=True)
                    if "fvar" in font or font["OS/2"].usWeightClass != weight:
                        raise RuntimeError(f"Incorrect static font instance: {name}")
                    font.save(stage / name)
        stamp = {"recipe": signature(), "files": {name: digest(stage / name) for name in NAMES}}
        for name in NAMES:
            (stage / name).replace(OUT / name)
        (stage / "manifest.json").write_text(json.dumps(stamp, sort_keys=True), encoding="utf-8")
        (stage / "manifest.json").replace(OUT / "manifest.json")
    print("Bundled UI fonts prepared.")


if __name__ == "__main__":
    main()
