#!/usr/bin/env python3
"""Behavior-first Tactical Evaluation & Comparison Tool for v10 Spatial Squad Checkpoints.

Inspects any set of v10 checkpoints on:
  1. Hard Anti-Degeneracy Health Checks (PASS / WARN / FAIL):
     - base_camp_pct[slot]     (% alive steps in Z_RED_BASE while HP < 45%; FAIL > 15%)
     - supply_dwell_pct[slot]  (% alive steps in Z_RED_SUP; FAIL > 35%)
     - ammo_starve_pct[inf]    (% alive steps post-t0 Infantry has ammo < 5; FAIL > 15%)
     - frozen_pct[slot]        (% alive steps choosing same cell >25 steps non-obj; FAIL > 20%)
     - active_combat_pct[slot] (% alive steps outside home Supply/Base; FAIL < 40%)
  2. Real FPS & Tactical Quality Metrics:
     - opening_30s_spread_m (t=5..30s), combat_spread_m, crossfire_rate, bodyblock_rate
     - low_hp_heals, low_hp_safe_pct, low_hp_heal_tgt_pct
     - role_jsd (Sentry-Leg, Leg-Tunnel, Sentry-Tunnel) & zone-labeled Top-4 targets/role
     - Both sampled (temp=0.30) AND greedy (deterministic) winrate / ctrl_diff / K/D
  3. Cross-Strategy Pairwise Matrix & Anti-Mirroring Proof (>= 2 checkpoints):
     - Pairwise winrate matrix (Row vs Col), head-to-head Spatial JSD (all & opening-30s),
       and Formation Difference Score (mean L2 ego distance between Red & Blue)
  4. Human-Readable Single-Match Play-by-Play Storyboard (--storyboard).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
import torch
from torch.distributions import Categorical

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.env import H, N_CELLS, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.sector_map import build_sector_tables, resolve_sectors_to_cells
from sentry_sim.spatial_v10.trainer import evaluate_squad, js_divergence, load_spatial_actor

# Zone bitflags matching build_spatial_grid_tables.py & rmuc_spatial_v10.cpp
Z_RED_SUP = 1 << 0
Z_BLUE_SUP = 1 << 1
Z_RED_BASE = 1 << 2
Z_BLUE_BASE = 1 << 3
Z_RED_FORT = 1 << 4
Z_BLUE_FORT = 1 << 5
Z_RED_OUT = 1 << 6
Z_BLUE_OUT = 1 << 7
Z_RED_CBUFF = 1 << 8
Z_BLUE_CBUFF = 1 << 9
Z_RED_VANT = 1 << 10
Z_BLUE_VANT = 1 << 11
Z_HIGHLAND = 1 << 12
Z_PORTAL = 1 << 13

SLOT_NAMES = ("Sentry", "Leg", "Tunnel")
SLOT_SHORT = ("Sen", "Leg", "Tun")
AMMO_MAX = (500.0, 250.0, 250.0)
HP_MAX = (400.0, 225.0, 250.0)

_SECTOR_TABLES = build_sector_tables()


def mirror_cell(c: int) -> int:
    return (N_CELLS - 1) - c


def ego_zone_name(cell: int, zone_bits: np.ndarray) -> str:
    """Human-readable RMUC zone tag in canonical ego frame (Own=left, Opp=right)."""
    zb = int(zone_bits[cell])
    ix, iy = cell // H, cell % H
    if zb & Z_RED_SUP:
        return "OwnSup"
    if zb & Z_BLUE_SUP:
        return "OppSup"
    if zb & Z_RED_FORT:
        return "OwnFort"
    if zb & Z_BLUE_FORT:
        return "OppFort"
    if zb & Z_RED_OUT:
        return "OwnOut"
    if zb & Z_BLUE_OUT:
        return "OppOut"
    if zb & Z_RED_CBUFF:
        return "OwnCBuff"
    if zb & Z_BLUE_CBUFF:
        return "OppCBuff"
    if zb & Z_RED_VANT:
        return "OwnVant"
    if zb & Z_BLUE_VANT:
        return "OppVant"
    if zb & Z_RED_BASE:
        return "OwnBase"
    if zb & Z_BLUE_BASE:
        return "OppBase"
    if zb & Z_PORTAL:
        return "OwnTun" if ix < 14 else "OppTun"
    if zb & Z_HIGHLAND:
        if ix <= 11:
            return "OwnHigh"
        if ix >= 16:
            return "OppHigh"
        return "MidHigh"
    # Tactical non-zone regions
    if ix <= 6:
        return "OwnNFlank" if iy >= 10 else ("OwnSFlank" if iy <= 4 else "OwnBack")
    if ix <= 10:
        return "OwnNMid" if iy >= 10 else ("OwnSMid" if iy <= 4 else "OwnMid")
    if ix <= 16:
        return "MidNFlank" if iy >= 11 else ("MidSFlank" if iy <= 3 else "MidFlank")
    if ix <= 20:
        return "OppNMid" if iy >= 10 else ("OppSMid" if iy <= 4 else "OppMid")
    return "OppNFlank" if iy >= 10 else ("OppSFlank" if iy <= 4 else "OppBack")


def world_zone_name(cell: int, zone_bits: np.ndarray) -> str:
    """Human-readable RMUC zone tag in world frame (Red=left, Blue=right) for storyboards."""
    zb = int(zone_bits[cell])
    ix, iy = cell // H, cell % H
    if zb & Z_RED_SUP:
        return "R_Sup"
    if zb & Z_BLUE_SUP:
        return "B_Sup"
    if zb & Z_RED_FORT:
        return "R_Fort"
    if zb & Z_BLUE_FORT:
        return "B_Fort"
    if zb & Z_RED_OUT:
        return "R_Out"
    if zb & Z_BLUE_OUT:
        return "B_Out"
    if zb & Z_RED_CBUFF:
        return "R_CBuff"
    if zb & Z_BLUE_CBUFF:
        return "B_CBuff"
    if zb & Z_RED_VANT:
        return "R_Vant"
    if zb & Z_BLUE_VANT:
        return "B_Vant"
    if zb & Z_RED_BASE:
        return "R_Base"
    if zb & Z_BLUE_BASE:
        return "B_Base"
    if zb & Z_PORTAL:
        return "R_Tun" if ix < 14 else "B_Tun"
    if zb & Z_HIGHLAND:
        if ix <= 11:
            return "R_High"
        if ix >= 16:
            return "B_High"
        return "MidHigh"
    if ix <= 6:
        return "R_North" if iy >= 10 else ("R_South" if iy <= 4 else "R_Back")
    if ix <= 10:
        return "R_NMid" if iy >= 10 else ("R_SMid" if iy <= 4 else "R_Mid")
    if ix <= 16:
        return "MidN" if iy >= 11 else ("MidS" if iy <= 3 else "Mid")
    if ix <= 20:
        return "B_NMid" if iy >= 10 else ("B_SMid" if iy <= 4 else "B_Mid")
    return "B_North" if iy >= 10 else ("B_South" if iy <= 4 else "B_Back")


def fmt_ego_cell(cell: int, zone_bits: np.ndarray) -> str:
    return f"({cell // H},{cell % H})[{ego_zone_name(cell, zone_bits)}]"


def fmt_world_cell(cell: int, zone_bits: np.ndarray) -> str:
    return f"({cell // H},{cell % H})[{world_zone_name(cell, zone_bits)}]"


@torch.no_grad()
def _act_squad_mixed(
    model,
    sp: np.ndarray,       # [K, 3, OBS_CH, W, H] (mutated in-place on ch 6)
    vc: np.ndarray,       # [K, 3, OBS_VEC]
    cm: np.ndarray,       # [K, 3, N_CELLS]
    sm: np.ndarray,       # [K, 3, 6]
    em: np.ndarray,       # [K, 3, 3]
    device: torch.device,
    det_mask: np.ndarray, # [K] bool: True=greedy, False=sampled(temperature)
    h_state: Optional[np.ndarray] = None,  # [K, 3, gru_dim]
    temperature: float = 0.30,
) -> Tuple[np.ndarray, np.ndarray]:
    """Exact sequential 0x0301 squad inference supporting v11 GRU + 1m fine-cell & legacy v10."""
    K = sp.shape[0]
    gdim = int(getattr(model, "gru_dim", 64))
    m_ch = int(getattr(model, "obs_ch", sp.shape[2]))
    m_vc = int(getattr(model, "obs_vec", vc.shape[2]))
    use_fine = bool(getattr(model, "use_fine_cell", False))
    use_gru = bool(getattr(model, "use_gru", False))

    env_acts_out = np.zeros((K, 3, 4), dtype=np.int32)
    h_out_arr = np.zeros((K, 3, gdim), dtype=np.float32)
    h_in_arr = h_state if (h_state is not None and h_state.shape == (K, 3, gdim)) else np.zeros((K, 3, gdim), dtype=np.float32)

    use_amp = device.type == "cuda"
    det_idx = np.flatnonzero(det_mask)
    samp_idx = np.flatnonzero(~det_mask)
    t_inv = 1.0 / max(0.05, float(temperature))

    sp[:, 1, 6, :, :] = 0.0
    sp[:, 2, 6, :, :] = 0.0

    for slot in range(3):
        cm_t = torch.from_numpy(cm[:, slot]).to(device, non_blocking=True)
        h_slot_t = torch.from_numpy(h_in_arr[:, slot]).to(device, non_blocking=True) if use_gru else None
        with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=use_amp):
            sl_sec, fl_all, sl, il, el, _, ho_t = model.forward_actor(
                torch.from_numpy(sp[:, slot, :m_ch]).to(device, non_blocking=True),
                torch.from_numpy(vc[:, slot, :m_vc]).to(device, non_blocking=True),
                cm_t,
                torch.from_numpy(sm[:, slot]).to(device, non_blocking=True),
                torch.from_numpy(em[:, slot]).to(device, non_blocking=True),
                h_in=h_slot_t,
            )
        h_out_arr[:, slot] = ho_t.float().cpu().numpy()
        a_np = np.zeros((K, 5), dtype=np.int32)
        if len(det_idx) > 0:
            di = torch.as_tensor(det_idx, device=device)
            a_sec_d = sl_sec[di].argmax(-1)
            if use_fine:
                mf_d = model.mask_fine_logits_for_sector(fl_all[di], a_sec_d, cm_t[di])
                a_fine_d = mf_d.argmax(-1)
            else:
                a_fine_d = torch.full_like(a_sec_d, -1)
            a_det = torch.stack([a_sec_d, a_fine_d, sl[di].argmax(-1), il[di].argmax(-1), el[di].argmax(-1)], dim=-1)
            a_np[det_idx] = a_det.to(torch.int32).cpu().numpy()
        if len(samp_idx) > 0:
            si = torch.as_tensor(samp_idx, device=device)
            a_sec_s = Categorical(logits=sl_sec[si] * t_inv).sample()
            if use_fine:
                mf_s = model.mask_fine_logits_for_sector(fl_all[si], a_sec_s, cm_t[si])
                a_fine_s = Categorical(logits=mf_s * t_inv).sample()
            else:
                a_fine_s = torch.full_like(a_sec_s, -1)
            a_samp = torch.stack(
                [a_sec_s, a_fine_s, Categorical(logits=sl[si]).sample(), Categorical(logits=il[si]).sample(), Categorical(logits=el[si]).sample()],
                dim=-1,
            )
            a_np[samp_idx] = a_samp.to(torch.int32).cpu().numpy()

        if use_fine:
            fine_cells = a_np[:, 1].astype(np.int32)
        else:
            is_leg_arr = np.full(K, slot == 1, dtype=bool)
            fine_cells = resolve_sectors_to_cells(a_np[:, 0], cm[:, slot], is_leg_arr, _SECTOR_TABLES)
        env_acts_out[:, slot, 0] = fine_cells
        env_acts_out[:, slot, 1] = a_np[:, 2]
        env_acts_out[:, slot, 2] = a_np[:, 3]
        env_acts_out[:, slot, 3] = a_np[:, 4]

        if slot < 2:
            alive_mask = vc[:, slot, 3] > 0.5
            cx = fine_cells // H
            cy = fine_cells % H
            for dst_slot in range(slot + 1, 3):
                for e in np.flatnonzero(alive_mask):
                    x0, y0 = int(cx[e]), int(cy[e])
                    x2_lo, x2_hi = max(0, x0 - 2), min(W, x0 + 3)
                    y2_lo, y2_hi = max(0, y0 - 2), min(H, y0 + 3)
                    sp[e, dst_slot, 6, x2_lo:x2_hi, y2_lo:y2_hi] += 0.25
                    x1_lo, x1_hi = max(0, x0 - 1), min(W, x0 + 2)
                    y1_lo, y1_hi = max(0, y0 - 1), min(H, y0 + 2)
                    sp[e, dst_slot, 6, x1_lo:x1_hi, y1_lo:y1_hi] += 0.35
                    sp[e, dst_slot, 6, x0, y0] += 0.40

    return env_acts_out, h_out_arr


def _empty_mode_accum() -> Dict[str, object]:
    return {
        "wins": 0,
        "draws": 0,
        "losses": 0,
        "ctrl_diffs": [],
        "kills_r": [],
        "kills_b": [],
        "avg_spreads": [],
        "xf_rates": [],
        "bb_rates": [],
        "heals": [],
        "pursuit_kills": [],
        "spindown_deaths": [],
        "buybacks_r": [],
        "remote_heals_r": [],
        "end_gold_r": [],
        "outpost_kills_r": [],
        "dmg_dealt_r": [],
        "dmg_taken_r": [],
        "ep_visits": [],
        "alive_steps": np.zeros(3, dtype=np.int64),
        "base_camp_steps": np.zeros(3, dtype=np.int64),
        "supply_dwell_steps": np.zeros(3, dtype=np.int64),
        "own_out_camp_steps": np.zeros(3, dtype=np.int64),
        "inf_alive_post0": np.zeros(3, dtype=np.int64),
        "ammo_starve_steps": np.zeros(3, dtype=np.int64),
        "sen_ammo_starve_steps": 0,
        "early_base_dive_steps": 0,
        "early_locked_alive_steps": 0,
        "opp_out_ctrl_steps": 0,
        "total_match_steps": 0,
        "adv_steps": 0,
        "adv_conv_steps": 0,
        "frozen_steps": np.zeros(3, dtype=np.int64),
        "active_combat_steps": np.zeros(3, dtype=np.int64),
        "slot_tgt_visit": np.zeros((3, N_CELLS), dtype=np.float64),
        "pos_visit_all": np.zeros(N_CELLS, dtype=np.float64),
        "pos_visit_open30": np.zeros(N_CELLS, dtype=np.float64),
        "low_hp_total": 0,
        "low_hp_safe": 0,
        "low_hp_heal_tgt": 0,
        "pp_inf_total": 0,
        "pp_inf_fwd": 0,
        "open30_spread_sum": 0.0,
        "open30_spread_cnt": 0,
        "combat_spread_sum": 0.0,
        "combat_spread_cnt": 0,
    }


def _finalize_mode_stats(acc: Dict[str, object], zone_bits: np.ndarray) -> Dict[str, object]:
    wins = int(acc["wins"])  # type: ignore[arg-type]
    draws = int(acc["draws"])  # type: ignore[arg-type]
    losses = int(acc["losses"])  # type: ignore[arg-type]
    tot_eps = max(1, wins + draws + losses)

    alive_s: np.ndarray = acc["alive_steps"]  # type: ignore[assignment]
    alive_den = np.maximum(1, alive_s)
    inf_den = np.maximum(1, acc["inf_alive_post0"])  # type: ignore[arg-type]

    base_camp_pct = [round(100.0 * float(acc["base_camp_steps"][k]) / float(alive_den[k]), 1) for k in range(3)]  # type: ignore[index]
    supply_dwell_pct = [round(100.0 * float(acc["supply_dwell_steps"][k]) / float(alive_den[k]), 1) for k in range(3)]  # type: ignore[index]
    own_out_camp_pct = [round(100.0 * float(acc["own_out_camp_steps"][k]) / float(alive_den[k]), 1) for k in range(3)]  # type: ignore[index]
    ammo_starve_pct = [round(100.0 * float(acc["ammo_starve_steps"][k]) / float(inf_den[k]), 1) for k in (1, 2)]  # type: ignore[index]
    frozen_pct = [round(100.0 * float(acc["frozen_steps"][k]) / float(alive_den[k]), 1) for k in range(3)]  # type: ignore[index]
    active_combat_pct = [round(100.0 * float(acc["active_combat_steps"][k]) / float(alive_den[k]), 1) for k in range(3)]  # type: ignore[index]

    slot_tgt: np.ndarray = acc["slot_tgt_visit"]  # type: ignore[assignment]
    top_targets: Dict[str, List[str]] = {}
    for k, name in enumerate(SLOT_NAMES):
        tot_k = max(1.0, float(slot_tgt[k].sum()))
        top_idx = np.argsort(slot_tgt[k])[::-1][:4]
        top_targets[name] = [
            f"{fmt_ego_cell(int(c), zone_bits)}:{100.0 * float(slot_tgt[k, c]) / tot_k:.1f}%"
            for c in top_idx
            if slot_tgt[k, c] > 0
        ]

    avg_spread = float(np.mean(acc["avg_spreads"])) if acc["avg_spreads"] else 0.0  # type: ignore[arg-type]
    open_cnt = int(acc["open30_spread_cnt"])  # type: ignore[arg-type]
    open_spread = float(acc["open30_spread_sum"]) / open_cnt if open_cnt > 0 else 0.0  # type: ignore[arg-type]
    cmb_cnt = int(acc["combat_spread_cnt"])  # type: ignore[arg-type]
    cmb_spread = float(acc["combat_spread_sum"]) / cmb_cnt if cmb_cnt > 0 else avg_spread  # type: ignore[arg-type]

    ep_visits: List[np.ndarray] = acc["ep_visits"]  # type: ignore[assignment]
    mean_visit = (
        np.mean(ep_visits, axis=0).astype(np.float64)
        if ep_visits
        else np.maximum(acc["pos_visit_all"], 0.0)  # type: ignore[arg-type]
    )
    if mean_visit.sum() <= 0:
        mean_visit = np.full(N_CELLS, 1.0 / N_CELLS, dtype=np.float64)
    open_visit = np.asarray(acc["pos_visit_open30"], dtype=np.float64)
    if open_visit.sum() <= 0:
        open_visit = mean_visit.copy()

    lht = int(acc["low_hp_total"])  # type: ignore[arg-type]
    mean_kr = float(np.mean(acc["kills_r"])) if acc["kills_r"] else 0.0  # type: ignore[arg-type]
    mean_kb = float(np.mean(acc["kills_b"])) if acc["kills_b"] else 0.0  # type: ignore[arg-type]
    mean_dd = float(np.mean(acc["dmg_dealt_r"])) if acc["dmg_dealt_r"] else 0.0  # type: ignore[arg-type]
    mean_dt = float(np.mean(acc["dmg_taken_r"])) if acc["dmg_taken_r"] else 0.0  # type: ignore[arg-type]
    kd_ratio = mean_kr / max(0.5, mean_kb)
    dmg_trade = mean_dd / max(1.0, mean_dt)
    return {
        "episodes": wins + draws + losses,
        "wins": wins,
        "draws": draws,
        "losses": losses,
        "winrate": wins / tot_eps,
        "drawrate": draws / tot_eps,
        "ctrl_diff": float(np.mean(acc["ctrl_diffs"])) if acc["ctrl_diffs"] else 0.0,  # type: ignore[arg-type]
        "kills_r": mean_kr,
        "kills_b": mean_kb,
        "kd_ratio": round(kd_ratio, 3),
        "dmg_dealt_r": round(mean_dd, 1),
        "dmg_taken_r": round(mean_dt, 1),
        "dmg_trade_ratio": round(dmg_trade, 3),
        "adv_obj_conv_pct": round(100.0 * float(acc["adv_conv_steps"]) / max(1.0, float(acc["adv_steps"])), 1),  # type: ignore[arg-type]
        "own_out_camp_pct": own_out_camp_pct,
        "avg_spread_m": avg_spread,
        "opening_30s_spread_m": open_spread,
        "opening_30s_steps": open_cnt,
        "combat_spread_m": cmb_spread,
        "crossfire_rate": float(np.mean(acc["xf_rates"])) if acc["xf_rates"] else 0.0,  # type: ignore[arg-type]
        "bodyblock_rate": float(np.mean(acc["bb_rates"])) if acc["bb_rates"] else 0.0,  # type: ignore[arg-type]
        "low_hp_heals": float(np.mean(acc["heals"])) if acc["heals"] else 0.0,  # type: ignore[arg-type]
        "pursuit_kills_r": float(np.mean(acc["pursuit_kills"])) if acc["pursuit_kills"] else 0.0,  # type: ignore[arg-type]
        "spindown_deaths_r": float(np.mean(acc["spindown_deaths"])) if acc["spindown_deaths"] else 0.0,  # type: ignore[arg-type]
        "buybacks_r": float(np.mean(acc["buybacks_r"])) if acc["buybacks_r"] else 0.0,  # type: ignore[arg-type]
        "remote_heals_r": float(np.mean(acc["remote_heals_r"])) if acc["remote_heals_r"] else 0.0,  # type: ignore[arg-type]
        "end_gold_r": float(np.mean(acc["end_gold_r"])) if acc["end_gold_r"] else 0.0,  # type: ignore[arg-type]
        "outpost_kills_r": float(np.mean(acc["outpost_kills_r"])) if acc["outpost_kills_r"] else 0.0,  # type: ignore[arg-type]
        "sen_ammo_starve_pct": round(100.0 * float(acc["sen_ammo_starve_steps"]) / float(alive_den[0]), 1),  # type: ignore[arg-type]
        "early_base_dive_pct": round(100.0 * float(acc["early_base_dive_steps"]) / max(1.0, float(acc["early_locked_alive_steps"])), 1),  # type: ignore[arg-type]
        "opp_out_ctrl_pct": round(100.0 * float(acc["opp_out_ctrl_steps"]) / max(1.0, float(acc["total_match_steps"])), 1),  # type: ignore[arg-type]
        "low_hp_safe_pct": 100.0 * float(acc["low_hp_safe"]) / max(1, lht),  # type: ignore[arg-type]
        "low_hp_heal_tgt_pct": 100.0 * float(acc["low_hp_heal_tgt"]) / max(1, lht),  # type: ignore[arg-type]
        "pp_inf_fwd_pct": 100.0 * float(acc["pp_inf_fwd"]) / max(1, int(acc["pp_inf_total"])),  # type: ignore[arg-type]
        "low_hp_steps": lht,
        "base_camp_pct": base_camp_pct,
        "supply_dwell_pct": supply_dwell_pct,
        "ammo_starve_pct": ammo_starve_pct,
        "frozen_pct": frozen_pct,
        "active_combat_pct": active_combat_pct,
        "role_jsd": {
            "S-L": round(js_divergence(slot_tgt[0], slot_tgt[1]), 3),
            "L-T": round(js_divergence(slot_tgt[1], slot_tgt[2]), 3),
            "S-T": round(js_divergence(slot_tgt[0], slot_tgt[2]), 3),
        },
        "top_targets": top_targets,
        "visit_all": mean_visit,
        "visit_open30": open_visit,
    }


def _active_objective_mask(t_now: float, vc_slot: np.ndarray) -> int:
    """Bitmask of RMUC zones considered active objectives for Red at current match state."""
    own_out_own = float(vc_slot[34]) > 0.0
    opp_out_own = float(vc_slot[35]) > 0.0
    opp_out_hp = float(vc_slot[33]) * 1000.0
    opp_armor_open = float(vc_slot[41]) > 0.5
    mask = Z_RED_OUT | Z_RED_CBUFF | Z_BLUE_OUT | Z_BLUE_CBUFF
    if not own_out_own:
        mask |= Z_RED_FORT
    if (t_now >= 180.0 and opp_out_own and not opp_armor_open) or (opp_out_hp <= 0.0 and opp_out_own):
        mask |= Z_BLUE_FORT
    if opp_armor_open or (opp_out_hp <= 0.0 and opp_out_own):
        mask |= Z_BLUE_BASE
    return mask


def _pairwise_alive_spread(cv_row: np.ndarray, team_offset: int = 0) -> Optional[float]:
    coords: List[Tuple[float, float]] = []
    for k in range(3):
        b = (team_offset + k) * 11
        if float(cv_row[b + 6]) > 0.5:
            coords.append((float(cv_row[b + 0]) * 28.0, float(cv_row[b + 1]) * 15.0))
    if len(coords) < 2:
        return None
    s = 0.0
    n = 0
    for i in range(len(coords)):
        for j in range(i + 1, len(coords)):
            s += math.hypot(coords[i][0] - coords[j][0], coords[i][1] - coords[j][1])
            n += 1
    return s / n


@torch.no_grad()
def audit_checkpoint_vs_scripted(
    model,
    device: torch.device,
    episodes: int,
    temp: float,
    seed: int,
    zone_bits: np.ndarray,
) -> Dict[str, Dict[str, object]]:
    """Run both sampled(temp) and greedy(det) full 420s official matches vs Scripted 4-style in one batched pass."""
    accs = {"sampled": _empty_mode_accum(), "greedy": _empty_mode_accum()}
    rem = int(episodes)
    chunk_idx = 0

    while rem > 0:
        c_eps = min(24, rem)
        E = 2 * c_eps  # [0..c_eps-1] sampled, [c_eps..2*c_eps-1] greedy
        env = SpatialVecEnvV10(num_envs=E, seed=seed + chunk_idx * 1009)
        modes = np.ones(E, dtype=np.int32)
        bstyles = np.concatenate(
            [(np.arange(c_eps, dtype=np.int32) + chunk_idx * 24) % 4] * 2
        )
        env.reset(modes, bstyles)

        det_mask_all = np.zeros(E, dtype=bool)
        det_mask_all[c_eps:] = True
        ubr = np.zeros(E, dtype=np.int32)
        active = np.ones(E, dtype=bool)
        last_tgt = np.full((E, 3), -1, dtype=np.int32)
        streak = np.zeros((E, 3), dtype=np.int32)
        ra_full = np.zeros((E, 3, 4), dtype=np.int32)
        gdim = int(getattr(model, "gru_dim", 64))
        h_all = np.zeros((E, 3, gdim), dtype=np.float32)

        for st in range(290):
            act_ids = np.flatnonzero(active)
            if len(act_ids) == 0:
                break
            sp, vc, cv, cm, sm, em = env.get_red_obs()
            ra_sub, h_sub = _act_squad_mixed(
                model,
                sp[act_ids],
                vc[act_ids],
                cm[act_ids],
                sm[act_ids],
                em[act_ids],
                device,
                det_mask=det_mask_all[act_ids],
                h_state=h_all[act_ids],
                temperature=temp,
            )
            ra_full[act_ids] = ra_sub
            h_all[act_ids] = h_sub

            # Vectorized current ego cell extraction for active envs
            cur_cells_sub = sp[act_ids, :, 3].reshape(len(act_ids), 3, N_CELLS).argmax(axis=-1)

            for local_i, e in enumerate(act_ids):
                mk = "greedy" if det_mask_all[e] else "sampled"
                acc = accs[mk]
                t_now = float(vc[e, 0, 28]) * 420.0
                obj_mask = _active_objective_mask(t_now, vc[e, 0])
                opp_out_alive_e = float(vc[e, 0, 33]) > 0.001
                opp_out_mine_e = float(vc[e, 0, 35]) > 0.0
                opp_base_locked_e = opp_out_alive_e or (not opp_out_mine_e)
                acc["total_match_steps"] += 1  # type: ignore[operator]
                if opp_out_mine_e:
                    acc["opp_out_ctrl_steps"] += 1  # type: ignore[operator]

                # Track Combat-to-Macro conversion during Red man-advantage (own active > opp alive)!
                r_act_cnt = sum(1 for j in range(3) if float(cv[e, j * 11 + 6]) > 0.5 and float(cv[e, j * 11 + 7]) < 0.5)
                b_al_cnt = sum(1 for j in range(3) if float(cv[e, (3 + j) * 11 + 6]) > 0.5)
                if r_act_cnt > b_al_cnt:
                    acc["adv_steps"] += 1  # type: ignore[operator]
                    own_out_mine_e = float(vc[e, 0, 34]) > 0.0
                    any_on_opp_obj = any(
                        float(vc[e, j, 3]) > 0.5
                        and float(vc[e, j, 4]) < 0.5
                        and (int(zone_bits[int(cur_cells_sub[local_i, j])]) & (Z_BLUE_OUT | Z_BLUE_CBUFF | Z_BLUE_FORT | Z_BLUE_BASE)) != 0
                        for j in range(3)
                    )
                    if (own_out_mine_e and opp_out_mine_e) or any_on_opp_obj:
                        acc["adv_conv_steps"] += 1  # type: ignore[operator]

                any_combat = False
                for k in range(3):
                    alive = float(vc[e, k, 3]) > 0.5
                    if not alive:
                        streak[e, k] = 0
                        last_tgt[e, k] = -1
                        continue
                    weakened = float(vc[e, k, 4]) > 0.5
                    hp_frac = float(vc[e, k, 0])
                    ammo_val = float(vc[e, k, 1]) * AMMO_MAX[k]
                    cur_c = int(cur_cells_sub[local_i, k])
                    tgt_c = int(ra_sub[local_i, k, 0])
                    zb_cur = int(zone_bits[cur_c])

                    acc["alive_steps"][k] += 1  # type: ignore[index]
                    acc["slot_tgt_visit"][k, tgt_c] += 1.0  # type: ignore[index]
                    acc["pos_visit_all"][cur_c] += 1.0  # type: ignore[index]
                    if t_now <= 30.0:
                        acc["pos_visit_open30"][cur_c] += 1.0  # type: ignore[index]

                    if (zb_cur & Z_RED_BASE) != 0 and hp_frac < 0.45:
                        acc["base_camp_steps"][k] += 1  # type: ignore[index]
                    if (zb_cur & Z_RED_SUP) != 0:
                        acc["supply_dwell_steps"][k] += 1  # type: ignore[index]
                    if (zb_cur & Z_RED_OUT) != 0 and not weakened:
                        acc["own_out_camp_steps"][k] += 1  # type: ignore[index]
                    if k > 0 and t_now >= 1.5:
                        acc["inf_alive_post0"][k] += 1  # type: ignore[index]
                        if ammo_val < 5.0:
                            acc["ammo_starve_steps"][k] += 1  # type: ignore[index]
                    elif k == 0 and t_now >= 1.5 and ammo_val < 5.0:
                        acc["sen_ammo_starve_steps"] += 1  # type: ignore[operator]
                    if opp_base_locked_e and not weakened:
                        acc["early_locked_alive_steps"] += 1  # type: ignore[operator]
                        if (cur_c // H) >= 21:
                            acc["early_base_dive_steps"] += 1  # type: ignore[operator]
                    if (zb_cur & (Z_RED_SUP | Z_RED_BASE)) == 0 and not weakened:
                        acc["active_combat_steps"][k] += 1  # type: ignore[index]

                    if tgt_c == last_tgt[e, k]:
                        streak[e, k] += 1
                    else:
                        streak[e, k] = 1
                        last_tgt[e, k] = tgt_c
                    holding_obj = (zb_cur & obj_mask) != 0
                    if streak[e, k] > 25 and not holding_obj:
                        acc["frozen_steps"][k] += 1  # type: ignore[index]

                    if not weakened and hp_frac < 0.38:
                        acc["low_hp_total"] += 1  # type: ignore[operator]
                        tx, ty = tgt_c // H, tgt_c % H
                        is_heal = float(sp[e, k, 12, tx, ty]) >= 0.45
                        is_safe_cover = float(sp[e, k, 9, tx, ty]) < 0.05
                        if is_heal or is_safe_cover:
                            acc["low_hp_safe"] += 1  # type: ignore[operator]
                        if is_heal:
                            acc["low_hp_heal_tgt"] += 1  # type: ignore[operator]
                    if k > 0 and not weakened and vc.shape[-1] >= 72 and float(vc[e, k, 67]) >= 0.30:
                        acc["pp_inf_total"] += 1  # type: ignore[operator]
                        if (tgt_c // H) >= 14:
                            acc["pp_inf_fwd"] += 1  # type: ignore[operator]

                    if float(cv[e, k * 11 + 10]) > 0.5:
                        any_combat = True

                sp_val = _pairwise_alive_spread(cv[e], team_offset=0)
                if sp_val is not None:
                    if 5.0 <= t_now <= 30.0:
                        acc["open30_spread_sum"] += sp_val  # type: ignore[operator]
                        acc["open30_spread_cnt"] += 1  # type: ignore[operator]
                    if any_combat:
                        acc["combat_spread_sum"] += sp_val  # type: ignore[operator]
                        acc["combat_spread_cnt"] += 1  # type: ignore[operator]

            _, dones, ep_stats, ep_visit = env.step(ra_full, None, ubr, modes, (bstyles + st + 1) % 4)
            for e in act_ids:
                if not dones[e]:
                    continue
                mk = "greedy" if det_mask_all[e] else "sampled"
                acc = accs[mk]
                s = ep_stats[e]
                w = int(round(float(s[1])))
                if w == 0:
                    acc["wins"] += 1  # type: ignore[operator]
                elif w == 1:
                    acc["losses"] += 1  # type: ignore[operator]
                else:
                    acc["draws"] += 1  # type: ignore[operator]
                acc["ctrl_diffs"].append(float(s[2]))  # type: ignore[attr-defined]
                acc["kills_r"].append(float(s[3]))  # type: ignore[attr-defined]
                acc["kills_b"].append(float(s[4]))  # type: ignore[attr-defined]
                acc["avg_spreads"].append(float(s[5]))  # type: ignore[attr-defined]
                acc["xf_rates"].append(float(s[6]))  # type: ignore[attr-defined]
                acc["bb_rates"].append(float(s[7]))  # type: ignore[attr-defined]
                acc["heals"].append(float(s[8]))  # type: ignore[attr-defined]
                acc["pursuit_kills"].append(float(s[10]) if len(s) > 10 else 0.0)  # type: ignore[attr-defined]
                acc["spindown_deaths"].append(float(s[11]) if len(s) > 11 else 0.0)  # type: ignore[attr-defined]
                acc["buybacks_r"].append(float(s[12]) if len(s) > 12 else 0.0)  # type: ignore[attr-defined]
                acc["remote_heals_r"].append(float(s[13]) if len(s) > 13 else 0.0)  # type: ignore[attr-defined]
                acc["end_gold_r"].append(float(s[14]) if len(s) > 14 else 0.0)  # type: ignore[attr-defined]
                acc["outpost_kills_r"].append(float(s[15]) if len(s) > 15 else 0.0)  # type: ignore[attr-defined]
                acc["dmg_dealt_r"].append(float(s[16]) if len(s) > 16 else 0.0)  # type: ignore[attr-defined]
                acc["dmg_taken_r"].append(float(s[17]) if len(s) > 17 else 0.0)  # type: ignore[attr-defined]
                acc["ep_visits"].append(ep_visit[e].copy())  # type: ignore[attr-defined]
                h_all[e] = 0.0
                active[e] = False

        env.close()
        rem -= c_eps
        chunk_idx += 1

    return {
        "sampled": _finalize_mode_stats(accs["sampled"], zone_bits),
        "greedy": _finalize_mode_stats(accs["greedy"], zone_bits),
    }


def _gate_hi(val: float, warn_th: float, fail_th: float) -> str:
    if val > fail_th:
        return "FAIL"
    if val > warn_th:
        return "WARN"
    return "PASS"


def _gate_lo(val: float, warn_th: float, fail_th: float) -> str:
    if val < fail_th:
        return "FAIL"
    if val < warn_th:
        return "WARN"
    return "PASS"


def _worst_status(*statuses: str) -> str:
    if "FAIL" in statuses:
        return "FAIL"
    if "WARN" in statuses:
        return "WARN"
    return "PASS"


def evaluate_health_gates(res: Dict[str, Dict[str, object]]) -> Dict[str, Dict[str, object]]:
    """Evaluate the 8 Anti-Exploit & Fight-Macro Balance Health Checks across both sampled & greedy modes."""
    s = res["sampled"]
    g = res["greedy"]

    gates = {
        "base_camp_pct": {
            "desc": "HP<45% in OwnBase",
            "rule": ">15% FAIL",
            "s_status": _gate_hi(max(s["base_camp_pct"]), 6.0, 15.0),  # type: ignore[arg-type]
            "g_status": _gate_hi(max(g["base_camp_pct"]), 6.0, 15.0),  # type: ignore[arg-type]
        },
        "supply_dwell_pct": {
            "desc": "Dwell in OwnSup",
            "rule": ">35% FAIL",
            "s_status": _gate_hi(max(s["supply_dwell_pct"]), 22.0, 35.0),  # type: ignore[arg-type]
            "g_status": _gate_hi(max(g["supply_dwell_pct"]), 22.0, 35.0),  # type: ignore[arg-type]
        },
        "own_out_camp_pct": {
            "desc": "Anchor OwnOutpost (info)",
            "rule": "info only (valid tactic if survives focus)",
            "s_status": _gate_hi(max(s["own_out_camp_pct"]), 45.0, 99.0),  # type: ignore[arg-type]
            "g_status": _gate_hi(max(g["own_out_camp_pct"]), 45.0, 99.0),  # type: ignore[arg-type]
        },
        "ammo_starve_pct": {
            "desc": "Infantry ammo<5",
            "rule": ">15% FAIL",
            "s_status": _gate_hi(max(s["ammo_starve_pct"]), 5.0, 15.0),  # type: ignore[arg-type]
            "g_status": _gate_hi(max(g["ammo_starve_pct"]), 5.0, 15.0),  # type: ignore[arg-type]
        },
        "frozen_pct": {
            "desc": ">25st same non-obj",
            "rule": ">20% FAIL",
            "s_status": _gate_hi(max(s["frozen_pct"]), 8.0, 20.0),  # type: ignore[arg-type]
            "g_status": _gate_hi(max(g["frozen_pct"]), 8.0, 20.0),  # type: ignore[arg-type]
        },
        "active_combat_pct": {
            "desc": "Outside home Sup/Base",
            "rule": "<40% FAIL",
            "s_status": _gate_lo(min(s["active_combat_pct"]), 60.0, 40.0),  # type: ignore[arg-type]
            "g_status": _gate_lo(min(g["active_combat_pct"]), 60.0, 40.0),  # type: ignore[arg-type]
        },
        "fight_kd_ratio": {
            "desc": "Gunfight K/D ratio",
            "rule": "<0.85 FAIL",
            "s_status": _gate_lo(float(s["kd_ratio"]), 1.00, 0.85),  # type: ignore[arg-type]
            "g_status": _gate_lo(float(g["kd_ratio"]), 1.00, 0.85),  # type: ignore[arg-type]
        },
        "dmg_trade_ratio": {
            "desc": "Robot DmgDealt/Taken",
            "rule": "<0.85 FAIL",
            "s_status": _gate_lo(float(s["dmg_trade_ratio"]), 1.00, 0.85),  # type: ignore[arg-type]
            "g_status": _gate_lo(float(g["dmg_trade_ratio"]), 1.00, 0.85),  # type: ignore[arg-type]
        },
    }
    for info in gates.values():
        info["status"] = _worst_status(str(info["s_status"]), str(info["g_status"]))
    overall = _worst_status(*(str(v["status"]) for v in gates.values()))
    gates["_overall"] = {"status": overall}
    return gates


@torch.no_grad()
def audit_pairwise_matchup(
    model_r,
    model_b,
    device: torch.device,
    episodes: int,
    deterministic: bool,
    temp: float,
    seed: int,
) -> Dict[str, float]:
    """Run head-to-head Row(Red) vs Col(Blue) full 420s matches and compute winrate, Spatial JSD, & Formation Diff."""
    wins = draws = losses = 0
    ctrl_diffs: List[float] = []
    kills_r: List[float] = []
    kills_b: List[float] = []
    dmg_dealt: List[float] = []
    dmg_taken: List[float] = []
    stalemates = 0
    r_visit_all = np.zeros(N_CELLS, dtype=np.float64)
    b_visit_all = np.zeros(N_CELLS, dtype=np.float64)
    r_visit_open = np.zeros(N_CELLS, dtype=np.float64)
    b_visit_open = np.zeros(N_CELLS, dtype=np.float64)
    form_diff_sum = 0.0
    form_diff_cnt = 0
    open_form_diff_sum = 0.0
    open_form_diff_cnt = 0

    rem = int(episodes)
    chunk_idx = 0
    while rem > 0:
        E = min(24, rem)
        env = SpatialVecEnvV10(num_envs=E, seed=seed + chunk_idx * 997)
        modes = np.ones(E, dtype=np.int32)
        bstyles = np.zeros(E, dtype=np.int32)
        env.reset(modes, bstyles)

        det_mask = np.full(E, deterministic, dtype=bool)
        ubr = np.ones(E, dtype=np.int32)
        active = np.ones(E, dtype=bool)
        ra_full = np.zeros((E, 3, 4), dtype=np.int32)
        ba_full = np.zeros((E, 3, 4), dtype=np.int32)
        hr = np.zeros((E, 3, int(getattr(model_r, "gru_dim", 64))), dtype=np.float32)
        hb = np.zeros((E, 3, int(getattr(model_b, "gru_dim", 64))), dtype=np.float32)

        for st in range(290):
            act_ids = np.flatnonzero(active)
            if len(act_ids) == 0:
                break
            rsp, rvc, rcv, rcm, rsm, rem_m = env.get_red_obs()
            bsp, bvc, bcm, bsm, bem = env.get_blue_obs()

            ra_sub, hr_sub = _act_squad_mixed(
                model_r,
                rsp[act_ids],
                rvc[act_ids],
                rcm[act_ids],
                rsm[act_ids],
                rem_m[act_ids],
                device,
                det_mask=det_mask[act_ids],
                h_state=hr[act_ids],
                temperature=temp,
            )
            ba_sub, hb_sub = _act_squad_mixed(
                model_b,
                bsp[act_ids],
                bvc[act_ids],
                bcm[act_ids],
                bsm[act_ids],
                bem[act_ids],
                device,
                det_mask=det_mask[act_ids],
                h_state=hb[act_ids],
                temperature=temp,
            )
            ra_full[act_ids] = ra_sub
            ba_full[act_ids] = ba_sub
            hr[act_ids] = hr_sub
            hb[act_ids] = hb_sub

            # Ego cells directly from spatial ch3 (already canonical ego for each team!)
            r_cells = rsp[act_ids, :, 3].reshape(len(act_ids), 3, N_CELLS).argmax(axis=-1)
            b_cells = bsp[act_ids, :, 3].reshape(len(act_ids), 3, N_CELLS).argmax(axis=-1)

            for li, e in enumerate(act_ids):
                t_now = float(rvc[e, 0, 28]) * 420.0
                for k in range(3):
                    r_al = float(rvc[e, k, 3]) > 0.5
                    b_al = float(bvc[e, k, 3]) > 0.5
                    if r_al:
                        rc = int(r_cells[li, k])
                        r_visit_all[rc] += 1.0
                        if t_now <= 30.0:
                            r_visit_open[rc] += 1.0
                    if b_al:
                        bc = int(b_cells[li, k])
                        b_visit_all[bc] += 1.0
                        if t_now <= 30.0:
                            b_visit_open[bc] += 1.0
                    # Formation Difference: L2 distance between Red ego pos and Blue ego pos
                    if r_al and b_al and t_now >= 5.0:
                        rb = k * 11
                        bb = (3 + k) * 11
                        rx = float(rcv[e, rb + 0]) * 28.0
                        ry = float(rcv[e, rb + 1]) * 15.0
                        bx_ego = 28.0 - float(rcv[e, bb + 0]) * 28.0
                        by_ego = 15.0 - float(rcv[e, bb + 1]) * 15.0
                        d = math.hypot(rx - bx_ego, ry - by_ego)
                        form_diff_sum += d
                        form_diff_cnt += 1
                        if t_now <= 30.0:
                            open_form_diff_sum += d
                            open_form_diff_cnt += 1

            _, dones, ep_stats, _ = env.step(ra_full, ba_full, ubr, modes, bstyles)
            for e in act_ids:
                if not dones[e]:
                    continue
                s = ep_stats[e]
                w = int(round(float(s[1])))
                if w == 0:
                    wins += 1
                elif w == 1:
                    losses += 1
                else:
                    draws += 1
                ctrl_diffs.append(float(s[2]))
                kills_r.append(float(s[3]))
                kills_b.append(float(s[4]))
                dmg_dealt.append(float(s[16]) if len(s) > 16 else 0.0)
                dmg_taken.append(float(s[17]) if len(s) > 17 else 0.0)
                if w < 0 or abs(float(s[2])) < 20.0:
                    stalemates += 1
                active[e] = False

        env.close()
        rem -= E
        chunk_idx += 1

    tot = max(1, wins + draws + losses)
    jsd_all = js_divergence(r_visit_all, b_visit_all)
    jsd_open = (
        js_divergence(r_visit_open, b_visit_open)
        if (r_visit_open.sum() > 0 and b_visit_open.sum() > 0)
        else jsd_all
    )
    form_diff = form_diff_sum / max(1, form_diff_cnt)
    open_form_diff = open_form_diff_sum / max(1, open_form_diff_cnt)
    mean_kr = float(np.mean(kills_r)) if kills_r else 0.0
    mean_kb = float(np.mean(kills_b)) if kills_b else 0.0
    mean_dd = float(np.mean(dmg_dealt)) if dmg_dealt else 0.0
    mean_dt = float(np.mean(dmg_taken)) if dmg_taken else 0.0
    return {
        "winrate": wins / tot,
        "drawrate": draws / tot,
        "stalemate_rate": stalemates / tot,
        "ctrl_diff": float(np.mean(ctrl_diffs)) if ctrl_diffs else 0.0,
        "kills_r": mean_kr,
        "kills_b": mean_kb,
        "kd_ratio": mean_kr / max(0.5, mean_kb),
        "dmg_trade_ratio": mean_dd / max(1.0, mean_dt),
        "jsd_all": jsd_all,
        "jsd_open30": jsd_open,
        "form_diff_m": form_diff,
        "open_form_diff_m": open_form_diff,
    }


def _fmt_robot_line(
    rs: np.ndarray,
    weakened_flags: List[bool],
    targets_world: List[int],
    team_id: int,
    zone_bits: np.ndarray,
    t_val: float,
) -> str:
    own_base_bit = Z_RED_BASE if team_id == 0 else Z_BLUE_BASE
    parts: List[str] = []
    for k in range(3):
        idx = team_id * 3 + k
        hp = float(rs[idx, 3])
        ammo = float(rs[idx, 4])
        alive = float(rs[idx, 5]) > 0.5
        cell = int(round(float(rs[idx, 6])))
        kills = int(round(float(rs[idx, 7])))
        short = SLOT_SHORT[k]
        if not alive:
            parts.append(f"{short}:DEAD(K{kills})")
            continue
        hp_max = int(HP_MAX[k])
        zb = int(zone_bits[cell])
        flags = ""
        if weakened_flags[k]:
            flags += "W"
        if (zb & own_base_bit) != 0 and (hp / HP_MAX[k]) < 0.45:
            flags += "!CAMP"
        if k > 0 and t_val >= 1.5 and ammo < 5.0:
            flags += "!0A"
        tgt_w = targets_world[k]
        parts.append(
            f"{short}@{fmt_world_cell(cell, zone_bits)}{flags} "
            f"HP:{int(round(hp)):3d}/{hp_max} A:{int(round(ammo)):3d} "
            f"->{fmt_world_cell(tgt_w, zone_bits)} K{kills}"
        )
    return " | ".join(parts)


@torch.no_grad()
def run_storyboard(
    name_r: str,
    model_r,
    name_b: str,
    model_b,
    device: torch.device,
    seed: int,
    zone_bits: np.ndarray,
) -> None:
    """Run 1 full greedy 420s official match from t=0 and print milestone play-by-play snapshots."""
    use_blue_rl = model_b is not None
    env = SpatialVecEnvV10(num_envs=1, seed=seed)
    modes = np.array([1], dtype=np.int32)
    bstyles = np.array([0], dtype=np.int32)

    # Guarantee an official t=0.0 start (bypass the 20% midgame snapshot curriculum)
    for _ in range(32):
        env.reset(modes, bstyles)
        _, vc0, _, _, _, _ = env.get_red_obs()
        if float(vc0[0, 0, 28]) < 0.005:
            break

    milestones = [0.0, 6.0, 15.0, 30.0, 60.0, 120.0, 180.0, 240.0, 300.0, 360.0]
    next_ms = 0
    ubr = np.array([1 if use_blue_rl else 0], dtype=np.int32)
    det1 = np.array([True], dtype=bool)
    ctrl_r_est = 0.0
    ctrl_b_est = 0.0
    last_snap: Optional[Tuple[float, np.ndarray, np.ndarray, List[int], List[int]]] = None

    print(f"\n=== Play-by-Play Greedy Storyboard: RED={name_r} vs BLUE={name_b} (420s Official Match) ===")
    hr = np.zeros((1, 3, int(getattr(model_r, "gru_dim", 64))), dtype=np.float32)
    hb = np.zeros((1, 3, int(getattr(model_b, "gru_dim", 64))) if use_blue_rl else (1, 3, 64), dtype=np.float32)

    for st in range(290):
        rsp, rvc, rcv, rcm, rsm, rem_m = env.get_red_obs()
        ra, hr = _act_squad_mixed(model_r, rsp, rvc, rcm, rsm, rem_m, device, det_mask=det1, h_state=hr, temperature=0.30)

        if use_blue_rl:
            bsp, bvc, bcm, bsm, bem = env.get_blue_obs()
            ba, hb = _act_squad_mixed(model_b, bsp, bvc, bcm, bsm, bem, device, det_mask=det1, h_state=hb, temperature=0.30)
            b_tgts_world = [mirror_cell(int(ba[0, k, 0])) for k in range(3)]
        else:
            ba = None
            sc_b = env.get_scripted_acts(1, bstyles)
            b_tgts_world = [mirror_cell(int(sc_b[0, k, 0])) for k in range(3)]

        r_tgts_world = [int(ra[0, k, 0]) for k in range(3)]
        t_now = float(rvc[0, 0, 28]) * 420.0
        rs = env.get_robot_states(0)
        cv_copy = rcv[0].copy()
        last_snap = (t_now, rs.copy(), cv_copy, r_tgts_world, b_tgts_world)

        def _print_snap(
            label: str,
            t_val: float,
            rs_v: np.ndarray,
            cv_v: np.ndarray,
            rt: List[int],
            bt: List[int],
            exact_cd: Optional[float] = None,
            exact_k: Optional[Tuple[int, int]] = None,
        ) -> None:
            r_out_hp = int(round(float(cv_v[71]) * 1000.0))
            b_out_hp = int(round(float(cv_v[72]) * 1000.0))
            r_out_o = "R" if float(cv_v[73]) > 0 else "B"
            b_out_o = "R" if float(cv_v[74]) > 0 else "B"
            r_base_hp = float(cv_v[77]) * 10000.0
            b_base_hp = float(cv_v[78]) * 10000.0
            r_open = " OPEN" if float(cv_v[79]) > 0.5 else ""
            b_open = " OPEN" if float(cv_v[80]) > 0.5 else ""
            r_gold = int(round(float(cv_v[69]) * 1000.0))
            b_gold = int(round(float(cv_v[70]) * 1000.0))
            if exact_k is not None:
                kr, kb = exact_k
            else:
                kr = int(round(float(rs_v[0:3, 7].sum())))
                kb = int(round(float(rs_v[3:6, 7].sum())))
            if exact_cd is not None:
                cd_val = exact_cd
            elif abs(float(cv_v[68])) < 0.99:
                cd_val = float(cv_v[68]) * 150.0
            else:
                cd_val = ctrl_r_est - ctrl_b_est
            r_wk = [float(cv_v[k * 11 + 7]) > 0.5 for k in range(3)]
            b_wk = [float(cv_v[(3 + k) * 11 + 7]) > 0.5 for k in range(3)]
            print(
                f"[{label:6s}] Ctrl={cd_val:+6.1f} (R~{ctrl_r_est:4.0f}/B~{ctrl_b_est:4.0f}) | K:{kr}-{kb} "
                f"| Out:R{r_out_hp:4d}({r_out_o}) B{b_out_hp:4d}({b_out_o}) "
                f"| Base:R{r_base_hp/1000:.1f}k{r_open} B{b_base_hp/1000:.1f}k{b_open} | Gold:{r_gold}/{b_gold}"
            )
            print(f"  RED : {_fmt_robot_line(rs_v, r_wk, rt, 0, zone_bits, t_val)}")
            print(f"  BLUE: {_fmt_robot_line(rs_v, b_wk, bt, 1, zone_bits, t_val)}")

        while next_ms < len(milestones) and t_now >= milestones[next_ms] - 0.05:
            _print_snap(f"t={int(milestones[next_ms]):3d}s", t_now, rs, cv_copy, r_tgts_world, b_tgts_world)
            next_ms += 1

        # Integrate control estimate over the 1.5s macro step
        r_out_r = float(cv_copy[73]) > 0
        b_out_r = float(cv_copy[74]) > 0
        r_base_r = float(cv_copy[75]) > 0
        b_base_r = float(cv_copy[76]) > 0
        if r_out_r and b_out_r:
            ctrl_r_est += 1.5
        elif (not r_out_r) and (not b_out_r):
            ctrl_b_est += 1.5
        if r_base_r and b_base_r:
            ctrl_r_est += 4.5
        elif (not r_base_r) and (not b_base_r):
            ctrl_b_est += 4.5

        _, dones, ep_stats, _ = env.step(ra, ba, ubr, modes, bstyles)
        if dones[0]:
            s = ep_stats[0]
            w = int(round(float(s[1])))
            w_str = f"RED ({name_r}) WIN" if w == 0 else (f"BLUE ({name_b}) WIN" if w == 1 else "DRAW")
            if last_snap is not None:
                _print_snap(
                    f"t={int(round(float(s[9]))):3d}s",
                    float(s[9]),
                    last_snap[1],
                    last_snap[2],
                    last_snap[3],
                    last_snap[4],
                    exact_cd=float(s[2]),
                    exact_k=(int(round(float(s[3]))), int(round(float(s[4])))),
                )
            print(
                f"  >>> MATCH RESULT: {w_str} @ t={float(s[9]):.0f}s | CtrlDiff={float(s[2]):+.1f} "
                f"| K/D={int(round(float(s[3])))}/{int(round(float(s[4])))} "
                f"| Spread={float(s[5]):.2f}m | XF={float(s[6])*100:.1f}% | BB={float(s[7])*100:.1f}% "
                f"| LowHPHeals={int(round(float(s[8])))}"
            )
            break

    env.close()


def _resolve_ckpt_path(raw_path: str) -> Path:
    p = Path(raw_path)
    if p.exists():
        return p
    alt = ROOT / raw_path
    if alt.exists():
        return alt
    return p


def _print_checkpoint_report(name: str, res: Dict[str, Dict[str, object]], gates: Dict[str, Dict[str, object]], temp: float) -> None:
    s = res["sampled"]
    g = res["greedy"]
    overall = str(gates["_overall"]["status"])
    print(f"\n{'=' * 96}")
    print(f"[{name}] OVERALL BEHAVIOR HEALTH: [{overall}]  (420s Official Match vs Scripted 4-Style, eps={s['episodes']})")
    print(f"{'=' * 96}")

    # 1. Sampled vs Greedy Headline Comparison (catches greedy freeze / collapse immediately)
    wr_drop = (float(g["winrate"]) - float(s["winrate"])) * 100.0
    drop_flag = "  <-- GREEDY DROP!" if wr_drop < -15.0 else ""
    def _fmt_open(d: Dict[str, object]) -> str:
        return f"{float(d['opening_30s_spread_m']):.2f}m" if int(d["opening_30s_steps"]) > 0 else "  n/a"  # type: ignore[arg-type]

    print(
        f"  Sampled(T={temp:.2f}): win={float(s['winrate'])*100:5.1f}% (draw={float(s['drawrate'])*100:4.1f}%) "
        f"| ctrl={float(s['ctrl_diff']):+6.1f} | K/D={float(s['kills_r']):.2f}/{float(s['kills_b']):.2f} "
        f"| open30={_fmt_open(s)} | cmbSpd={float(s['combat_spread_m']):.2f}m (all={float(s['avg_spread_m']):.2f}m)"
    )
    print(
        f"  Greedy (det)   : win={float(g['winrate'])*100:5.1f}% (draw={float(g['drawrate'])*100:4.1f}%) "
        f"| ctrl={float(g['ctrl_diff']):+6.1f} | K/D={float(g['kills_r']):.2f}/{float(g['kills_b']):.2f} "
        f"| open30={_fmt_open(g)} | cmbSpd={float(g['combat_spread_m']):.2f}m (all={float(g['avg_spread_m']):.2f}m){drop_flag}"
    )

    # 2. FPS & Survival Tactical Quality
    print(
        f"  FPS Tactical   : "
        f"S[xf={float(s['crossfire_rate'])*100:4.1f}% bb={float(s['bodyblock_rate'])*100:4.1f}% "
        f"heals={float(s['low_hp_heals']):.2f} pk={float(s['pursuit_kills_r']):.1f} sdd={float(s['spindown_deaths_r']):.2f} "
        f"ppFwd={float(s['pp_inf_fwd_pct']):4.1f}% lowHP_safe={float(s['low_hp_safe_pct']):4.1f}%] | "
        f"G[xf={float(g['crossfire_rate'])*100:4.1f}% bb={float(g['bodyblock_rate'])*100:4.1f}% "
        f"heals={float(g['low_hp_heals']):.2f} pk={float(g['pursuit_kills_r']):.1f} sdd={float(g['spindown_deaths_r']):.2f} "
        f"ppFwd={float(g['pp_inf_fwd_pct']):4.1f}% lowHP_safe={float(g['low_hp_safe_pct']):4.1f}%]"
    )
    print(
        f"  Economy & Obj  : "
        f"S[buyback={float(s['buybacks_r']):.2f} remHeal={float(s['remote_heals_r']):.2f} endGold={float(s['end_gold_r']):.0f} "
        f"outK={float(s['outpost_kills_r']):.2f} oppOutCtrl={float(s['opp_out_ctrl_pct']):4.1f}% advConv={float(s['adv_obj_conv_pct']):4.1f}% "
        f"earlyBaseDive={float(s['early_base_dive_pct']):4.1f}% senAmmo0={float(s['sen_ammo_starve_pct']):4.1f}%] | "
        f"G[buyback={float(g['buybacks_r']):.2f} remHeal={float(g['remote_heals_r']):.2f} endGold={float(g['end_gold_r']):.0f} "
        f"outK={float(g['outpost_kills_r']):.2f} oppOutCtrl={float(g['opp_out_ctrl_pct']):4.1f}% advConv={float(g['adv_obj_conv_pct']):4.1f}% "
        f"earlyBaseDive={float(g['early_base_dive_pct']):4.1f}% senAmmo0={float(g['sen_ammo_starve_pct']):4.1f}%]"
    )

    # 3. Hard Anti-Exploit & Fight-Macro Health Checks
    print("  --- Hard Anti-Exploit & Fight-Macro Health Checks [Sampled | Greedy] ---")

    def _fmt3(vals: List[float]) -> str:
        return f"Sen {vals[0]:5.1f}% Leg {vals[1]:5.1f}% Tun {vals[2]:5.1f}%"

    def _fmt2(vals: List[float]) -> str:
        return f"          Leg {vals[0]:5.1f}% Tun {vals[1]:5.1f}%"

    rows = [
        ("base_camp_pct", _fmt3(s["base_camp_pct"]), _fmt3(g["base_camp_pct"])),  # type: ignore[arg-type]
        ("supply_dwell_pct", _fmt3(s["supply_dwell_pct"]), _fmt3(g["supply_dwell_pct"])),  # type: ignore[arg-type]
        ("own_out_camp_pct", _fmt3(s["own_out_camp_pct"]), _fmt3(g["own_out_camp_pct"])),  # type: ignore[arg-type]
        ("ammo_starve_pct", _fmt2(s["ammo_starve_pct"]), _fmt2(g["ammo_starve_pct"])),  # type: ignore[arg-type]
        ("frozen_pct", _fmt3(s["frozen_pct"]), _fmt3(g["frozen_pct"])),  # type: ignore[arg-type]
        ("active_combat_pct", _fmt3(s["active_combat_pct"]), _fmt3(g["active_combat_pct"])),  # type: ignore[arg-type]
        ("fight_kd_ratio", f"  K/D = {float(s['kd_ratio']):5.2f} ({float(s['kills_r']):.1f}/{float(s['kills_b']):.1f})         ", f"  K/D = {float(g['kd_ratio']):5.2f} ({float(g['kills_r']):.1f}/{float(g['kills_b']):.1f})"),
        ("dmg_trade_ratio", f"Trade = {float(s['dmg_trade_ratio']):5.2f} ({float(s['dmg_dealt_r']):.0f}/{float(s['dmg_taken_r']):.0f})   ", f"Trade = {float(g['dmg_trade_ratio']):5.2f} ({float(g['dmg_dealt_r']):.0f}/{float(g['dmg_taken_r']):.0f})"),
    ]
    for key, s_txt, g_txt in rows:
        info = gates[key]
        st_lbl = f"{info['status']}"
        print(f"    [{st_lbl:4s}] {key:18s} S: {s_txt} | G: {g_txt}  ({info['rule']})")

    # 4. Role Specialization & Zone-Labeled Top-4 Targets
    rjs = s["role_jsd"]
    rjg = g["role_jsd"]
    print(
        f"  --- Role Specialization & Top-4 Spatial Targets ---\n"
        f"    role_jsd (S-L / L-T / S-T): "
        f"S={rjs['S-L']:.3f} / {rjs['L-T']:.3f} / {rjs['S-T']:.3f}  |  "  # type: ignore[index]
        f"G={rjg['S-L']:.3f} / {rjg['L-T']:.3f} / {rjg['S-T']:.3f}"  # type: ignore[index]
    )
    for role in SLOT_NAMES:
        st_list = ", ".join(s["top_targets"][role])  # type: ignore[index]
        print(f"    {role:6s} (S): {st_list}")
    for role in SLOT_NAMES:
        gt_list = ", ".join(g["top_targets"][role])  # type: ignore[index]
        print(f"    {role:6s} (G): {gt_list}")


def main() -> None:
    p = argparse.ArgumentParser(description="Behavior-first Tactical Auditor for v10 Spatial Squad checkpoints.")
    p.add_argument("--ckpts", type=str, required=True, help="Comma-separated name=path pairs (or paths)")
    p.add_argument("--episodes", type=int, default=24, help="Full 420s official match episodes per eval (default 24)")
    p.add_argument("--device", type=str, default="cuda", help="Inference device: cpu | cuda")
    p.add_argument("--deterministic", action="store_true", help="Use greedy deterministic policy for pairwise matches")
    p.add_argument("--storyboard", action="store_true", help="Print 1 full greedy play-by-play match storyboard")
    p.add_argument("--temp", type=float, default=0.30, help="Sampling temperature for sampled audit (default 0.30)")
    p.add_argument("--seed", type=int, default=4242, help="Base RNG seed")
    p.add_argument("--aim-adapt-test", action="store_true", help="Test Weak-Aim (0.50) vs Pro-20Hz-Aim (1.60) adaptation")
    p.add_argument("--json-out", type=str, default=None, help="Optional path to save structured JSON report")
    args = p.parse_args()

    t_start = time.perf_counter()

    # Strictly honor --device cpu without touching CUDA runtime at all!
    if args.device.lower() == "cpu":
        device = torch.device("cpu")
        torch.set_num_threads(min(4, os.cpu_count() or 4))
    else:
        device = torch.device(args.device if torch.cuda.is_available() else "cpu")
        if device.type == "cpu":
            torch.set_num_threads(min(4, os.cpu_count() or 4))

    entries: List[Tuple[str, Path]] = []
    for item in args.ckpts.split(","):
        item = item.strip()
        if not item:
            continue
        if "=" in item:
            nm, raw_p = item.split("=", 1)
            entries.append((nm.strip(), _resolve_ckpt_path(raw_p.strip())))
        else:
            pth = _resolve_ckpt_path(item)
            entries.append((pth.parent.name, pth))

    if not entries:
        raise SystemExit("No checkpoints provided via --ckpts.")

    zone_bits: np.ndarray = _SECTOR_TABLES["zone_bits"]
    models: Dict[str, object] = {}
    audits: Dict[str, Dict[str, Dict[str, object]]] = {}
    gates_map: Dict[str, Dict[str, Dict[str, object]]] = {}

    print(
        f"=== v10 Tactical Behavior Auditor | device={device} | episodes={args.episodes} "
        f"| sampled_temp={args.temp:.2f} | pairwise_det={args.deterministic} ==="
    )

    for idx, (name, pth) in enumerate(entries):
        m, _ = load_spatial_actor(pth, device)
        models[name] = m
        res = audit_checkpoint_vs_scripted(
            m,
            device=device,
            episodes=args.episodes,
            temp=args.temp,
            seed=args.seed + idx * 7919,
            zone_bits=zone_bits,
        )
        gates = evaluate_health_gates(res)
        audits[name] = res
        gates_map[name] = gates
        _print_checkpoint_report(name, res, gates, args.temp)

    # Cross-Strategy Pairwise Matrix & Anti-Mirroring Proof (>= 2 checkpoints)
    pairwise_out: Dict[str, Dict[str, Dict[str, float]]] = {}
    if len(entries) >= 2:
        names = [e[0] for e in entries]
        mode_lbl = "greedy" if args.deterministic else f"sampled(T={args.temp:.2f})"
        print(f"\n{'=' * 96}")
        print(f"=== Cross-Strategy Pairwise Matrix (Row=Red vs Col=Blue, {mode_lbl}, eps={args.episodes}) ===")
        print("Cell format: Win% | JSD(all/open30) | FormDiff(m)   [FormDiff: ego L2 dist Red vs Blue; <2.5m=MIRROR]")
        print(f"{'=' * 96}")

        col_w = 29
        print(f"{'Row \\ Col':14s} " + "".join(f"{n:>{col_w}s}" for n in names))
        off_diag_fd: List[float] = []
        diag_fd: List[float] = []
        off_diag_jsd: List[float] = []

        for i, na in enumerate(names):
            pairwise_out[na] = {}
            row_str = f"{na:14s} "
            for j, nb in enumerate(names):
                pw = audit_pairwise_matchup(
                    models[na],
                    models[nb],
                    device=device,
                    episodes=args.episodes,
                    deterministic=args.deterministic,
                    temp=args.temp,
                    seed=args.seed + 50000 + i * 131 + j * 17,
                )
                pairwise_out[na][nb] = pw
                cell = f"{pw['winrate']*100:5.1f}%|{pw['jsd_all']:.2f}/{pw['jsd_open30']:.2f}|{pw['form_diff_m']:4.1f}m"
                row_str += f"{cell:>{col_w}s}"
                if i == j:
                    diag_fd.append(pw["form_diff_m"])
                else:
                    off_diag_fd.append(pw["form_diff_m"])
                    off_diag_jsd.append(pw["jsd_all"])
            print(row_str)

        # Also summarize independent vs-Scripted policy footprint JSD (overall & opening-30s)
        mk_ref = "greedy" if args.deterministic else "sampled"
        print(f"\n  --- Independent Policy Footprint JSD vs Scripted ({mk_ref}, all / open30) ---")
        for i in range(len(names)):
            for j in range(i + 1, len(names)):
                na, nb = names[i], names[j]
                ja = js_divergence(audits[na][mk_ref]["visit_all"], audits[nb][mk_ref]["visit_all"])  # type: ignore[arg-type]
                jo = js_divergence(audits[na][mk_ref]["visit_open30"], audits[nb][mk_ref]["visit_open30"])  # type: ignore[arg-type]
                print(f"    {na} vs {nb}: footprint_JSD(all/open30) = {ja:.3f} / {jo:.3f}")

        mean_off_fd = float(np.mean(off_diag_fd)) if off_diag_fd else 0.0
        mean_diag_fd = float(np.mean(diag_fd)) if diag_fd else 0.0
        mean_off_jsd = float(np.mean(off_diag_jsd)) if off_diag_jsd else 0.0
        mirror_verdict = (
            "DISTINCT TACTICS" if mean_off_fd >= 5.0 else ("MODERATE DIVERGENCE" if mean_off_fd >= 2.5 else "MIRRORING RISK")
        )
        print(
            f"  >>> Anti-Mirroring Summary: off-diag FormDiff={mean_off_fd:.2f}m (self-play diag={mean_diag_fd:.2f}m), "
            f"off-diag H2H JSD={mean_off_jsd:.3f} -> [{mirror_verdict}]"
        )

    # 6-Dimension Anti-Exploit & Fight-Macro Balanced Scorecard Summary
    print(f"\n{'=' * 116}")
    print("=== 6-Dimension Anti-Exploit Tactical Scorecard (0-100/axis | Greedy Eval | Any Exploit Gate FAIL -> REJECT) ===")
    print(f"{'=' * 116}")
    print(
        f"{'Model':16s} | {'Fight':>5s} {'Macro':>5s} {'NoExp':>5s} {'Econ':>5s} {'Leag':>5s} {'Div':>5s} "
        f"| {'TOTAL':>5s} | {'K/D':>5s} {'DmgTr':>5s} {'OutCmp':>6s} {'AdvCnv':>6s} {'Stale%':>6s} | {'Verdict'}"
    )
    print("-" * 116)
    scorecard_out: Dict[str, Dict[str, object]] = {}
    for name, _ in entries:
        g = audits[name]["greedy"]
        gt = gates_map[name]
        # 1. Fight (0-100): K/D + DmgTrade + Crossfire - Bodyblock
        kd = float(g["kd_ratio"])
        dt_r = float(g["dmg_trade_ratio"])
        xf = float(g["crossfire_rate"])
        bb = float(g["bodyblock_rate"])
        s_fight = float(np.clip(35.0 * min(1.3, kd) / 1.3 + 35.0 * min(1.3, dt_r) / 1.3 + 20.0 * min(0.75, xf) / 0.75 + 10.0 * max(0.0, 1.0 - bb / 0.45), 0.0, 100.0))
        # 2. Macro & Conversion (0-100): AdvObjConv + OppOutCtrl + OutpostKills - EarlyBaseDive
        adv_c = float(g["adv_obj_conv_pct"]) / 100.0
        opp_o = float(g["opp_out_ctrl_pct"]) / 100.0
        out_k = float(g["outpost_kills_r"])
        ebd = float(g["early_base_dive_pct"]) / 100.0
        s_macro = float(np.clip(40.0 * min(1.0, adv_c / 0.80) + 30.0 * min(1.0, opp_o / 0.75) + 20.0 * min(1.0, out_k / 0.80) + 10.0 * max(0.0, 1.0 - ebd / 0.25), 0.0, 100.0))
        # 3. Anti-Exploit (0-100): OutpostCamp + BaseCamp + SupplyDwell + Frozen + Stalemate
        max_oc = max(float(x) for x in g["own_out_camp_pct"])  # type: ignore[union-attr]
        max_sd = max(float(x) for x in g["supply_dwell_pct"])  # type: ignore[union-attr]
        max_fr = max(float(x) for x in g["frozen_pct"])  # type: ignore[union-attr]
        # H2H stalemate & league winrate across other checkpoints (if pairwise ran)
        h2h_wins: List[float] = []
        h2h_stales: List[float] = []
        h2h_jsds: List[float] = []
        if name in pairwise_out:
            for nb, pw in pairwise_out[name].items():
                if nb == name:
                    continue
                # Average both sides (name as Red and name as Blue)
                w_r = float(pw["winrate"]) + 0.5 * float(pw["drawrate"])
                w_b = 1.0 - (float(pairwise_out[nb][name]["winrate"]) + 0.5 * float(pairwise_out[nb][name]["drawrate"]))
                h2h_wins.append(0.5 * (w_r + w_b))
                h2h_stales.append(0.5 * (float(pw["stalemate_rate"]) + float(pairwise_out[nb][name]["stalemate_rate"])))
                h2h_jsds.append(float(pw["jsd_all"]))
        stale_r = float(np.mean(h2h_stales)) if h2h_stales else float(g["drawrate"])
        s_noexp = float(np.clip(
            40.0 * max(0.0, 1.0 - max(0.0, max_oc - 10.0) / 30.0)
            + 25.0 * max(0.0, 1.0 - stale_r / 0.50)
            + 20.0 * max(0.0, 1.0 - max(0.0, max_sd - 12.0) / 25.0)
            + 15.0 * max(0.0, 1.0 - max_fr / 20.0),
            0.0, 100.0,
        ))
        # 4. Economy (0-100): Infantry ammo uptime + active non-hoarding spend + non-feeding buybacks + sentry ammo uptime
        max_as = max(float(x) for x in g["ammo_starve_pct"])  # type: ignore[union-attr]
        sen_a0 = float(g["sen_ammo_starve_pct"])
        end_g = float(g["end_gold_r"])
        bb_c = float(g["buybacks_r"])
        rh_c = float(g["remote_heals_r"])
        hoard_pen = max(0.0, (end_g - 1100.0) / 1000.0)
        feed_pen = max(0.0, (bb_c - max(2.0, float(g["kills_r"]))) / 4.0)
        active_sp = 1.0 if (bb_c + rh_c) >= 1.5 else ((bb_c + rh_c) / 1.5)
        s_econ = float(np.clip(
            40.0 * max(0.0, 1.0 - max_as / 20.0)
            + 25.0 * active_sp * max(0.0, 1.0 - hoard_pen)
            + 20.0 * max(0.0, 1.0 - feed_pen)
            + 15.0 * max(0.0, 1.0 - sen_a0 / 60.0),
            0.0, 100.0,
        ))
        # 5. League Strength (0-100): 50% vs Scripted + 50% vs Diverse Rival League (or 100% Scripted if solo)
        scr_w = float(g["winrate"]) + 0.5 * float(g["drawrate"])
        leag_w = (0.40 * scr_w + 0.60 * float(np.mean(h2h_wins))) if h2h_wins else scr_w
        s_leag = float(np.clip(100.0 * leag_w, 0.0, 100.0))
        # 6. Diversity (0-100): Role JSD + H2H JSD
        rj = g["role_jsd"]
        mean_rj = float(np.mean([float(rj["S-L"]), float(rj["L-T"]), float(rj["S-T"])]))  # type: ignore[index]
        mean_hj = float(np.mean(h2h_jsds)) if h2h_jsds else mean_rj
        s_div = float(np.clip(50.0 * min(1.0, mean_rj / 0.25) + 50.0 * min(1.0, mean_hj / 0.28), 0.0, 100.0))

        # Balanced total (heavily penalizes any FAIL exploit gate so cheesing NEVER ranks high!)
        fail_gates = [k for k, v in gt.items() if k != "_overall" and v["status"] == "FAIL"]
        raw_tot = 0.24 * s_fight + 0.20 * s_macro + 0.20 * s_noexp + 0.14 * s_econ + 0.14 * s_leag + 0.08 * s_div
        verdict = f"REJECT({','.join(fail_gates[:2])})" if fail_gates else ("PASS" if gt["_overall"]["status"] == "PASS" else "WARN_OK")
        scorecard_out[name] = {
            "fight": round(s_fight, 1), "macro": round(s_macro, 1), "no_exploit": round(s_noexp, 1),
            "econ": round(s_econ, 1), "league": round(s_leag, 1), "diversity": round(s_div, 1),
            "total": round(raw_tot, 1), "stalemate_pct": round(stale_r * 100.0, 1), "verdict": verdict,
        }
        print(
            f"{name:16s} | {s_fight:5.1f} {s_macro:5.1f} {s_noexp:5.1f} {s_econ:5.1f} {s_leag:5.1f} {s_div:5.1f} "
            f"| {raw_tot:5.1f} | {kd:5.2f} {dt_r:5.2f} {max_oc:5.1f}% {adv_c*100:5.1f}% {stale_r*100:5.1f}% | {verdict}"
        )

    # Optional Online Strong-vs-Weak Opponent Aim Adaptation Test (strictly legal incoming-damage sensing!)
    if args.aim_adapt_test:
        print(f"\n{'=' * 96}")
        print("=== Online Opponent-Aim Adaptation Test: Weak-Aim (0.50x) vs Pro-20Hz-Aim (1.60x) ===")
        print(f"{'=' * 96}")
        ad_eps = max(8, min(16, args.episodes))
        for name, _ in entries:
            m = models[name]
            ev_w = evaluate_squad(m, device, mode=1, num_episodes=ad_eps, seed=args.seed + 7001, temperature=args.temp, red_aim=1.0, blue_aim=0.50)
            ev_p = evaluate_squad(m, device, mode=1, num_episodes=ad_eps, seed=args.seed + 7001, temperature=args.temp, red_aim=1.0, blue_aim=1.60)
            jsd_wp = js_divergence(ev_w["mean_visit"], ev_p["mean_visit"])
            print(
                f"  [{name:14s}] vs Weak(0.50): win={ev_w['winrate']*100:5.1f}% K/D={ev_w['kills_r']:.1f}/{ev_w['kills_b']:.1f} "
                f"pk={ev_w['pursuit_kills_r']:.1f} sdd={ev_w['spindown_deaths_r']:.2f} heals={ev_w['low_hp_heals']:.1f} xf={ev_w['crossfire_rate']*100:4.1f}%"
            )
            print(
                f"  {'':16s} vs Pro (1.60): win={ev_p['winrate']*100:5.1f}% K/D={ev_p['kills_r']:.1f}/{ev_p['kills_b']:.1f} "
                f"pk={ev_p['pursuit_kills_r']:.1f} sdd={ev_p['spindown_deaths_r']:.2f} heals={ev_p['low_hp_heals']:.1f} xf={ev_p['crossfire_rate']*100:4.1f}% | policy_shift_JSD={jsd_wp:.3f}"
            )

    # Human-Readable Single-Match Play-by-Play Storyboard
    if args.storyboard:
        if len(entries) >= 2:
            run_storyboard(
                entries[0][0],
                models[entries[0][0]],
                entries[1][0],
                models[entries[1][0]],
                device=device,
                seed=args.seed + 99991,
                zone_bits=zone_bits,
            )
        else:
            run_storyboard(
                entries[0][0],
                models[entries[0][0]],
                "Scripted-S0",
                None,
                device=device,
                seed=args.seed + 99991,
                zone_bits=zone_bits,
            )

    elapsed = time.perf_counter() - t_start
    print(f"\n[Done] Audit completed in {elapsed:.2f}s on {device}.")

    if args.json_out:
        def _strip_arrays(d: Dict[str, object]) -> Dict[str, object]:
            return {k: v for k, v in d.items() if k not in ("visit_all", "visit_open30")}

        payload = {
            "device": str(device),
            "episodes": args.episodes,
            "elapsed_s": round(elapsed, 2),
            "checkpoints": {
                nm: {
                    "sampled": _strip_arrays(audits[nm]["sampled"]),
                    "greedy": _strip_arrays(audits[nm]["greedy"]),
                    "gates": gates_map[nm],
                }
                for nm in audits
            },
            "pairwise": pairwise_out,
        }
        out_p = Path(args.json_out)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(payload, indent=2, ensure_ascii=False))
        print(f"[Saved] JSON report -> {out_p}")


if __name__ == "__main__":
    main()
