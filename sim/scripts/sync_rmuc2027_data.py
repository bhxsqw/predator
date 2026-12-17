#!/usr/bin/env python3
"""Sync RMUC 2027 map/rules YAML from sentry-rl-decision into Godot-friendly JSON
and procedurally generate high-contrast RoboMaster armor plate number textures."""

from __future__ import annotations

import json
import math
import struct
import zlib
from pathlib import Path
import yaml

ROOT = Path(__file__).resolve().parent.parent
SRC_CONFIG_DIR = ROOT.parent / "sentry-rl-decision" / "configs"
DATA_DIR = ROOT / "data"
TEX_DIR = ROOT / "assets" / "textures"


def write_png_rgba(path: Path, width: int, height: int, pixels: bytearray) -> None:
    """Write an uncompressed/zlib PNG without requiring Pillow."""
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw = bytearray()
    stride = width * 4
    for y in range(height):
        raw.append(0)  # filter type 0
        raw.extend(pixels[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
    path.write_bytes(png)


# Crisp 5x7 pixel-art glyphs scaled up cleanly for RoboMaster armor stickers
GLYPHS = {
    "1": [
        "00100",
        "01100",
        "00100",
        "00100",
        "00100",
        "00100",
        "01110",
    ],
    "3": [
        "11110",
        "00001",
        "00001",
        "01110",
        "00001",
        "00001",
        "11110",
    ],
    "4": [
        "00010",
        "00110",
        "01010",
        "10010",
        "11111",
        "00010",
        "00010",
    ],
    "S": [  # Sentry emblem (shield/guard-like 'G'/'S' iconic silhouette)
        "01110",
        "10001",
        "10000",
        "01110",
        "00001",
        "10001",
        "01110",
    ],
    "O": [  # Outpost emblem
        "01110",
        "10001",
        "10101",
        "10101",
        "10101",
        "10001",
        "01110",
    ],
}


def generate_armor_texture(path: Path, glyph_key: str, width: int = 256, height: int = 256) -> None:
    pixels = bytearray(width * height * 4)
    # Matte charcoal background (#16181c)
    for i in range(0, len(pixels), 4):
        pixels[i] = 22
        pixels[i + 1] = 24
        pixels[i + 2] = 28
        pixels[i + 3] = 255

    # Subtle inner border frame
    for y in range(height):
        for x in range(width):
            if 10 <= x <= width - 11 and 10 <= y <= height - 11:
                if x <= 14 or x >= width - 15 or y <= 14 or y >= height - 15:
                    idx = (y * width + x) * 4
                    pixels[idx : idx + 4] = bytes([48, 52, 60, 255])

    pattern = GLYPHS[glyph_key]
    rows, cols = len(pattern), len(pattern[0])
    cell = 24
    ox = (width - cols * cell) // 2
    oy = (height - rows * cell) // 2
    for r, row_str in enumerate(pattern):
        for c, ch in enumerate(row_str):
            if ch != "1":
                continue
            for dy in range(cell):
                for dx in range(cell):
                    px = ox + c * cell + dx
                    py = oy + r * cell + dy
                    if 0 <= px < width and 0 <= py < height:
                        idx = (py * width + px) * 4
                        pixels[idx : idx + 4] = bytes([245, 248, 255, 255])

    write_png_rgba(path, width, height, pixels)


def main() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    TEX_DIR.mkdir(parents=True, exist_ok=True)

    map_yaml = yaml.safe_load((SRC_CONFIG_DIR / "map_rmuc2027.yaml").read_text(encoding="utf-8"))
    rules_yaml = yaml.safe_load((SRC_CONFIG_DIR / "rules_rmuc2027.yaml").read_text(encoding="utf-8"))

    (DATA_DIR / "map_rmuc2027.json").write_text(
        json.dumps(map_yaml, indent=2, ensure_ascii=False), encoding="utf-8"
    )
    (DATA_DIR / "rules_rmuc2027.json").write_text(
        json.dumps(rules_yaml, indent=2, ensure_ascii=False), encoding="utf-8"
    )

    for key, fname in [
        ("1", "armor_1.png"),
        ("3", "armor_3.png"),
        ("4", "armor_4.png"),
        ("S", "armor_sentry.png"),
        ("O", "armor_outpost.png"),
    ]:
        generate_armor_texture(TEX_DIR / fname, key)

    print(
        f"Synced {len(map_yaml['nodes'])} nodes, {len(map_yaml['edges'])} edges, "
        f"{len(map_yaml['obstacles'])} obstacles + 5 armor textures."
    )


if __name__ == "__main__":
    main()
