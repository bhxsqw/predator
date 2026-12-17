#!/usr/bin/env python3
"""Evaluate a v10 Spatial Squad League: KxK cross-play winrate matrix, JSD behavioral divergence, & per-role FPS metrics."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
from typing import Dict, List, Tuple

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.env import H, N_CELLS, OBS_CH, OBS_VEC, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.trainer import _act_squad_sequential, evaluate_squad, js_divergence, load_spatial_actor


@torch.no_grad()
def inspect_role_stats(ckpt_path: str | Path, mode: int = 1, episodes: int = 24, device_str: str = "cuda") -> Dict[str, object]:
    device = torch.device(device_str if (device_str != "cuda" or torch.cuda.is_available()) else "cpu")
    model, _ = load_spatial_actor(ckpt_path, device)
    env = SpatialVecEnvV10(num_envs=episodes, seed=7777)
    modes = np.full(episodes, mode, dtype=np.int32)
    bstyles = np.arange(episodes, dtype=np.int32) % 4
    env.reset(modes, bstyles)
    ubr = np.zeros(episodes, dtype=np.int32)

    slot_visit = np.zeros((3, N_CELLS), dtype=np.float64)
    low_hp_retreat_steps = 0
    low_hp_total_steps = 0
    step_limit = 32 if mode == 0 else 285
    active = np.ones(episodes, dtype=bool)

    h_st = np.zeros((episodes, 3, int(getattr(model, "gru_dim", 64))), dtype=np.float32)
    for st in range(step_limit):
        if not np.any(active):
            break
        sp, vc, _, cm, sm, em = env.get_red_obs()
        ra, _, _, _, h_st = _act_squad_sequential(model, sp, vc, cm, sm, em, device, h_state=h_st, deterministic=False, temperature=0.35)
        for e in np.flatnonzero(active):
            for k in range(3):
                tgt_c = int(ra[e, k, 0])
                slot_visit[k, tgt_c] += 1.0
                hp_frac = float(vc[e, k, 0])
                alive = float(vc[e, k, 3]) > 0.5
                weakened = float(vc[e, k, 4]) > 0.5
                if alive and not weakened and hp_frac < 0.38:
                    low_hp_total_steps += 1
                    # Check if chosen target is a heal/cover cell (ch 12 > 0.5 or ch 9 == 0 safe cover!)
                    tx, ty = tgt_c // H, tgt_c % H
                    is_heal = float(sp[e, k, 12, tx, ty]) >= 0.45
                    is_safe_cover = float(sp[e, k, 9, tx, ty]) < 0.05
                    if is_heal or is_safe_cover:
                        low_hp_retreat_steps += 1
        _, dones, _, _ = env.step(ra, None, ubr, modes, (bstyles + st) % 4)
        active &= ~dones.astype(bool)

    env.close()
    role_names = ["sentry", "leg_1", "tunnel_1"]
    top_cells = {}
    for k, name in enumerate(role_names):
        top_idx = np.argsort(slot_visit[k])[::-1][:5]
        tot = max(1.0, slot_visit[k].sum())
        top_cells[name] = [f"({c//H},{c%H}):{slot_visit[k,c]/tot*100:.1f}%" for c in top_idx]
    role_jsd_sen_leg = js_divergence(slot_visit[0], slot_visit[1])
    role_jsd_leg_tun = js_divergence(slot_visit[1], slot_visit[2])
    return {
        "top_cells": top_cells,
        "role_jsd_sen_leg": round(role_jsd_sen_leg, 3),
        "role_jsd_leg_tun": round(role_jsd_leg_tun, 3),
        "low_hp_safe_retreat_pct": round(100.0 * low_hp_retreat_steps / max(1, low_hp_total_steps), 1),
    }


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--ckpts", type=str, required=True, help="Comma-separated name=path pairs")
    p.add_argument("--mode", type=int, default=1)
    p.add_argument("--episodes", type=int, default=32)
    p.add_argument("--device", type=str, default="cuda")
    args = p.parse_args()

    device = torch.device(args.device if (args.device != "cuda" or torch.cuda.is_available()) else "cpu")
    entries: List[Tuple[str, Path]] = []
    for item in args.ckpts.split(","):
        item = item.strip()
        if not item:
            continue
        if "=" in item:
            name, path = item.split("=", 1)
            entries.append((name.strip(), Path(path.strip())))
        else:
            pth = Path(item)
            entries.append((pth.parent.name, pth))

    models = {}
    visits = {}
    print(f"=== v10 Spatial Squad Evaluation (mode={args.mode}, episodes={args.episodes}) ===")
    for name, pth in entries:
        m, _ = load_spatial_actor(pth, device)
        models[name] = m
        ev = evaluate_squad(m, device, mode=args.mode, num_episodes=args.episodes, opponent_models=None, seed=4242)
        visits[name] = ev["mean_visit"]
        rs = inspect_role_stats(pth, mode=args.mode, episodes=min(24, args.episodes), device_str=args.device)
        print(
            f"[{name:14s}] vs Scripted: win={ev['winrate']*100:5.1f}% | K/D={ev['kills_r']:.2f}/{ev['kills_b']:.2f} "
            f"| ctrl={ev['ctrl_diff']:+6.1f} | spread={ev['avg_spread_m']:.2f}m "
            f"| xf={ev['crossfire_rate']*100:4.1f}% | bb={ev['bodyblock_rate']*100:4.1f}% "
            f"| heals={ev['low_hp_heals']:.2f} | lowHP_safe={rs['low_hp_safe_retreat_pct']:4.1f}% "
            f"| roleJSD(S-L/L-T)={rs['role_jsd_sen_leg']:.2f}/{rs['role_jsd_leg_tun']:.2f}"
        )
        print(f"    top targets: {rs['top_cells']}")

    if len(entries) > 1:
        names = [e[0] for e in entries]
        print("\n=== Pairwise Cross-Play Winrate Matrix (Row vs Col) & Spatial JSD ===")
        header = "               " + "".join(f"{n:>14s}" for n in names)
        print(header)
        for na in names:
            row_str = f"{na:14s} "
            for nb in names:
                ev = evaluate_squad(
                    models[na], device, mode=args.mode, num_episodes=args.episodes,
                    opponent_models=[models[nb]], seed=5555,
                )
                jsd = js_divergence(visits[na], visits[nb])
                row_str += f"{ev['winrate']*100:5.1f}%({jsd:.2f})  "
            print(row_str)


if __name__ == "__main__":
    main()
