#!/usr/bin/env python3
"""Compile Godot-exported 28x15 spatial grid JSON into exact symmetric NPZ + flat binary tables for C++ & PyTorch."""

from __future__ import annotations

import heapq
import json
import math
import struct
from pathlib import Path
from typing import Dict, List, Tuple

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
IN_JSON = ROOT / "data" / "rmuc2027_spatial_grid.json"
OUT_NPZ = ROOT / "data" / "rmuc2027_spatial_grid.npz"
OUT_BIN = ROOT / "data" / "rmuc2027_spatial_grid.bin"


def all_pairs_dijkstra(n: int, adj: List[List[Tuple[int, float, int]]]) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Return (dist[N, N] float32, next_hop[N, N] int16, edge_flag[N, N] uint8)."""
    dist = np.full((n, n), 1e6, dtype=np.float32)
    nxt = np.full((n, n), -1, dtype=np.int16)
    eflag = np.zeros((n, n), dtype=np.uint8)

    for src in range(n):
        dist[src, src] = 0.0
        nxt[src, src] = src
        pq: List[Tuple[float, int]] = [(0.0, src)]
        first_hop = [-1] * n
        first_flag = [0] * n
        first_hop[src] = src
        while pq:
            d, u = heapq.heappop(pq)
            if d > dist[src, u] + 1e-6:
                continue
            for v, w, flg in adj[u]:
                nd = d + w
                if nd < dist[src, v] - 1e-6:
                    dist[src, v] = nd
                    fh = v if u == src else first_hop[u]
                    ff = flg if u == src else first_flag[u]
                    first_hop[v] = fh
                    first_flag[v] = ff
                    nxt[src, v] = fh
                    eflag[src, v] = ff
                    heapq.heappush(pq, (nd, v))
    return dist, nxt, eflag


def main() -> None:
    raw = json.loads(IN_JSON.read_text())
    W = int(raw["width"])
    H = int(raw["height"])
    N = W * H
    assert W == 28 and H == 15 and N == 420

    cell_z = np.array(raw["cell_z"], dtype=np.float32)
    snapped = np.array(raw["cell_snapped"], dtype=np.float32)  # [420, 3]
    walk_tun = np.array(raw["walk_tunnel"], dtype=np.uint8)
    walk_leg = np.array(raw["walk_leg"], dtype=np.uint8)
    in_tc = np.array(raw["in_tech_core"], dtype=np.uint8)
    in_port = np.array(raw["in_portal"], dtype=np.uint8)

    # Exact 180-deg symmetry for snapped coords (x, y, z)
    for i in range(N // 2):
        m = N - 1 - i
        sx = 0.5 * (snapped[i, 0] + (28.0 - snapped[m, 0]))
        sy = 0.5 * (snapped[i, 1] + (15.0 - snapped[m, 1]))
        sz = 0.5 * (snapped[i, 2] + snapped[m, 2])
        snapped[i] = [sx, sy, sz]
        snapped[m] = [28.0 - sx, 15.0 - sy, sz]
        cell_z[i] = sz
        cell_z[m] = sz
        in_port[i] = max(in_port[i], in_port[m])
        in_port[m] = in_port[i]

    # Symmetric LOS matrix [420, 420] uint8
    los = np.zeros((N, N), dtype=np.uint8)
    for i in range(N):
        los[i, i] = 1
    pair_set = set()
    for a, b in raw["los_pairs"]:
        a, b = int(a), int(b)
        pair_set.add((min(a, b), max(a, b)))
    for a, b in pair_set:
        ma, mb = N - 1 - a, N - 1 - b
        if (min(ma, mb), max(ma, mb)) in pair_set:
            los[a, b] = 1
            los[b, a] = 1
            los[ma, mb] = 1
            los[mb, ma] = 1

    # Build symmetric adjacency lists for Tunnel and Leg
    def _build_adj(edges_raw: list, walk_mask: np.ndarray) -> List[List[Tuple[int, float, int]]]:
        edge_map: Dict[Tuple[int, int], Tuple[float, int]] = {}
        for u, v, w, flg in edges_raw:
            u, v, w, flg = int(u), int(v), float(w), int(flg)
            if walk_mask[u] == 0 or walk_mask[v] == 0:
                continue
            key = (min(u, v), max(u, v))
            if key not in edge_map or w < edge_map[key][0]:
                edge_map[key] = (w, flg)
        # Symmetrize edges (u,v) <-> (419-u, 419-v)
        sym_map: Dict[Tuple[int, int], Tuple[float, int]] = {}
        for (u, v), (w, flg) in edge_map.items():
            mu, mv = N - 1 - u, N - 1 - v
            mkey = (min(mu, mv), max(mu, mv))
            if mkey in edge_map:
                mw, mflg = edge_map[mkey]
                avg_w = 0.5 * (w + mw)
                cflg = max(flg, mflg)
                sym_map[(u, v)] = (avg_w, cflg)
                sym_map[mkey] = (avg_w, cflg)
        adj: List[List[Tuple[int, float, int]]] = [[] for _ in range(N)]
        for (u, v), (w, flg) in sym_map.items():
            adj[u].append((v, w, flg))
            adj[v].append((u, w, flg))
        return adj

    adj_tun = _build_adj(raw["edges_tunnel"], walk_tun)
    adj_leg = _build_adj(raw["edges_leg"], walk_leg)

    # Filter to main connected component anchored at Red Base Staging cell (4, 7) -> idx = 4*15 + 7 = 67
    anchor_red = 4 * H + 7
    assert walk_tun[anchor_red] == 1 and walk_leg[anchor_red] == 1, "Anchor cell not walkable!"

    dist_tun, next_tun, flag_tun = all_pairs_dijkstra(N, adj_tun)
    dist_leg, next_leg, flag_leg = all_pairs_dijkstra(N, adj_leg)

    # Prune any isolated unreachable pockets cleanly (keeping exact 180-deg symmetry!)
    reach_tun = (dist_tun[anchor_red] < 500.0) & (dist_tun[N - 1 - anchor_red] < 500.0)
    reach_leg = (dist_leg[anchor_red] < 500.0) & (dist_leg[N - 1 - anchor_red] < 500.0)
    dropped_tun = int(np.sum((walk_tun == 1) & (~reach_tun)))
    dropped_leg = int(np.sum((walk_leg == 1) & (~reach_leg)))
    walk_tun = (walk_tun & reach_tun.astype(np.uint8)).astype(np.uint8)
    walk_leg = (walk_leg & reach_leg.astype(np.uint8)).astype(np.uint8)

    # Re-run Dijkstra after pruning so next_hop never enters pruned cells
    adj_tun = _build_adj(raw["edges_tunnel"], walk_tun)
    adj_leg = _build_adj(raw["edges_leg"], walk_leg)
    dist_tun, next_tun, flag_tun = all_pairs_dijkstra(N, adj_tun)
    dist_leg, next_leg, flag_leg = all_pairs_dijkstra(N, adj_leg)

    # Verify Central Highland connectivity for Tunnel vs Leg!
    c_buff_r = 11 * H + 7   # (11.5, 7.5)
    c_out_r = 11 * H + 3    # (11.5, 3.5) near R_OUTPOST pad (11.82, 3.78)
    c_vant_r = 1 * H + 12   # (1.5, 12.5) R_VANTAGE
    print(f"Pruned unreachable cells: tunnel={dropped_tun}, leg={dropped_leg}")
    print(f"Final connected walkable cells: tunnel={int(walk_tun.sum())}/420, leg={int(walk_leg.sum())}/420")
    print(f"Dist R_BASE_STAGE -> R_CENTRAL_BUFF: tunnel={dist_tun[anchor_red, c_buff_r]:.2f}m, leg={dist_leg[anchor_red, c_buff_r]:.2f}m")
    print(f"Dist R_BASE_STAGE -> R_OUTPOST_PAD : tunnel={dist_tun[anchor_red, c_out_r]:.2f}m, leg={dist_leg[anchor_red, c_out_r]:.2f}m")
    print(f"Dist R_BASE_STAGE -> R_VANTAGE     : tunnel={dist_tun[anchor_red, c_vant_r]:.2f}m, leg={dist_leg[anchor_red, c_vant_r]:.2f}m")
    # Notice: leg MUST be strictly shorter than tunnel to R_CENTRAL_BUFF (because leg jumps the 2-tier step, while tunnel routes through Highway Tunnel & South Ramp!)
    assert dist_tun[anchor_red, c_buff_r] < 40.0, "Tunnel cannot reach Central Highland!"
    assert dist_leg[anchor_red, c_buff_r] < dist_tun[anchor_red, c_buff_r] - 2.0, "Leg jump shortcut missing!"

    # Zone masks matching official RMUC 2027 & Godot match_rules.gd!
    # Bitflags per cell (uint16):
    # bit 0: red_supply (forbidden_blue)   bit 1: blue_supply (forbidden_red)
    # bit 2: red_base                      bit 3: blue_base
    # bit 4: red_fortress                  bit 5: blue_fortress
    # bit 6: red_outpost (z>=0.30, <=1.6)  bit 7: blue_outpost (z>=0.30, <=1.6)
    # bit 8: red_central_buff (z>=0.30)    bit 9: blue_central_buff (z>=0.30)
    # bit 10: red_vantage (z>=0.65)        bit 11: blue_vantage (z>=0.65)
    # bit 12: central_highland (z>=0.30)   bit 13: tunnel_portal
    zone_bits = np.zeros(N, dtype=np.uint16)
    for i in range(N):
        x, y, z = float(snapped[i, 0]), float(snapped[i, 1]), float(snapped[i, 2])
        if math.hypot(x - 1.80, y - 1.35) <= 2.35 or (x <= 2.65 and y <= 3.15):
            zone_bits[i] |= (1 << 0)
        if math.hypot(x - 26.20, y - 13.65) <= 2.35 or (x >= 25.35 and y >= 11.85):
            zone_bits[i] |= (1 << 1)
        if math.hypot(x - 2.411, y - 7.50) <= 2.50:
            zone_bits[i] |= (1 << 2)
        if math.hypot(x - 25.589, y - 7.50) <= 2.50:
            zone_bits[i] |= (1 << 3)
        if math.hypot(x - 6.571, y - 7.50) <= 1.38 and z >= 0.08:
            zone_bits[i] |= (1 << 4)
        if math.hypot(x - 21.429, y - 7.50) <= 1.38 and z >= 0.08:
            zone_bits[i] |= (1 << 5)
        if z >= 0.30 and math.hypot(x - 10.976, y - 3.600) <= 1.65:
            zone_bits[i] |= (1 << 6)
        if z >= 0.30 and math.hypot(x - 17.024, y - 11.400) <= 1.65:
            zone_bits[i] |= (1 << 7)
        if z >= 0.30 and math.hypot(x - 11.48, y - 7.50) <= 1.75:
            zone_bits[i] |= (1 << 8)
        if z >= 0.30 and math.hypot(x - 16.52, y - 7.50) <= 1.75:
            zone_bits[i] |= (1 << 9)
        if z >= 0.65 and math.hypot(x - 1.40, y - 12.20) <= 1.75:
            zone_bits[i] |= (1 << 10)
        if z >= 0.65 and math.hypot(x - 26.60, y - 2.80) <= 1.75:
            zone_bits[i] |= (1 << 11)
        if z >= 0.30 and 10.0 <= x <= 18.0 and 2.6 <= y <= 12.4:
            zone_bits[i] |= (1 << 12)
        if in_port[i] == 1:
            zone_bits[i] |= (1 << 13)

    # Wall/cover density per cell (fraction of 8 neighbors non-walkable or LOS-blocked)
    cover_density = np.zeros(N, dtype=np.float32)
    for ix in range(W):
        for iy in range(H):
            i = ix * H + iy
            blocked = 0
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    if dx == 0 and dy == 0:
                        continue
                    jx, jy = ix + dx, iy + dy
                    if jx < 0 or jx >= W or jy < 0 or jy >= H:
                        blocked += 1
                    else:
                        j = jx * H + jy
                        if walk_leg[j] == 0 or los[i, j] == 0:
                            blocked += 1
            cover_density[i] = blocked / 8.0

    # Precompute structure LOS masks (Outpost & Base within 7.0m, using nearest walkable cells around structure!)
    def _struct_los(sx: float, sy: float, sz: float) -> np.ndarray:
        # Structure anchor cells immediately adjacent to the mast/column
        anchors = [
            i for i in range(N)
            if walk_leg[i] == 1 and math.hypot(snapped[i, 0] - sx, snapped[i, 1] - sy) <= 1.65 and abs(snapped[i, 2] - sz) <= 0.25
        ]
        mask = np.zeros(N, dtype=np.uint8)
        for i in range(N):
            if walk_leg[i] == 0:
                continue
            if math.hypot(snapped[i, 0] - sx, snapped[i, 1] - sy) > 7.0:
                continue
            if any(los[i, a] == 1 for a in anchors):
                mask[i] = 1
        return mask

    los_red_outpost = _struct_los(10.976, 3.600, 0.35)
    los_blue_outpost = los_red_outpost[::-1].copy()
    los_red_base = _struct_los(2.411, 7.500, 0.00)
    los_blue_base = los_red_base[::-1].copy()

    # Print ASCII map for visual sanity inspection (y=14 top -> y=0 bottom)
    print("\n=== RMUC 2027 28x15 Spatial Grid Map (T=TechCore, V=Vantage, H=Highland, O=Outpost, F=Fort, B=Base, S=Supply, .=Walk, #=Wall) ===")
    for iy in range(H - 1, -1, -1):
        row = []
        for ix in range(W):
            i = ix * H + iy
            zb = int(zone_bits[i])
            if in_tc[i]:
                ch = "T"
            elif walk_leg[i] == 0:
                ch = "#"
            elif (zb & (1 << 10)) or (zb & (1 << 11)):
                ch = "V"
            elif (zb & (1 << 6)) or (zb & (1 << 7)):
                ch = "O"
            elif (zb & (1 << 8)) or (zb & (1 << 9)):
                ch = "+"
            elif (zb & (1 << 4)) or (zb & (1 << 5)):
                ch = "F"
            elif (zb & (1 << 2)) or (zb & (1 << 3)):
                ch = "B"
            elif (zb & (1 << 0)) or (zb & (1 << 1)):
                ch = "S"
            elif zb & (1 << 13):
                ch = "="
            elif zb & (1 << 12):
                ch = "H"
            elif walk_tun[i] == 0:
                ch = "^"
            else:
                ch = "."
            row.append(ch)
        print(f"y={iy:2d} | " + " ".join(row))

    np.savez_compressed(
        OUT_NPZ,
        width=np.int32(W),
        height=np.int32(H),
        snapped=snapped,
        cell_z=cell_z,
        walk_tunnel=walk_tun,
        walk_leg=walk_leg,
        in_tech_core=in_tc,
        zone_bits=zone_bits,
        cover_density=cover_density,
        los=los,
        dist_tunnel=dist_tun,
        next_tunnel=next_tun,
        flag_tunnel=flag_tun,
        dist_leg=dist_leg,
        next_leg=next_leg,
        flag_leg=flag_leg,
        los_red_outpost=los_red_outpost,
        los_blue_outpost=los_blue_outpost,
        los_red_base=los_red_base,
        los_blue_base=los_blue_base,
    )

    # Save flat binary for instant C++ mmap/read (< 1 ms!)
    # Header: magic(4B) W(i32) H(i32) N(i32)
    with open(OUT_BIN, "wb") as f:
        f.write(b"RM10")
        f.write(struct.pack("<iii", W, H, N))
        f.write(snapped.astype(np.float32).tobytes())          # 420 * 3 * 4
        f.write(walk_tun.astype(np.uint8).tobytes())           # 420
        f.write(walk_leg.astype(np.uint8).tobytes())           # 420
        f.write(zone_bits.astype(np.uint16).tobytes())         # 420 * 2
        f.write(cover_density.astype(np.float32).tobytes())    # 420 * 4
        f.write(los.astype(np.uint8).tobytes())                # 420 * 420
        f.write(dist_tun.astype(np.float32).tobytes())         # 420 * 420 * 4
        f.write(next_tun.astype(np.int16).tobytes())           # 420 * 420 * 2
        f.write(flag_tun.astype(np.uint8).tobytes())           # 420 * 420
        f.write(dist_leg.astype(np.float32).tobytes())         # 420 * 420 * 4
        f.write(next_leg.astype(np.int16).tobytes())           # 420 * 420 * 2
        f.write(flag_leg.astype(np.uint8).tobytes())           # 420 * 420
        f.write(los_red_outpost.astype(np.uint8).tobytes())    # 420
        f.write(los_blue_outpost.astype(np.uint8).tobytes())   # 420
        f.write(los_red_base.astype(np.uint8).tobytes())       # 420
        f.write(los_blue_base.astype(np.uint8).tobytes())      # 420

    print(f"\nSaved NPZ -> {OUT_NPZ} ({OUT_NPZ.stat().st_size / 1024:.1f} KB)")
    print(f"Saved BIN -> {OUT_BIN} ({OUT_BIN.stat().st_size / 1024:.1f} KB)")
    print(f"Zone counts: R_SUP={int(((zone_bits&(1<<0))>0).sum())} R_BASE={int(((zone_bits&(1<<2))>0).sum())} R_FORT={int(((zone_bits&(1<<4))>0).sum())} R_OUT={int(((zone_bits&(1<<6))>0).sum())} R_CBUFF={int(((zone_bits&(1<<8))>0).sum())} R_VANT={int(((zone_bits&(1<<10))>0).sum())}")
    print(f"Structure LOS cells: R_OUTPOST={int(los_red_outpost.sum())}, R_BASE={int(los_red_base.sum())}")


if __name__ == "__main__":
    main()
