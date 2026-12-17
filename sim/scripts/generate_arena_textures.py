#!/usr/bin/env python3
"""Generate crisp RoboMaster 2027 arena textures (floor grid, hazard stripes, brushed metal, hex plateau)."""

from __future__ import annotations

from pathlib import Path
import cv2
import numpy as np

TEX_DIR = Path(__file__).resolve().parent.parent / "assets" / "textures"


def gen_floor_grid(path: Path, size: int = 512) -> None:
    """Dark matte competition PVC floor tile with subtle 1m tactical grid & micro-grain."""
    rng = np.random.default_rng(42)
    base = np.full((size, size, 3), (42, 39, 36), dtype=np.uint8)  # BGR dark slate
    noise = rng.integers(-4, 5, size=(size, size, 3))
    img = np.clip(base.astype(np.int16) + noise, 0, 255).astype(np.uint8)
    # Subtle sub-grid (0.5m)
    cv2.line(img, (size // 2, 0), (size // 2, size), (52, 48, 45), 1)
    cv2.line(img, (0, size // 2), (size, size // 2), (52, 48, 45), 1)
    # Crisp 1m tile border
    cv2.rectangle(img, (0, 0), (size - 1, size - 1), (78, 72, 66), 3)
    # Corner alignment ticks
    for cx, cy in ((0, 0), (size - 1, 0), (0, size - 1), (size - 1, size - 1)):
        cv2.circle(img, (cx, cy), 6, (105, 98, 90), -1)
    cv2.imwrite(str(path), img)


def gen_hazard_stripes(path: Path, size: int = 256) -> None:
    """Crisp 45-deg yellow/black RoboMaster tunnel & step caution stripes."""
    img = np.zeros((size, size, 3), dtype=np.uint8)
    yy, xx = np.mgrid[0:size, 0:size]
    band = ((xx + yy) // 32) % 2
    img[band == 0] = (24, 188, 245)  # BGR industrial amber-yellow
    img[band == 1] = (24, 26, 30)    # matte charcoal
    cv2.imwrite(str(path), img)


def gen_metal_panel(path: Path, base_bgr: tuple[int, int, int], line_bgr: tuple[int, int, int], size: int = 256) -> None:
    """Brushed industrial aluminum/steel wall & deck panel texture."""
    rng = np.random.default_rng(7)
    img = np.full((size, size, 3), base_bgr, dtype=np.int16)
    # Horizontal brushed streaks
    streaks = rng.integers(-6, 7, size=(size, 1, 1))
    img = np.clip(img + streaks, 0, 255).astype(np.uint8)
    cv2.rectangle(img, (2, 2), (size - 3, size - 3), line_bgr, 2)
    cv2.line(img, (0, size // 2), (size, size // 2), line_bgr, 1)
    # Corner rivets
    for rx, ry in ((14, 14), (size - 14, 14), (14, size - 14), (size - 14, size - 14)):
        cv2.circle(img, (rx, ry), 3, line_bgr, -1)
    cv2.imwrite(str(path), img)


def gen_highland_deck(path: Path, size: int = 256) -> None:
    """Amber-tinted dark metallic anti-slip diamond-plate texture for Central Highland."""
    img = np.full((size, size, 3), (38, 52, 68), dtype=np.uint8)  # warm bronze-slate BGR
    step = 32
    for y in range(0, size, step):
        for x in range(0, size, step):
            cv2.line(img, (x + 6, y + 10), (x + 16, y + 20), (54, 72, 92), 2)
            cv2.line(img, (x + 22, y + 10), (x + 12, y + 20), (54, 72, 92), 2)
    cv2.rectangle(img, (0, 0), (size - 1, size - 1), (70, 105, 138), 3)
    cv2.imwrite(str(path), img)


def main() -> None:
    TEX_DIR.mkdir(parents=True, exist_ok=True)
    gen_floor_grid(TEX_DIR / "floor_grid.png")
    gen_hazard_stripes(TEX_DIR / "hazard_stripes.png")
    gen_metal_panel(TEX_DIR / "wall_panel.png", (62, 56, 52), (96, 88, 80))
    gen_metal_panel(TEX_DIR / "highway_deck.png", (76, 64, 52), (120, 104, 86))
    gen_metal_panel(TEX_DIR / "fortress_metal.png", (52, 48, 54), (105, 95, 110))
    gen_highland_deck(TEX_DIR / "highland_deck.png")
    print("Generated 6 high-contrast RoboMaster arena textures.")


if __name__ == "__main__":
    main()
