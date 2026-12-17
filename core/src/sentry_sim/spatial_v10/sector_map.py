"""Exact 180-deg symmetric 14x7 (98-sector) spatial action mapping over the 28x15 Godot walkable grid."""

from __future__ import annotations

from pathlib import Path
from typing import Tuple

import numpy as np

W = 28
H = 15
N_CELLS = W * H  # 420
SW = 14
SH = 7
N_SECTORS = SW * SH  # 98

# Exact symmetric Y bands covering [0..14]: mirror(by) = 6 - by -> 15 - y1 == my0!
Y_BANDS = ((0, 2), (2, 4), (4, 6), (6, 9), (9, 11), (11, 13), (13, 15))

ROOT = Path(__file__).resolve().parents[3]
GRID_NPZ = ROOT / "data" / "rmuc2027_spatial_grid.npz"


def build_sector_tables(npz_path: Path = GRID_NPZ) -> dict:
    d = np.load(npz_path)
    walk_tun = d["walk_tunnel"].astype(np.uint8)
    walk_leg = d["walk_leg"].astype(np.uint8)
    zone_bits = d["zone_bits"].astype(np.uint16)
    cover = d["cover_density"].astype(np.float32)
    snapped = d["snapped"].astype(np.float32)

    # cell_to_sector[420] and sector_gather_mask[98, 420] (float32, 1.0 if cell in sector)
    cell_to_sector = np.zeros(N_CELLS, dtype=np.int32)
    gather = np.zeros((N_SECTORS, N_CELLS), dtype=np.float32)
    for bx in range(SW):
        for by, (y0, y1) in enumerate(Y_BANDS):
            s = bx * SH + by
            for ix in range(bx * 2, bx * 2 + 2):
                for iy in range(y0, y1):
                    c = ix * H + iy
                    cell_to_sector[c] = s
                    gather[s, c] = 1.0

    # Verify exact 180-deg symmetry: cell_to_sector[419 - c] == 97 - cell_to_sector[c]
    for c in range(N_CELLS):
        assert cell_to_sector[N_CELLS - 1 - c] == N_SECTORS - 1 - cell_to_sector[c]

    # Pick exact symmetric canonical representative fine cell per (sector, is_leg)
    # Priority prefers RMUC objective zone cells (Supply/Outpost/Fortress/CentralBuff/Vantage/Base) then cover!
    def _cell_priority(c: int) -> float:
        zb = int(zone_bits[c])
        p = float(cover[c]) * 0.5
        if zb & ((1 << 0) | (1 << 1)): p += 10.0  # Supply
        if zb & ((1 << 4) | (1 << 5)): p += 9.5   # Fortress
        if zb & ((1 << 6) | (1 << 7)): p += 9.0   # Outpost (on-deck z>=0.30)
        if zb & ((1 << 8) | (1 << 9)): p += 8.5   # Central Buff
        if zb & ((1 << 10) | (1 << 11)): p += 8.0 # Vantage
        if zb & ((1 << 2) | (1 << 3)): p += 6.0   # Base
        if zb & (1 << 13): p += 3.0               # Tunnel portal
        return p

    rep_tun = np.full(N_SECTORS, -1, dtype=np.int32)
    rep_leg = np.full(N_SECTORS, -1, dtype=np.int32)
    for s in range(N_SECTORS // 2):
        ms = N_SECTORS - 1 - s
        cells = np.flatnonzero(cell_to_sector == s)
        # Tunnel rep
        cand_t = [int(c) for c in cells if walk_tun[c] == 1 and walk_tun[N_CELLS - 1 - c] == 1]
        if cand_t:
            best_t = max(cand_t, key=_cell_priority)
            rep_tun[s] = best_t
            rep_tun[ms] = N_CELLS - 1 - best_t
        # Leg rep
        cand_l = [int(c) for c in cells if walk_leg[c] == 1 and walk_leg[N_CELLS - 1 - c] == 1]
        if cand_l:
            best_l = max(cand_l, key=_cell_priority)
            rep_leg[s] = best_l
            rep_leg[ms] = N_CELLS - 1 - best_l

    return {
        "cell_to_sector": cell_to_sector,
        "gather": gather,
        "rep_tun": rep_tun,
        "rep_leg": rep_leg,
        "snapped": snapped,
        "zone_bits": zone_bits,
    }


def resolve_sectors_to_cells(
    sector_ids: np.ndarray,    # [K] int32 in 0..97
    cell_mask: np.ndarray,     # [K, 420] float32 (legal ego cells!)
    is_leg: np.ndarray,        # [K] bool
    tables: dict,
) -> np.ndarray:
    """Deterministically resolve chosen ego sector [0..97] to a guaranteed-legal ego fine cell [0..419]."""
    K = sector_ids.shape[0]
    out = np.zeros(K, dtype=np.int32)
    rep_t = tables["rep_tun"]
    rep_l = tables["rep_leg"]
    c2s = tables["cell_to_sector"]
    for i in range(K):
        s = int(sector_ids[i])
        rep = int(rep_l[s] if is_leg[i] else rep_t[s])
        if 0 <= rep < N_CELLS and cell_mask[i, rep] > 0.5:
            out[i] = rep
        else:
            # Fallback to any legal fine cell in that sector (e.g. partial Weakened cure sector)
            cands = np.flatnonzero((c2s == s) & (cell_mask[i] > 0.5))
            if len(cands) > 0:
                out[i] = int(cands[0])
            else:
                legal = np.flatnonzero(cell_mask[i] > 0.5)
                out[i] = int(legal[0]) if len(legal) > 0 else 0
    return out


if __name__ == "__main__":
    t = build_sector_tables()
    zb = t["zone_bits"]
    for name, bit in [("R_SUP",0),("R_BASE",2),("R_FORT",4),("R_OUT",6),("R_CBUFF",8),("R_VANT",10)]:
        rt_cnt = sum(1 for c in t["rep_tun"] if c >= 0 and (zb[c] & (1 << bit)))
        rl_cnt = sum(1 for c in t["rep_leg"] if c >= 0 and (zb[c] & (1 << bit)))
        print(f"  {name:8s}: rep_tun={rt_cnt}, rep_leg={rl_cnt}")
    print(f"Total active sectors: tun={int((t['rep_tun']>=0).sum())}/98, leg={int((t['rep_leg']>=0).sum())}/98")
