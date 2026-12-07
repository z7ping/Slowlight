#!/usr/bin/env python3
"""Verify APK native libraries satisfy Android 16 KiB page-size alignment."""
from __future__ import annotations

import struct
import sys
import zipfile
from pathlib import Path

PAGE_SIZE = 16 * 1024
PT_LOAD = 1


def elf_load_segments(data: bytes, name: str) -> list[tuple[int, int, int]]:
    if len(data) < 52 or data[:4] != b"\\x7fELF":
        raise ValueError(f"{name}: invalid ELF shared library")
    elf_class, encoding = data[4], data[5]
    endian = "<" if encoding == 1 else ">" if encoding == 2 else None
    if endian is None:
        raise ValueError(f"{name}: unsupported ELF byte order {encoding}")

    if elf_class == 2:
        phoff = struct.unpack_from(endian + "Q", data, 32)[0]
        phentsize = struct.unpack_from(endian + "H", data, 54)[0]
        phnum = struct.unpack_from(endian + "H", data, 56)[0]
        fmt = endian + "IIQQQQQQ"
        minimum_entry_size = 56
    elif elf_class == 1:
        phoff = struct.unpack_from(endian + "I", data, 28)[0]
        phentsize = struct.unpack_from(endian + "H", data, 42)[0]
        phnum = struct.unpack_from(endian + "H", data, 44)[0]
        fmt = endian + "IIIIIIII"
        minimum_entry_size = 32
    else:
        raise ValueError(f"{name}: unsupported ELF class {elf_class}")

    if phentsize < minimum_entry_size or phoff + phentsize * phnum > len(data):
        raise ValueError(f"{name}: invalid ELF program header table")

    segments = []
    for index in range(phnum):
        offset = phoff + index * phentsize
        fields = struct.unpack_from(fmt, data, offset)
        if elf_class == 2:
            p_type, _, p_offset, p_vaddr, _, _, _, p_align = fields
        else:
            p_type, p_offset, p_vaddr, _, _, _, _, p_align = fields
        if p_type == PT_LOAD:
            segments.append((p_offset, p_vaddr, p_align))
    if not segments:
        raise ValueError(f"{name}: no PT_LOAD segments")
    return segments


def zip_data_offset(apk_path: Path, info: zipfile.ZipInfo) -> int:
    with apk_path.open("rb") as stream:
        stream.seek(info.header_offset)
        header = stream.read(30)
    if len(header) != 30:
        raise ValueError(f"{info.filename}: truncated ZIP local header")
    fields = struct.unpack("<IHHHHHIIIHH", header)
    if fields[0] != 0x04034B50:
        raise ValueError(f"{info.filename}: invalid ZIP local header")
    name_length, extra_length = fields[-2], fields[-1]
    return info.header_offset + 30 + name_length + extra_length


def verify(apk_path: Path) -> int:
    failures = []
    checked = 0
    with zipfile.ZipFile(apk_path) as apk:
        for info in apk.infolist():
            if not info.filename.startswith("lib/") or not info.filename.endswith(".so"):
                continue
            checked += 1
            data = apk.read(info.filename)
            segments = elf_load_segments(data, info.filename)
            for p_offset, p_vaddr, p_align in segments:
                if p_align < PAGE_SIZE:
                    failures.append(
                        f"{info.filename}: PT_LOAD alignment {p_align:#x} is below 16 KiB"
                    )
                if p_vaddr % PAGE_SIZE != p_offset % PAGE_SIZE:
                    failures.append(
                        f"{info.filename}: PT_LOAD offset/address are not 16 KiB congruent"
                    )
            if info.compress_type == zipfile.ZIP_STORED:
                offset = zip_data_offset(apk_path, info)
                if offset % PAGE_SIZE:
                    failures.append(
                        f"{info.filename}: uncompressed ZIP data offset {offset:#x} "
                        "is not 16 KiB aligned"
                    )
    if checked == 0:
        raise ValueError(f"{apk_path}: no native shared libraries found")
    if failures:
        raise SystemExit("\\n".join(failures))
    print(f"{apk_path}: {checked} native libraries pass 16 KiB ELF/ZIP alignment checks.")
    return checked


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: check_16k_alignment.py <apk>")
    verify(Path(sys.argv[1]))
