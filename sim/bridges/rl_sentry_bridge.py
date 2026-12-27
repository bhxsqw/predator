#!/usr/bin/env python3
"""Unified Local TCP RL Decision Bridge for RMUC 2027 Arena Sim (127.0.0.1:19827).

Supports BOTH:
  - v10 Spatial Squad League (`pretrained/v10_3_spatial_league/*.onnx`):
    Continuous (x, y, z) RM arena targets over 28x15 grid / 98 sectors, 1.5s macro step,
    strict single-robot optical LOS memory, sequential 0x0301 5x5 teammate halo, and
    asymmetric Red-vs-Blue League matchups drawn without replacement every match!
  - Automatic 100% backward-compatible v9.2 fallback (`v9_2_demo_sentry` + `v9_2_demo_infantry`)
    whenever no v10 ONNX models are exported yet.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import socket
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
SENTRY_RL_ROOT = (ROOT.parent / "core") if (ROOT.parent / "core").is_dir() else (ROOT.parent / "sentry-rl-decision")
sys.path.insert(0, str(SENTRY_RL_ROOT / "src"))

from sentry_sim.engine import RMUC2027Engine  # noqa: E402
from sentry_sim.gym_env import build_sentry_obs, build_sentry_node_feats  # noqa: E402
from sentry_sim.spatial_v10.sector_map import build_sector_tables, resolve_sectors_to_cells  # noqa: E402

STANCE_NAMES = ["mobile", "attack", "defense", "enh_mobile", "enh_attack", "enh_defense"]
STANCE_TO_IDX = {s: i for i, s in enumerate(STANCE_NAMES)}
INTENT_NAMES = ["combat", "siege", "interact"]
ECON_NAMES = ["hold_gold", "buyback", "remote_heal"]
SLOT_TO_IDX = {"sentry": 0, "infantry_1": 1, "infantry_2": 2}

# v10 Spatial Squad Grid & Zone Constants (1:1 with native_v10/rmuc_spatial_v10.cpp)
V10_W = 28
V10_H = 15
V10_N = V10_W * V10_H  # 420
V10_OBS_CH = 24
V10_OBS_VEC = 108
XP_THRESHOLDS_V11 = (0.0, 550.0, 1100.0, 1650.0, 2200.0, 2750.0, 3300.0, 3850.0, 4400.0, 5000.0)
V11_GRU_DIM = 64
V10_N_SECTORS = 98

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

# Asymmetric per-match team tactical doctrines (drawn WITHOUT replacement so Red != Blue every match!)
TEAM_DOCTRINES = ("OUTPOST_BLITZ", "HIGHLAND_LOCK", "TUNNEL_FLANK", "COUNTER_DEF")


def _compute_doctrine_biases(
    doctrine: str,
    team: str,
    elapsed_s: float,
    enemy_outpost_alive: bool,
    nodes_meta: list,
) -> Tuple[np.ndarray, np.ndarray]:
    """Return subtle (node_bias_ego[56], intent_bias[3]) giving Red & Blue distinct, non-mirror strategies."""
    n = len(nodes_meta)
    half = n // 2
    node_bias = np.zeros(n, dtype=np.float32)
    intent_bias = np.zeros(3, dtype=np.float32)

    for ego_i in range(n):
        world_i = ego_i if team == "red" else ((ego_i + half) % n)
        tags = nodes_meta[world_i].tags
        is_enemy_half = ego_i >= half

        if doctrine == "OUTPOST_BLITZ":
            if "outpost_siege" in tags or (is_enemy_half and "outpost" in tags):
                node_bias[ego_i] += 0.60
            elif is_enemy_half and ("highway_south" in tags or "central_highland" in tags):
                node_bias[ego_i] += 0.22
        elif doctrine == "HIGHLAND_LOCK":
            if "central_highland" in tags or "pillar_peek" in tags:
                node_bias[ego_i] += 0.52
            elif "central_buff_red" in tags or "central_buff_blue" in tags:
                node_bias[ego_i] += 0.30
        elif doctrine == "TUNNEL_FLANK":
            if tags & {"tunnel_entry", "tunnel_exit", "flank", "ambush"}:
                node_bias[ego_i] += 0.58
            if is_enemy_half and ("outpost_siege" in tags or "flank" in tags):
                node_bias[ego_i] += 0.25
        elif doctrine == "COUNTER_DEF":
            if elapsed_s < 75.0:
                if (not is_enemy_half) and (tags & {"cover", "outpost", "central_highland", "fortress_flank"}):
                    node_bias[ego_i] += 0.45
            else:
                if is_enemy_half and (tags & {"outpost_siege", "outpost", "central_highland"}):
                    node_bias[ego_i] += 0.45

    if doctrine == "OUTPOST_BLITZ" and enemy_outpost_alive:
        intent_bias[1] += 0.45  # siege
    elif doctrine == "TUNNEL_FLANK" and enemy_outpost_alive:
        intent_bias[1] += 0.20  # siege
    return node_bias, intent_bias


def _sample_top_k_logit(logits: np.ndarray, rng: np.random.Generator, k: int = 3, temperature: float = 0.45) -> int:
    """Low-variance top-k temperature sampling over legal logits (breaks deterministic mirror symmetry)."""
    if temperature <= 1e-3 or k <= 1:
        return int(np.argmax(logits))
    valid_idx = np.flatnonzero(logits > -1e8)
    if len(valid_idx) <= 1:
        return int(valid_idx[0]) if len(valid_idx) == 1 else int(np.argmax(logits))
    k_eff = min(k, len(valid_idx))
    sub = logits[valid_idx]
    top_local = np.argpartition(sub, -k_eff)[-k_eff:]
    cand_idx = valid_idx[top_local]
    cand_logits = logits[cand_idx]
    # Only sample among candidates within 1.4 logits of top-1 so we never pick a bad move!
    max_l = float(np.max(cand_logits))
    keep = cand_logits >= (max_l - 1.4)
    cand_idx = cand_idx[keep]
    cand_logits = cand_logits[keep]
    scaled = (cand_logits - max_l) / max(0.05, temperature)
    probs = np.exp(scaled)
    probs /= float(np.sum(probs))
    return int(rng.choice(cand_idx, p=probs))

_COVER_TAGS = frozenset({"cover", "pillar_peek", "ooc_cover", "fortress_flank", "base_flank", "ambush"})
_CHASSIS_CAPS = {
    "tunnel_sentry": frozenset({"CRAWL_TUNNEL"}),
    "tunnel_infantry": frozenset({"CRAWL_TUNNEL"}),
    "leg_infantry": frozenset({"VAULT_TUNNEL", "JUMP_HIGHLAND", "DROP_STEP2"}),
}


def build_sentry_action_mask(engine: RMUC2027Engine, team: str) -> np.ndarray:
    """R57 unilateral forbidden-zone + Heavy-only Tech Core assembly + Sec 5.3.2 Weakened cure mask (ego frame)."""
    g = engine.graph
    n = g.num_nodes
    half = n // 2
    s = engine.robots.get(f"{team}_sentry")

    def _to_ego(world_i: int) -> int:
        return world_i if team == "red" else ((world_i + half) % n)

    if s is not None and s.alive and s.weakened:
        mask = np.zeros(n, dtype=np.float32)
        mask[_to_ego(g.resolve_anchor(team, "OWN_SUPPLY"))] = 1.0
        mask[_to_ego(g.resolve_anchor(team, "OWN_BASE"))] = 1.0
        own_ts = engine.teams[team]
        own_terr = engine.territories.get(f"{team}_outpost_territory")
        if (own_ts.outpost_alive and own_ts.outpost_owner == team) or (
            own_terr is not None and own_terr.controller == team and own_terr.status == "full_control"
        ):
            mask[_to_ego(g.resolve_anchor(team, "OWN_OUTPOST"))] = 1.0
        return mask

    mask = np.ones(n, dtype=np.float32)
    forbidden_tag = f"forbidden_{team}"
    for ego_i in range(n):
        world_i = ego_i if team == "red" else ((ego_i + half) % n)
        tags = g.nodes[world_i].tags
        if forbidden_tag in tags or "assembly" in tags or "tech_core" in tags or "heavy_only" in tags:
            mask[ego_i] = 0.0
    return mask


_CRAWL_ONLY_NODE_IDS = frozenset({"R_TUNNEL_SOUTH", "B_TUNNEL_NORTH"})


def build_infantry_action_mask(engine: RMUC2027Engine, team: str, slot: str) -> np.ndarray:
    """Ego-indexed [56] legal mask matching sentry_sim.infantry_env.get_infantry_action_mask."""
    g = engine.graph
    n = g.num_nodes
    half = n // 2
    inf = engine.robots[f"{team}_{slot}"]

    def _to_ego(world_i: int) -> int:
        return world_i if team == "red" else (world_i + half) % n

    if inf.alive and inf.weakened:
        mask = np.zeros(n, dtype=np.float32)
        mask[_to_ego(g.resolve_anchor(team, "OWN_SUPPLY"))] = 1.0
        mask[_to_ego(g.resolve_anchor(team, "OWN_BASE"))] = 1.0
        if engine.territories[f"{team}_outpost_territory"].controller == team:
            mask[_to_ego(g.resolve_anchor(team, "OWN_OUTPOST"))] = 1.0
        return mask

    mask = np.ones(n, dtype=np.float32)
    forbid_tag = f"forbidden_{team}"
    can_crawl = "CRAWL_TUNNEL" in inf.capabilities
    for world_i, node in enumerate(g.nodes):
        ego_i = _to_ego(world_i)
        if forbid_tag in node.tags or "assembly" in node.tags or "tech_core" in node.tags or "heavy_only" in node.tags:
            mask[ego_i] = 0.0
        elif "vantage" in node.tags and "JUMP_HIGHLAND" not in inf.capabilities:
            mask[ego_i] = 0.0
        elif not can_crawl and node.id in _CRAWL_ONLY_NODE_IDS:
            mask[ego_i] = 0.0
    if not mask.any():
        mask[_to_ego(g.resolve_anchor(team, "OWN_SUPPLY"))] = 1.0
    return mask


def build_infantry_obs_229(
    engine: RMUC2027Engine,
    team: str,
    slot: str,
    steps_since_target_change: int = 0,
) -> np.ndarray:
    """Pure-numpy 229D legal RMUC 2027 Infantry POMDP observation (exact match to infantry_env.py)."""
    base = build_sentry_obs(engine, team=team, steps_since_target_change=steps_since_target_change)
    inf = engine.robots[f"{team}_{slot}"]
    other_slot = "infantry_2" if slot == "infantry_1" else "infantry_1"
    mate = engine.robots[f"{team}_{other_slot}"]
    sentry = engine.robots[f"{team}_sentry"]
    w, h = engine.graph.width_m, engine.graph.height_m

    def _norm_xy(x: float, y: float) -> Tuple[float, float]:
        return (x / w, y / h) if team == "red" else ((w - x) / w, (h - y) / h)

    ix, iy = _norm_xy(inf.x, inf.y)
    itgt = engine.graph.nodes[int(np.clip(inf.target_node_idx, 0, len(engine.graph.nodes) - 1))]
    itx, ity = _norm_xy(itgt.x, itgt.y)
    ivx = float(np.clip(itx - ix, -1.0, 1.0)) if inf.is_moving else 0.0
    ivy = float(np.clip(ity - iy, -1.0, 1.0)) if inf.is_moving else 0.0
    s_tgt = engine.graph.nodes[int(np.clip(sentry.target_node_idx, 0, len(engine.graph.nodes) - 1))]
    stx, sty = _norm_xy(s_tgt.x, s_tgt.y)
    m_tgt = engine.graph.nodes[int(np.clip(mate.target_node_idx, 0, len(engine.graph.nodes) - 1))]
    mtx, mty = _norm_xy(m_tgt.x, m_tgt.y)

    xp_next = max(1.0, float(engine.rules.get("experience", {}).get("xp_per_level", 100.0)))
    heat_lim = max(1.0, float(getattr(inf, "barrel_heat_limit", 200.0)))
    bb_cost = engine.buyback_cost_for(inf)

    extra = [
        1.0 if slot == "infantry_2" else 0.0,
        1.0 if "CRAWL_TUNNEL" in inf.capabilities else 0.0,
        1.0 if "VAULT_TUNNEL" in inf.capabilities else 0.0,
        1.0 if "JUMP_HIGHLAND" in inf.capabilities else 0.0,
        1.0 if "DROP_STEP2" in inf.capabilities else 0.0,
        ix,
        iy,
        inf.z,
        ivx,
        ivy,
        inf.hp / max(1.0, inf.max_hp),
        1.0 if inf.alive else 0.0,
        1.0 if inf.weakened else 0.0,
        min(1.0, inf.level / 10.0),
        min(1.0, (inf.xp % xp_next) / xp_next),
        inf.ammo / max(1.0, inf.ammo_max),
        min(1.5, float(getattr(inf, "barrel_heat", 0.0)) / heat_lim),
        min(1.0, inf.crossing_def_bonus / 0.50),
        1.0 if inf.tunnel_cooling_timer_s > 0.0 else 0.0,
        min(1.0, inf.respawn_timer_s / 40.0),
        1.0 if engine.can_buyback(inf) else 0.0,
        1.0 if engine.can_remote_heal(inf) else 0.0,
        min(1.5, bb_cost / 400.0),
        stx,
        sty,
        s_tgt.z,
        mtx,
        mty,
    ]
    arr = np.concatenate([base, np.asarray(extra, dtype=np.float32)], axis=0)
    return np.clip(arr, -2.5, 2.5)


def build_infantry_node_feats_24(
    engine: RMUC2027Engine,
    team: str,
    slot: str,
    action_mask_ego: np.ndarray,
) -> np.ndarray:
    """Pure-numpy [56, 24] ego-mirrored node features tailored to THIS Infantry's chassis (exact match to infantry_env.py)."""
    g = engine.graph
    n_nodes = g.num_nodes
    half = n_nodes // 2
    w, h = g.width_m, g.height_m
    inf = engine.robots[f"{team}_{slot}"]
    sentry = engine.robots[f"{team}_sentry"]
    beliefs = engine.enemy_beliefs_by_team[team]

    def _norm_xy(x: float, y: float) -> Tuple[float, float]:
        return (x / w, y / h) if team == "red" else ((w - x) / w, (h - y) / h)

    ix_ego, iy_ego = _norm_xy(inf.x, inf.y)

    terr_opp = np.zeros(n_nodes, dtype=np.float32)
    for tr in engine.territories.values():
        val = 1.0 if tr.controller != team else (0.5 if tr.contested else 0.0)
        if "outpost" in tr.name and not engine.teams[tr.home_team].outpost_alive:
            val = max(val, 0.75)
        if val > 0.0:
            for ni in tr.buff_node_indices:
                terr_opp[ni] = max(terr_opp[ni], val)

    fresh_enemies = [
        (b.est_x, b.est_y)
        for b in beliefs.values()
        if b.est_alive and b.confidence > 0.25 and b.age_s <= 6.0
    ]
    alive_allies = [
        r for r in engine.robots.values() if r.team == team and r.alive and r.robot_id != inf.robot_id
    ]

    out = np.zeros((n_nodes, 24), dtype=np.float32)
    for world_i, node in enumerate(g.nodes):
        ego_i = world_i if team == "red" else (world_i + half) % n_nodes
        nx_ego, ny_ego = _norm_xy(node.x, node.y)

        cost = g.shortest_cost(inf.current_node_idx, world_i, inf.capabilities)
        travel_norm = 1.5 if math.isinf(cost) else min(1.5, cost / 22.0)

        allies_near = 0.0
        for al in alive_allies:
            if (al.x - node.x) ** 2 + (al.y - node.y) ** 2 <= 16.0:
                allies_near += 1.0
        if sentry.alive and sentry.target_node_idx == world_i:
            allies_near += 1.25

        enemies_near = 0
        closest_e = None
        closest_d2 = 72.25
        for ex, ey in fresh_enemies:
            d2 = (ex - node.x) ** 2 + (ey - node.y) ** 2
            if d2 <= 16.0:
                enemies_near += 1
            if d2 < closest_d2:
                closest_d2 = d2
                closest_e = (ex, ey)

        has_los_enemy = 0.0
        if closest_e is not None and g.has_los(node.x, node.y, node.z, closest_e[0], closest_e[1], 0.2):
            has_los_enemy = 1.0

        is_legal = 1.0 if bool(action_mask_ego[ego_i] > 0.5) else 0.0
        tags = node.tags
        out[ego_i, 0] = nx_ego
        out[ego_i, 1] = ny_ego
        out[ego_i, 2] = node.z
        out[ego_i, 3] = nx_ego - ix_ego
        out[ego_i, 4] = ny_ego - iy_ego
        out[ego_i, 5] = travel_norm
        out[ego_i, 6] = 1.0 if world_i == inf.current_node_idx else 0.0
        out[ego_i, 7] = 1.0 if world_i == inf.target_node_idx else 0.0
        out[ego_i, 8] = 1.0 if ego_i < half else 0.0
        out[ego_i, 9] = 1.0 if "supply" in tags else 0.0
        out[ego_i, 10] = 1.0 if "base" in tags else 0.0
        out[ego_i, 11] = 1.0 if "fortress" in tags else 0.0
        out[ego_i, 12] = 1.0 if "outpost" in tags else 0.0
        out[ego_i, 13] = 1.0 if ("central_buff_red" in tags or "central_buff_blue" in tags) else 0.0
        out[ego_i, 14] = 1.0 if "rune_activation" in tags else 0.0
        out[ego_i, 15] = 1.0 if ("spawn_camp" in tags or "choke" in tags) else 0.0
        out[ego_i, 16] = 1.0 if "outpost_siege" in tags else 0.0
        out[ego_i, 17] = 1.0 if (tags & _COVER_TAGS) else 0.0
        out[ego_i, 18] = 1.0 if "highland" in tags else 0.0
        out[ego_i, 19] = terr_opp[world_i]
        out[ego_i, 20] = min(1.5, allies_near / 3.0)
        out[ego_i, 21] = enemies_near / 4.0
        out[ego_i, 22] = has_los_enemy
        out[ego_i, 23] = is_legal
    return out


class ONNXActorRunner:
    """Runs a 5-input pointer+heat ONNX policy (Sentry v8.0 or Infantry Coop v8.1) via onnxruntime CPU."""

    def __init__(self, onnx_path: Path, tag: str, has_stance: bool = True) -> None:
        self.onnx_path = onnx_path
        self.tag = tag
        self.has_stance = has_stance
        self.hidden_by_robot: Dict[str, np.ndarray] = {}

        import onnxruntime as ort  # type: ignore

        so = ort.SessionOptions()
        so.intra_op_num_threads = 2
        so.inter_op_num_threads = 1
        self.ort_sess = ort.InferenceSession(str(onnx_path), sess_options=so, providers=["CPUExecutionProvider"])
        print(f"[RLBridge] Loaded {tag} ONNX actor: {onnx_path.name}", flush=True)

    def reset_hidden(self, robot_id: str) -> None:
        self.hidden_by_robot.pop(robot_id, None)

    def infer(
        self,
        robot_id: str,
        team: str,
        obs: np.ndarray,
        node_feats: np.ndarray,
        action_mask: np.ndarray,
        econ_mask: np.ndarray,
        nodes_meta: list,
        node_bias: Optional[np.ndarray] = None,
        intent_bias: Optional[np.ndarray] = None,
        rng: Optional[np.random.Generator] = None,
        sample_temp: float = 0.45,
    ) -> Dict[str, Any]:
        h_in = self.hidden_by_robot.get(robot_id)
        if h_in is None:
            h_in = np.zeros((1, 1, 192), dtype=np.float32)

        out = self.ort_sess.run(
            None,
            {
                "obs": obs.astype(np.float32)[None, :],
                "action_mask": action_mask.astype(np.float32)[None, :],
                "econ_mask": econ_mask.astype(np.float32)[None, :],
                "h_in": h_in,
                "node_feats": node_feats.astype(np.float32)[None, :, :],
            },
        )
        node_logits, stance_logits, intent_logits, econ_logits, h_out = out
        self.hidden_by_robot[robot_id] = h_out

        # Mask illegal logits defensively and apply team's asymmetric doctrine prior
        raw_nl = node_logits[0].astype(np.float32)
        if node_bias is not None and len(node_bias) == len(raw_nl):
            raw_nl = raw_nl + node_bias
        masked_logits = np.where(action_mask > 0.5, raw_nl, -1e9)
        if rng is not None and sample_temp > 1e-3:
            ego_idx = _sample_top_k_logit(masked_logits, rng=rng, k=3, temperature=sample_temp)
        else:
            ego_idx = int(np.argmax(masked_logits))

        raw_il = intent_logits[0].astype(np.float32)
        if intent_bias is not None and len(intent_bias) == len(raw_il):
            raw_il = raw_il + intent_bias

        n_nodes = len(nodes_meta)
        half = n_nodes // 2
        target_idx = ego_idx if team == "red" else ((ego_idx + half) % n_nodes)
        target_id = nodes_meta[target_idx].id if 0 <= target_idx < n_nodes else str(target_idx)
        res: Dict[str, Any] = {
            "robot_id": robot_id,
            "policy_tag": self.tag,
            "target_node_idx": target_idx,
            "target_node_id": target_id,
            "fire_intent": INTENT_NAMES[int(np.argmax(raw_il))],
            "econ_cmd": ECON_NAMES[int(np.argmax(econ_logits[0]))],
            "_masked_logits": masked_logits,
        }
        if self.has_stance:
            res["stance"] = STANCE_NAMES[int(np.argmax(stance_logits[0]))]
        return res


def sync_engine_from_payload(
    engine: RMUC2027Engine,
    payload: Dict[str, Any],
    last_belief_sync_t: Dict[str, float],
    telemetry_cache: Dict[str, Dict[str, Any]],
) -> None:
    """Project 100% legal RMUC 2027 telemetry (NO RADAR!) onto RMUC2027Engine.

    Strictly uses only real-robot legal channels:
      - Referee 0x0001/0x0101: match time, own base/outpost HP, enemy outpost alive status,
        4 territories (owner + capture_progress + contested), control degree, own gold.
      - Referee 0x0003/0x0201/0x0206/0x0208: own team exact pos/HP/ammo/heat/respawn/buffs,
        real damage-taken EMAs (5s/25s/90s), team HP loss & death rate EMAs, ammo expenditure EMA.
      - Legal 0x0301 Inter-Robot Comms + Onboard Camera 3D LOS (`visual_contacts`):
        ONLY enemies within unobstructed 3D optical LOS (<=14.5m) of an alive teammate are tracked;
        out-of-sight enemies decay smoothly in confidence over 8s (ZERO radar!).
    """
    t_now = float(payload.get("elapsed_s", engine.t))
    engine.t = t_now
    m = payload.get("match", {})

    # Enforce ZERO RADAR on both teams!
    for t_r in ("red", "blue"):
        if t_r in engine.teams:
            engine.teams[t_r].radar_profile = "offline"
            engine.teams[t_r].radar_last_packet_t = -999.0
            engine.teams[t_r].info_wave_active_until_t = -999.0

    teams = m.get("teams", {})
    for t in ("red", "blue"):
        if t in teams and t in engine.teams:
            engine.teams[t].base_hp = float(teams[t].get("base_hp", engine.teams[t].base_hp))
            engine.teams[t].base_min_hp = float(teams[t].get("base_min_hp", engine.teams[t].base_hp))
            engine.teams[t].base_armor_open = bool(teams[t].get("base_armor_open", engine.teams[t].base_hp <= 4000.0))
            engine.teams[t].fortress_breach_progress_s = float(teams[t].get("fortress_breach_progress", 0.0))
            engine.teams[t].fortress_reserve_ammo = float(teams[t].get("fortress_reserve_ammo", 100.0))
            engine.teams[t].outpost_hp = float(teams[t].get("outpost_hp", engine.teams[t].outpost_hp))
            engine.teams[t].outpost_alive = engine.teams[t].outpost_hp > 0.0
            engine.teams[t].outpost_owner = str(teams[t].get("outpost_owner", t))
            engine.teams[t].outpost_ever_destroyed = bool(
                teams[t].get("outpost_ever_destroyed", engine.teams[t].outpost_ever_destroyed or not engine.teams[t].outpost_alive)
            )
            engine.teams[t].gold = float(teams[t].get("gold", engine.teams[t].gold))
            engine.teams[t].control_degree = float(teams[t].get("control", engine.teams[t].control_degree))

    ter_map = {
        "red_outpost": "red_outpost_territory",
        "blue_outpost": "blue_outpost_territory",
        "red_base": "red_base_territory",
        "blue_base": "blue_base_territory",
    }
    ter_in = m.get("territories", {})
    ter_det = m.get("territory_details", {})
    for k_src, k_dst in ter_map.items():
        if k_src in ter_in and k_dst in engine.territories:
            tr = engine.territories[k_dst]
            tr.controller = str(ter_in[k_src])
            if k_src in ter_det and isinstance(ter_det[k_src], dict):
                tr.capture_progress_s = float(ter_det[k_src].get("progress", 0.0))
                tr.contested = bool(ter_det[k_src].get("contested", False))
            tr.status = "full_control" if (tr.controller == tr.home_team and ("base" in k_dst or engine.teams[tr.home_team].outpost_alive)) else "temp_control"

    # Project all live 3D robots onto engine.robots slots (leg -> infantry_1, tunnel -> infantry_2)
    seen_slots = set()
    team_hp_loss_tick: Dict[str, float] = {"red": 0.0, "blue": 0.0}
    team_deaths_tick: Dict[str, float] = {"red": 0.0, "blue": 0.0}
    prev_global_t = telemetry_cache.get("_global", {}).get("t", -999.0)
    should_update_ema = (t_now > prev_global_t + 0.25) or (t_now < prev_global_t - 0.5)
    ema_dt = max(0.5, min(6.0, t_now - prev_global_t)) if (prev_global_t >= 0.0 and t_now > prev_global_t) else 3.0
    if should_update_ema:
        telemetry_cache["_global"] = {"t": t_now}

    for rob in payload.get("robots", []):
        r_team = str(rob.get("team", "red"))
        arch = str(rob.get("archetype", "tunnel_infantry"))
        if arch == "tunnel_sentry":
            slot_key = f"{r_team}_sentry"
        elif arch == "leg_infantry":
            slot_key = f"{r_team}_infantry_1"
        else:
            slot_key = f"{r_team}_infantry_2"

        if slot_key in engine.robots:
            seen_slots.add(slot_key)
            er = engine.robots[slot_key]
            er.x = float(rob.get("x", er.x))
            er.y = float(rob.get("y", er.y))
            er.z = float(rob.get("z", er.z))
            er.current_node_idx = int(rob.get("node_idx", er.current_node_idx))
            tgt_idx = int(rob.get("target_node_idx", -1))
            # Only overwrite target_node_idx if payload has a valid target and we didn't just assign one this tick
            if 0 <= tgt_idx < len(engine.graph.nodes) and er.target_node_idx < 0:
                er.target_node_idx = tgt_idx
            new_hp = float(rob.get("hp", er.hp))
            new_ammo = float(rob.get("ammo", er.ammo))
            new_alive = bool(rob.get("alive", True))

            # Legal 0x0206 / 0x0208 HP-loss, death, and ammo-burn EMA tracking (once per tick)
            if should_update_ema:
                prev_st = telemetry_cache.get(slot_key)
                if prev_st is not None and t_now > prev_global_t:
                    hp_loss = max(0.0, float(prev_st["hp"]) - new_hp)
                    ammo_burn = max(0.0, float(prev_st["ammo"]) - new_ammo)
                    died_now = 1.0 if (bool(prev_st["alive"]) and not new_alive) else 0.0
                    dps_inst = hp_loss / ema_dt
                    a_5 = min(1.0, ema_dt / 5.0)
                    a_15 = min(1.0, ema_dt / 15.0)
                    a_25 = min(1.0, ema_dt / 25.0)
                    a_90 = min(1.0, ema_dt / 90.0)
                    er.dps_taken_ema_5s = (1.0 - a_5) * er.dps_taken_ema_5s + a_5 * dps_inst
                    er.dps_taken_ema_25s = (1.0 - a_25) * er.dps_taken_ema_25s + a_25 * dps_inst
                    er.dps_taken_ema_90s = (1.0 - a_90) * er.dps_taken_ema_90s + a_90 * dps_inst
                    er.ammo_spent_ema_15s = (1.0 - a_15) * er.ammo_spent_ema_15s + a_15 * (ammo_burn / ema_dt)
                    team_hp_loss_tick[r_team] = team_hp_loss_tick.get(r_team, 0.0) + hp_loss
                    team_deaths_tick[r_team] = team_deaths_tick.get(r_team, 0.0) + died_now
                telemetry_cache[slot_key] = {"hp": new_hp, "ammo": new_ammo, "alive": new_alive}

            er.hp = new_hp
            er.max_hp = float(rob.get("max_hp", er.max_hp))
            er.alive = new_alive
            er.weakened = bool(rob.get("weakened", False))
            er.barrel_heat = float(rob.get("heat", er.barrel_heat))
            er.ammo = new_ammo
            er.respawn_timer_s = float(rob.get("respawn_timer", 0.0))
            er.buyback_count = int(rob.get("buyback_count", er.buyback_count))
            er.time_since_combat_s = float(rob.get("time_since_combat", er.time_since_combat_s))
            c_timer = float(rob.get("crossing_def_timer", 0.0))
            c_cnt = int(rob.get("crossing_buff_count", 0))
            er.crossing_buff_timer_s = c_timer
            er.crossing_def_bonus = (0.50 if c_cnt >= 2 else (0.25 if c_timer > 0.0 else 0.0))
            er.tunnel_cooling_timer_s = float(rob.get("tunnel_cooling_timer", 0.0))
            er.stance = str(rob.get("stance", er.stance))
            er.stance_switch_cd_s = float(rob.get("stance_cd", 0.0))
            er.is_moving = bool(rob.get("is_moving", er.current_node_idx != er.target_node_idx))
            er.capabilities = _CHASSIS_CAPS.get(arch, er.capabilities)

    if should_update_ema:
        a15 = min(1.0, ema_dt / 15.0)
        a60 = min(1.0, ema_dt / 60.0)
        for tm in ("red", "blue"):
            ts = engine.teams[tm]
            ts.team_hp_loss_ema_15s = (1.0 - a15) * ts.team_hp_loss_ema_15s + a15 * (team_hp_loss_tick[tm] / ema_dt)
            ts.team_hp_loss_ema_60s = (1.0 - a60) * ts.team_hp_loss_ema_60s + a60 * (team_hp_loss_tick[tm] / ema_dt)
            ts.team_ally_deaths_60s_ema = (1.0 - a60) * ts.team_ally_deaths_60s_ema + a60 * team_deaths_tick[tm]

    # Sync legal own-team XP/hit momentum (Table 5-14) so policy feels live combat trade momentum without radar!
    q_team = str(payload.get("team", "red"))
    if q_team in engine.teams and "own_xp_rate_60s" in payload:
        engine.teams[q_team].team_inf_xp_rate_60s = float(payload.get("own_xp_rate_60s", 0.0))

    # Mark absent 3v3 slots (e.g. red_heavy, blue_heavy) as dead/absent so RL doesn't hallucinate 400HP base campers
    for sk, er in engine.robots.items():
        if sk not in seen_slots:
            er.alive = False
            er.hp = 0.0
            er.respawn_timer_s = 999.0
            er.is_moving = False

    # Sync queried robot's exact telemetry
    s_info = payload.get("self", payload.get("sentry", {}))
    team = str(payload.get("team", "red"))
    slot = str(payload.get("slot", "sentry"))
    s_key = f"{team}_{slot}"
    if s_key in engine.robots:
        sr = engine.robots[s_key]
        sr.x = float(s_info.get("x", sr.x))
        sr.y = float(s_info.get("y", sr.y))
        sr.z = float(s_info.get("z", sr.z))
        sr.current_node_idx = int(s_info.get("node_idx", sr.current_node_idx))
        sr.hp = float(s_info.get("hp", sr.hp))
        sr.weakened = bool(s_info.get("weakened", sr.weakened))
        sr.barrel_heat = float(s_info.get("heat", sr.barrel_heat))
        sr.ammo = float(s_info.get("ammo", sr.ammo))
        sr.stance = str(s_info.get("stance", sr.stance))
        sr.stance_switch_cd_s = float(s_info.get("stance_cd", sr.stance_switch_cd_s))
        if isinstance(s_info.get("enh_budgets"), dict):
            eb = s_info["enh_budgets"]
            sr.enh_mobile_used_s = max(0.0, 15.0 - float(eb.get("enh_mobile", 15.0)))
            sr.enh_attack_used_s = max(0.0, 15.0 - float(eb.get("enh_attack", 15.0)))
            sr.enh_defense_used_s = max(0.0, 15.0 - float(eb.get("enh_defense", 15.0)))

    # Update STRICT SINGLE-ROBOT enemy belief table from THIS robot's own camera LOS only (ZERO radar, ZERO teammate visual sharing!)
    robot_id = str(payload.get("robot_id", f"{team}_{slot}"))
    prev_t = last_belief_sync_t.get(robot_id, -999.0)
    dt = max(0.25, t_now - prev_t) if (prev_t >= 0.0 and t_now > prev_t) else 3.0
    last_belief_sync_t[robot_id] = t_now
    own_base_x, own_base_y = (2.41, 7.50) if team == "red" else (25.59, 7.50)
    opp_team = "blue" if team == "red" else "red"

    spotted_by_slot: Dict[str, Dict[str, Any]] = {}
    for vc in payload.get("visual_contacts", []):
        v_arch = str(vc.get("archetype", "tunnel_infantry"))
        if v_arch == "tunnel_sentry":
            ek = f"{opp_team}_sentry"
        elif v_arch == "leg_infantry":
            ek = f"{opp_team}_infantry_1"
        else:
            ek = f"{opp_team}_infantry_2"
        spotted_by_slot[ek] = vc

    # Maintain independent per-robot belief dictionary so teammates never leak camera vision to each other!
    per_robot_store = telemetry_cache.setdefault("_beliefs_by_robot", {})
    r_mem: Dict[str, Dict[str, float]] = per_robot_store.setdefault(robot_id, {})
    beliefs = engine.enemy_beliefs_by_team.get(team, {})
    for ek, bel in beliefs.items():
        mem = r_mem.setdefault(
            ek,
            {"x": bel.est_x, "y": bel.est_y, "vx": 0.0, "vy": 0.0, "conf": 0.0, "age": 15.0, "dist": 20.0, "bcs": 0.0, "last_t": -99.0},
        )
        bel.seen_by_radar = False  # ZERO RADAR!
        bel.has_hp_info = False
        if ek in spotted_by_slot:
            vc = spotted_by_slot[ek]
            nx, ny = float(vc["x"]), float(vc["y"])
            prev_dist = float(((mem["x"] - own_base_x) ** 2 + (mem["y"] - own_base_y) ** 2) ** 0.5)
            new_dist = float(((nx - own_base_x) ** 2 + (ny - own_base_y) ** 2) ** 0.5)
            if mem["conf"] > 0.2 and mem["age"] <= 6.0:
                mem["vx"] = float(np.clip((nx - mem["x"]) / dt, -4.0, 4.0))
                mem["vy"] = float(np.clip((ny - mem["y"]) / dt, -4.0, 4.0))
                mem["bcs"] = float(np.clip((prev_dist - new_dist) / dt, -4.0, 4.0))
            else:
                mem["vx"] = 0.0
                mem["vy"] = 0.0
                mem["bcs"] = 0.0
            mem["x"], mem["y"] = nx, ny
            mem["dist"] = new_dist
            mem["last_t"] = t_now
            mem["age"] = 0.0
            mem["conf"] = 0.92
            bel.visible_now = True
            bel.est_alive = True
        else:
            mem["age"] = min(15.0, mem["age"] + dt)
            mem["conf"] = max(0.0, 0.92 * (1.0 - mem["age"] / 8.0))
            mem["vx"] *= 0.5
            mem["vy"] *= 0.5
            mem["bcs"] *= 0.5
            bel.visible_now = False
            bel.est_alive = mem["conf"] > 0.05
            if not bel.est_alive:
                mem["vx"] = 0.0
                mem["vy"] = 0.0
                mem["bcs"] = 0.0
        bel.prev_est_x, bel.prev_est_y = mem["x"], mem["y"]
        bel.est_x, bel.est_y = mem["x"], mem["y"]
        bel.est_vx, bel.est_vy = mem["vx"], mem["vy"]
        bel.dist_to_own_base = mem["dist"]
        bel.base_closing_speed = mem["bcs"]
        bel.last_sighting_t = mem["last_t"]
        bel.age_s = mem["age"]
        bel.confidence = mem["conf"]


def create_engine() -> RMUC2027Engine:
    eng = RMUC2027Engine(
        rules_path=SENTRY_RL_ROOT / "configs" / "rules_rmuc2027.yaml",
        map_path=SENTRY_RL_ROOT / "configs" / "map_rmuc2027.yaml",
        playbooks_path=SENTRY_RL_ROOT / "configs" / "playbooks.yaml",
        agent_team="red",
        seed=42,
    )
    eng.reset(seed=42)
    return eng


def _pick_onnx(model_dir: Path, candidates: Tuple[str, ...]) -> Path:
    for name in candidates:
        p = model_dir / name
        if p.exists():
            return p
    found = sorted(model_dir.glob("*.onnx"))
    if found:
        return found[0]
    return model_dir / candidates[0]


def _clean_v10_tag(onnx_path: Path) -> str:
    stem = onnx_path.stem
    for prefix in ("predator_", "spatial_actor_v10_3_", "spatial_actor_v10_", "spatial_v10_3_", "spatial_v10_", "v10_3_", "v10_"):
        if stem.startswith(prefix) and len(stem) > len(prefix):
            stem = stem[len(prefix):]
            break
    return stem[:20]


def _archetype_to_slot_idx(arch: str) -> int:
    if arch == "tunnel_sentry":
        return 0
    if arch == "leg_infantry":
        return 1
    return 2


class SpatialV10PolicyBackend:
    """v10 Spatial Squad ONNX Backend (19x28x15 spatial tensor + 48D ego vec + 98-sector pointer).

    Matches native_v10/rmuc_spatial_v10.cpp `write_team_obs` + trainer.py `_act_squad_sequential` 1:1:
      - Exact 180-deg Red/Blue ego mirroring (`419 - wc`)
      - Strict single-robot optical LOS memory (`mem_cell[3], mem_age[3], mem_hp[3]`, ZERO teammate sharing, ZERO radar)
      - Sequential 0x0301 `ch 6` 5x5 teammate target halo (+0.25 / +0.35 / +0.40) from Sentry -> Leg -> Tunnel
      - Strict official `ch 12` HP-healing zones only (`own_sup_b = 1.0`, alive `own_out_b = 0.5`, NO Base/Vantage)
      - Asymmetric Red-vs-Blue League matchup drawn WITHOUT replacement every match
    """

    @staticmethod
    def find_onnx_models(v10_dir: Path) -> List[Path]:
        if v10_dir is None or not v10_dir.is_dir():
            return []
        return sorted(p for p in v10_dir.glob("*.onnx") if p.is_file())

    def __init__(
        self,
        onnx_paths: List[Path],
        grid_npz: Path = SENTRY_RL_ROOT / "data" / "rmuc2027_spatial_grid.npz",
        sample_temp: float = 0.18,
        top_k: int = 3,
    ) -> None:
        if not onnx_paths:
            raise ValueError("SpatialV10PolicyBackend requires at least one ONNX model")
        self.grid_npz = Path(grid_npz)
        self.sample_temp = float(sample_temp)
        self.top_k = int(top_k)

        # Load spatial grid tables & symmetric 98-sector mapping (pure numpy)
        d = np.load(self.grid_npz)
        self.snapped = d["snapped"].astype(np.float32)               # [420, 3]
        self.walk_tun = d["walk_tunnel"].astype(np.uint8)            # [420]
        self.walk_leg = d["walk_leg"].astype(np.uint8)               # [420]
        self.zone_bits = d["zone_bits"].astype(np.uint16)            # [420]
        self.cover_density = d["cover_density"].astype(np.float32)   # [420]
        self.los = d["los"].astype(np.uint8)                         # [420, 420]
        self.los_red_out = d["los_red_outpost"].astype(np.uint8)     # [420]
        self.los_blue_out = d["los_blue_outpost"].astype(np.uint8)   # [420]
        self.dist_tun = d["dist_tunnel"].astype(np.float32)          # [420, 420]
        self.dist_leg = d["dist_leg"].astype(np.float32)             # [420, 420]
        self.valid_tun_cells = np.flatnonzero(self.walk_tun != 0).astype(np.int32)
        self.valid_leg_cells = np.flatnonzero(self.walk_leg != 0).astype(np.int32)
        self.world_idx_red = np.arange(V10_N, dtype=np.int32)
        self.world_idx_blue = np.arange(V10_N - 1, -1, -1, dtype=np.int32)

        self.tables = build_sector_tables(self.grid_npz)
        self.gather = self.tables["gather"].astype(np.float32)       # [98, 420]
        self.c2s = self.tables["cell_to_sector"].astype(np.int32)    # [420]

        # Load CPU-only onnxruntime sessions for every league member (auto-detects v10 vs v11 GRU+FineCell!)
        import onnxruntime as ort  # type: ignore

        so = ort.SessionOptions()
        so.intra_op_num_threads = 2
        so.inter_op_num_threads = 1
        self.models: List[Tuple[str, Any, Path, Dict[str, Any]]] = []
        self.models_by_style: Dict[str, Tuple[str, Any, Path, Dict[str, Any]]] = {}
        used_tags: Dict[str, int] = {}
        for p in onnx_paths:
            base_tag = _clean_v10_tag(p)
            cnt = used_tags.get(base_tag, 0)
            used_tags[base_tag] = cnt + 1
            tag = base_tag if cnt == 0 else f"{base_tag}_{cnt}"
            sess = ort.InferenceSession(str(p), sess_options=so, providers=["CPUExecutionProvider"])
            in_map = {inp.name: inp.shape for inp in sess.get_inputs()}
            out_names = [o.name for o in sess.get_outputs()]
            m_ch = int(in_map["spatial"][1]) if "spatial" in in_map and isinstance(in_map["spatial"][1], int) else 19
            m_vc = int(in_map["vec"][1]) if "vec" in in_map and isinstance(in_map["vec"][1], int) else 48
            has_gru = "h_in" in in_map
            gru_dim = int(in_map["h_in"][1]) if has_gru and isinstance(in_map["h_in"][1], int) else V11_GRU_DIM
            has_fine = "fine_logits" in out_names
            low_name = p.stem.lower()
            if any(k in low_name for k in ("blitz", "rush", "aggro")):
                style_key = "blitz"
            elif any(k in low_name for k in ("fortress", "def", "turtle", "control")):
                style_key = "fortress"
            elif any(k in low_name for k in ("balanced", "main", "real", "v15_2")):
                style_key = "balanced"
            else:
                style_key = tag.lower()
            spec = {"m_ch": m_ch, "m_vc": m_vc, "has_gru": has_gru, "gru_dim": gru_dim, "has_fine": has_fine, "out_names": out_names, "style": style_key}
            entry = (tag, sess, p, spec)
            self.models.append(entry)
            if style_key not in self.models_by_style:
                self.models_by_style[style_key] = entry
            ver = "v11 GRU+1m" if (has_gru and has_fine) else "v10"
            print(f"[RLBridge] Loaded {ver} Spatial ONNX [{tag} | style={style_key}]: {p.name} ({m_ch}ch/{m_vc}D)", flush=True)

        self.team_models: Dict[str, Tuple[str, Any, Path, Dict[str, Any]]] = {}
        self.team_requested_mode: Dict[str, str] = {"red": "auto", "blue": "auto"}
        self.team_active_style: Dict[str, str] = {"red": "balanced", "blue": "balanced"}
        self.rngs: Dict[str, np.random.Generator] = {}
        self.private_mem: Dict[str, Dict[str, Any]] = {}
        self.last_target_cell: Dict[str, int] = {}
        self.steps_since_change: Dict[str, int] = {}
        self.hold_time_s: Dict[str, float] = {}
        self.last_pos: Dict[str, Tuple[float, float]] = {}
        self.last_tick_t: Dict[str, float] = {}
        self.team_tick_targets: Dict[str, Dict[int, int]] = {"red": {}, "blue": {}}
        self.team_danger_map: Dict[str, np.ndarray] = {"red": np.zeros(V10_N, dtype=np.float32), "blue": np.zeros(V10_N, dtype=np.float32)}
        self.team_incoming_dps_ema: Dict[str, float] = {"red": 0.0, "blue": 0.0}
        self.prev_own_hp: Dict[str, Tuple[bool, float]] = {}
        self.prev_enemy_alive: Dict[str, Dict[int, bool]] = {"red": {0: True, 1: True, 2: True}, "blue": {0: True, 1: True, 2: True}}
        self.enemy_death_t: Dict[str, Dict[int, float]] = {"red": {0: -999.0, 1: -999.0, 2: -999.0}, "blue": {0: -999.0, 1: -999.0, 2: -999.0}}
        self.gru_h: Dict[str, np.ndarray] = {}
        self.was_in_own_sup: Dict[str, bool] = {}
        self.ooc_idle_s: Dict[str, float] = {}
        self.reset_match()

    def reset_match(self) -> None:
        self.private_mem.clear()
        self.last_target_cell.clear()
        self.steps_since_change.clear()
        self.hold_time_s.clear()
        self.last_pos.clear()
        self.last_tick_t.clear()
        self.team_tick_targets = {"red": {}, "blue": {}}
        self.team_danger_map = {"red": np.zeros(V10_N, dtype=np.float32), "blue": np.zeros(V10_N, dtype=np.float32)}
        self.team_incoming_dps_ema = {"red": 0.0, "blue": 0.0}
        self.prev_own_hp.clear()
        self.prev_enemy_alive = {"red": {0: True, 1: True, 2: True}, "blue": {0: True, 1: True, 2: True}}
        self.enemy_death_t = {"red": {0: -999.0, 1: -999.0, 2: -999.0}, "blue": {0: -999.0, 1: -999.0, 2: -999.0}}
        self.gru_h.clear()
        self.was_in_own_sup.clear()
        self.ooc_idle_s.clear()

        if len(self.models) >= 2:
            m_red, m_blue = random.sample(self.models, 2)
        else:
            m_red = m_blue = self.models[0]
        self.team_models = {"red": m_red, "blue": m_blue}
        self.team_auto_models = {"red": m_red, "blue": m_blue}
        self.team_requested_mode = {"red": "auto", "blue": "auto"}
        self.team_active_style = {
            "red": str(m_red[3].get("style", "balanced")),
            "blue": str(m_blue[3].get("style", "balanced")),
        }
        now_ns = time.time_ns()
        self.rngs = {
            "red": np.random.default_rng(int(now_ns & 0xFFFFFFFF)),
            "blue": np.random.default_rng(int((now_ns ^ 0x9E3779B9) & 0xFFFFFFFF)),
        }
        print(
            f"[RLBridge] v10 Spatial League Matchup: RED={m_red[0]}({self.team_active_style['red']}) vs BLUE={m_blue[0]}({self.team_active_style['blue']})",
            flush=True,
        )

    def set_team_tactical_mode(self, team: str, mode: str) -> str:
        """Hot-swap a team's active tactical policy mid-match or pre-match ('auto' | 'balanced' | 'blitz' | 'fortress')."""
        req = str(mode or "auto").strip().lower()
        if req not in ("auto", "balanced", "blitz", "fortress"):
            req = "auto"
        prev_req = self.team_requested_mode.get(team, "auto")
        if req == "auto":
            target_entry = self.team_auto_models.get(team, self.models[0])
            eff_style = str(target_entry[3].get("style", "balanced"))
        else:
            target_entry = self.models_by_style.get(req, self.models_by_style.get("balanced", self.models[0]))
            eff_style = req
        prev_entry = self.team_models.get(team)
        self.team_requested_mode[team] = req
        self.team_models[team] = target_entry
        self.team_active_style[team] = eff_style
        if prev_req != req or (prev_entry is not None and prev_entry[0] != target_entry[0]):
            # Gently damp stale GRU hidden states for this team so the new tactical doctrine takes effect cleanly
            for rid in list(self.gru_h.keys()):
                if rid.startswith(f"{team}_"):
                    self.gru_h[rid] = (self.gru_h[rid] * 0.35).astype(np.float32)
            print(
                f"[RLBridge] Tactical Switch: {team.upper()} mode={req} -> style={eff_style} ({target_entry[0]})",
                flush=True,
            )
        return eff_style

    def _pos_to_world_cell(self, x: float, y: float, z: float, is_leg: bool) -> int:
        walk = self.walk_leg if is_leg else self.walk_tun
        ix = max(0, min(V10_W - 1, int(math.floor(x))))
        iy = max(0, min(V10_H - 1, int(math.floor(y))))
        c0 = ix * V10_H + iy
        if walk[c0] and abs(float(self.snapped[c0, 2]) - z) < 0.30:
            return c0
        valid = self.valid_leg_cells if is_leg else self.valid_tun_cells
        pts = self.snapped[valid]
        d2 = (pts[:, 0] - x) ** 2 + (pts[:, 1] - y) ** 2 + 4.0 * (pts[:, 2] - z) ** 2
        return int(valid[int(np.argmin(d2))])

    def _update_private_memory(
        self,
        robot_id: str,
        elapsed_s: float,
        visual_contacts: list,
        enemy_alive_by_slot: Dict[int, bool],
        enemy_hp_frac_by_slot: Dict[int, float],
    ) -> Tuple[Dict[str, Any], float]:
        mem = self.private_mem.get(robot_id)
        if mem is None:
            mem = {
                "cell": [-1, -1, -1],
                "x": [0.0, 0.0, 0.0],
                "y": [0.0, 0.0, 0.0],
                "vx": [0.0, 0.0, 0.0],
                "vy": [0.0, 0.0, 0.0],
                "age": [99.0, 99.0, 99.0],
                "hp": [1.0, 1.0, 1.0],
                "spinning": [False, False, False],
                "spindown": [False, False, False],
                "vis_now": [False, False, False],
                "last_t": -999.0,
            }
            self.private_mem[robot_id] = mem

        prev_t = float(mem["last_t"])
        dt = max(0.0, elapsed_s - prev_t) if (prev_t >= 0.0 and elapsed_s >= prev_t) else 1.5
        mem["last_t"] = elapsed_s

        for ek in range(3):
            mem["age"][ek] = min(99.0, float(mem["age"][ek]) + dt)
            mem["vis_now"][ek] = False

        # Strictly THIS robot's own onboard optical LOS visual_contacts (ZERO teammate sharing!)
        for vc in visual_contacts:
            ek = _archetype_to_slot_idx(str(vc.get("archetype", "tunnel_infantry")))
            ex = float(vc.get("x", 0.0))
            ey = float(vc.get("y", 0.0))
            ez = float(vc.get("z", 0.0))
            ec = self._pos_to_world_cell(ex, ey, ez, is_leg=(ek == 1))
            mem["cell"][ek] = ec
            mem["x"][ek] = ex
            mem["y"][ek] = ey
            mem["vx"][ek] = float(vc.get("vx", 0.0))
            mem["vy"][ek] = float(vc.get("vy", 0.0))
            mem["spinning"][ek] = bool(vc.get("is_spinning", False))
            mem["spindown"][ek] = bool(vc.get("spin_down", False))
            mem["age"][ek] = 0.0
            mem["vis_now"][ek] = True
            if "hp_frac" in vc:
                mem["hp"][ek] = float(np.clip(float(vc["hp_frac"]), 0.0, 1.0))
            else:
                mem["hp"][ek] = float(enemy_hp_frac_by_slot.get(ek, 1.0))

        # Immediately clear memory of any dead enemy (public referee 0x0003 HP==0 -> never chase 12s ghosts!)
        for ek in range(3):
            if not enemy_alive_by_slot.get(ek, True):
                mem["vis_now"][ek] = False
                mem["age"][ek] = 99.0
                mem["cell"][ek] = -1
                mem["vx"][ek] = 0.0
                mem["vy"][ek] = 0.0
                mem["spinning"][ek] = False
                mem["spindown"][ek] = False

        return mem, dt

    def build_obs(
        self,
        payload: Dict[str, Any],
    ) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, Dict[str, Any]]:
        """Build exact [1,19,28,15] spatial, [1,48] vec, [1,420] cell_mask, [1,6] stance_mask, [1,3] econ_mask."""
        team = str(payload.get("team", "red"))
        opp = "blue" if team == "red" else "red"
        flip = (team == "blue")
        robot_id = str(payload.get("robot_id", f"{team}_sentry"))
        slot_str = str(payload.get("slot", "sentry"))
        slot_idx = SLOT_TO_IDX.get(slot_str, _archetype_to_slot_idx(str(payload.get("archetype", "tunnel_sentry"))))
        is_leg = (slot_idx == 1)
        elapsed_s = float(payload.get("elapsed_s", 0.0))

        # Detect new decision tick for this team so sequential 0x0301 halos & legal incoming-dmg maps update cleanly!
        # Lowered threshold to 0.10s to support 2 Hz + 0.18s event-driven decision bursts!
        prev_team_t = self.last_tick_t.get(team, -999.0)
        new_team_tick = (abs(elapsed_s - prev_team_t) > 0.10 or elapsed_s < prev_team_t - 0.5)
        dt_team = max(0.1, elapsed_s - prev_team_t) if (prev_team_t >= 0.0 and elapsed_s >= prev_team_t) else 1.5
        if new_team_tick:
            self.team_tick_targets[team] = {}
            self.last_tick_t[team] = elapsed_s

        # Parse own-team robot states & legal enemy alive status (NEVER read enemy x/y/z from robots list!)
        own_robots: Dict[int, Dict[str, Any]] = {}
        enemy_alive_by_slot: Dict[int, bool] = {0: True, 1: True, 2: True}
        enemy_hp_frac_by_slot: Dict[int, float] = {0: 1.0, 1: 1.0, 2: 1.0}
        enemy_lvl_by_slot: Dict[int, int] = {0: 10, 1: 1, 2: 1}
        for rob in payload.get("robots", []):
            r_tm = str(rob.get("team", ""))
            r_slot = _archetype_to_slot_idx(str(rob.get("archetype", "tunnel_infantry")))
            if r_tm == team:
                own_robots[r_slot] = rob
            elif r_tm == opp:
                enemy_alive_by_slot[r_slot] = bool(rob.get("alive", True))
                ehp = float(rob.get("hp", 150.0))
                emhp = max(1.0, float(rob.get("max_hp", 150.0)))
                enemy_hp_frac_by_slot[r_slot] = float(np.clip(ehp / emhp, 0.0, 1.0))
                enemy_lvl_by_slot[r_slot] = int(rob.get("level", 10 if r_slot == 0 else 1))

        # Track legal public referee enemy death timestamps (alive True -> False transition)
        if new_team_tick:
            prev_ea = self.prev_enemy_alive[team]
            dt_map = self.enemy_death_t[team]
            for ek in range(3):
                cur_al = bool(enemy_alive_by_slot.get(ek, True))
                if prev_ea.get(ek, True) and not cur_al:
                    dt_map[ek] = elapsed_s
                elif cur_al:
                    dt_map[ek] = -999.0
                prev_ea[ek] = cur_al

        # Strictly legal own-team incoming-damage tracking (0x0206 + 0x0301, ZERO dmg_dealt leak!)
        if new_team_tick:
            dmap = self.team_danger_map[team]
            dmap *= math.exp(-dt_team / 15.0)
            tot_dmg = 0.0
            exposed_cnt = 0
            for oslot, orob in own_robots.items():
                oid = str(orob.get("id", f"{team}_{oslot}"))
                oal = bool(orob.get("alive", False))
                ohp = float(orob.get("hp", 0.0))
                prev_al, prev_hp = self.prev_own_hp.get(oid, (oal, ohp))
                self.prev_own_hp[oid] = (oal, ohp)
                if prev_al and prev_hp > ohp:
                    dlost = max(0.0, prev_hp - ohp)
                    tot_dmg += dlost
                    oc = self._pos_to_world_cell(float(orob.get("x", 0.0)), float(orob.get("y", 0.0)), float(orob.get("z", 0.0)), is_leg=(oslot == 1))
                    dmap[oc] = min(1.0, float(dmap[oc]) + dlost / 100.0)
                if oal and float(orob.get("time_since_combat", 99.0)) < 2.2:
                    exposed_cnt += 1
            if exposed_cnt > 0 or tot_dmg > 0.1:
                inst_dps = (tot_dmg / dt_team) / float(max(1, exposed_cnt))
                alpha_e = min(0.5, dt_team / 12.0)
                self.team_incoming_dps_ema[team] = (1.0 - alpha_e) * self.team_incoming_dps_ema[team] + alpha_e * inst_dps
            else:
                self.team_incoming_dps_ema[team] *= math.exp(-dt_team / 45.0)

        s_info = payload.get("self", {})
        r_rob = own_robots.get(slot_idx, {})

        rx = float(s_info.get("x", r_rob.get("x", 2.5 if not flip else 25.5)))
        ry = float(s_info.get("y", r_rob.get("y", 1.5 if not flip else 13.5)))
        rz = float(s_info.get("z", r_rob.get("z", 0.0)))
        r_cell = self._pos_to_world_cell(rx, ry, rz, is_leg=is_leg)
        r_alive = bool(s_info.get("alive", r_rob.get("alive", True)))
        r_weak = bool(s_info.get("weakened", r_rob.get("weakened", False)))
        r_max_hp = max(1.0, float(s_info.get("max_hp", r_rob.get("max_hp", 400.0 if slot_idx == 0 else (225.0 if slot_idx == 1 else 250.0)))))
        r_hp = float(s_info.get("hp", r_rob.get("hp", r_max_hp)))
        r_ammo_max = 500.0 if slot_idx == 0 else 250.0
        r_ammo = float(s_info.get("ammo", r_rob.get("ammo", 0.0)))
        r_heat_lim = max(1.0, float(s_info.get("heat_limit", 260.0 if slot_idx == 0 else 200.0)))
        r_heat = float(s_info.get("heat", r_rob.get("heat", 0.0)))
        r_invuln = float(s_info.get("invuln_timer", 0.0))
        r_respawn_timer = float(s_info.get("respawn_timer", r_rob.get("respawn_timer", 0.0)))
        r_buyback_cnt = int(s_info.get("buyback_count", r_rob.get("buyback_count", 0)))
        r_sen_free_bank = float(s_info.get("sentry_free_ammo_bank", r_rob.get("sentry_free_ammo_bank", 0.0)))
        r_tsc = float(s_info.get("time_since_combat", r_rob.get("time_since_combat", 99.0)))
        r_rh_cd = float(s_info.get("remote_heal_cd", 0.0))
        r_rh_uses = int(s_info.get("remote_heal_uses", 0))
        r_stance_idx = STANCE_TO_IDX.get(str(s_info.get("stance", r_rob.get("stance", "mobile"))), 0)
        r_stance_cd = float(s_info.get("stance_cd", r_rob.get("stance_cd", 0.0)))
        eb = s_info.get("enh_budgets", {})
        r_enh = [
            float(eb.get("enh_mobile", 15.0)) if isinstance(eb, dict) else 15.0,
            float(eb.get("enh_attack", 15.0)) if isinstance(eb, dict) else 15.0,
            float(eb.get("enh_defense", 15.0)) if isinstance(eb, dict) else 15.0,
        ]
        r_cross_timer = float(s_info.get("crossing_def_timer", r_rob.get("crossing_def_timer", 0.0)))
        r_cross_cnt = int(s_info.get("crossing_buff_count", r_rob.get("crossing_buff_count", 0)))
        r_tun_cool = float(s_info.get("tunnel_cooling_timer", r_rob.get("tunnel_cooling_timer", 0.0)))
        r_is_moving = bool(r_rob.get("is_moving", False))
        r_is_spinning = bool(s_info.get("is_spinning", r_rob.get("is_spinning", False)))
        r_spin_down = float(s_info.get("spin_down_timer", r_rob.get("spin_down_timer", 0.0)))
        r_recent_dmg_2s = float(s_info.get("recent_dmg_taken_2s", r_rob.get("recent_dmg_taken_2s", 0.0)))
        r_level = int(s_info.get("level", r_rob.get("level", 10 if slot_idx == 0 else 1)))
        r_xp = float(s_info.get("xp", r_rob.get("xp", 0.0)))

        # Private optical memory update (strictly single-robot visual_contacts)
        mem, dt = self._update_private_memory(
            robot_id,
            elapsed_s,
            payload.get("visual_contacts", []),
            enemy_alive_by_slot,
            enemy_hp_frac_by_slot,
        )

        # Track stationary hold_time_s
        prev_xy = self.last_pos.get(robot_id)
        self.last_pos[robot_id] = (rx, ry)
        if prev_xy is None:
            self.hold_time_s[robot_id] = 0.0
        else:
            moved_d = math.hypot(rx - prev_xy[0], ry - prev_xy[1])
            if (not r_is_moving) or moved_d < 0.20:
                self.hold_time_s[robot_id] = min(10.0, self.hold_time_s.get(robot_id, 0.0) + dt)
            else:
                self.hold_time_s[robot_id] = 0.0
        r_hold_s = self.hold_time_s[robot_id]
        r_tgt_cell = self.last_target_cell.get(robot_id, -1)

        # Match & team referee telemetry
        m = payload.get("match", {})
        teams_d = m.get("teams", {})
        own_t = teams_d.get(team, {})
        opp_t = teams_d.get(opp, {})
        ter_d = m.get("territories", {})

        own_gold = float(own_t.get("gold", 800.0))
        own_ctrl = float(own_t.get("control", 0.0))
        opp_ctrl = float(opp_t.get("control", 0.0))
        own_out_hp = float(own_t.get("outpost_hp", 1000.0))
        opp_out_hp = float(opp_t.get("outpost_hp", 1000.0))
        own_base_hp = float(own_t.get("base_hp", 10000.0))
        opp_base_hp = float(opp_t.get("base_hp", 10000.0))
        own_base_open = bool(own_t.get("base_armor_open", own_base_hp <= 4000.0))
        opp_base_open = bool(opp_t.get("base_armor_open", opp_base_hp <= 4000.0))
        own_fort_prog = float(own_t.get("fortress_breach_progress", 0.0))
        opp_fort_prog = float(opp_t.get("fortress_breach_progress", 0.0))

        own_out_owner = str(ter_d.get(f"{team}_outpost", team))
        opp_out_owner = str(ter_d.get(f"{opp}_outpost", opp))
        own_base_owner = str(ter_d.get(f"{team}_base", team))
        opp_base_owner = str(ter_d.get(f"{opp}_base", opp))

        # Action masks: stance [6], econ [3]
        sm = np.zeros(6, dtype=np.float32)
        if slot_idx == 0:
            if (not r_alive) or r_weak or r_stance_cd > 0.05:
                sm[r_stance_idx] = 1.0
            else:
                for s in range(6):
                    sm[s] = 1.0 if (s < 3 or r_enh[s - 3] > 0.1) else 0.0
        else:
            sm[0] = 1.0

        em = np.zeros(3, dtype=np.float32)
        em[0] = 1.0
        mins = max(1, math.ceil(max(1.0, elapsed_s) / 60.0))
        bb_lv = 1 if slot_idx == 0 else max(1, min(10, int(r_level)))
        own_urgent = (0.0 < own_out_hp < 500.0) or (own_fort_prog > 0.5) or own_base_open
        early_bb_ok = (elapsed_s >= 60.0) or own_urgent
        ammo_pad = 140.0 if (elapsed_s < 180.0 and (not own_urgent) and r_respawn_timer < 20.0) else 0.0
        if (not r_alive) and early_bb_ok and own_gold >= (mins * 80.0 + bb_lv * 20.0 + ammo_pad):
            em[1] = 1.0
        if (
            r_alive
            and (not r_weak)
            and r_tsc >= 6.0
            and r_rh_cd <= 0.0
            and r_rh_uses < 5
            and r_hp < r_max_hp * 0.55
            and own_gold >= (50.0 + mins * 20.0)
        ):
            em[2] = 1.0

        # Own allies (ordered by slot != slot_idx, exact match to rmuc_spatial_v10.cpp!)
        ally_slots = [s for s in (0, 1, 2) if s != slot_idx]
        allies: List[Dict[str, Any]] = []
        for aslot in ally_slots:
            ar = own_robots.get(aslot)
            if ar is not None:
                a_id = str(ar.get("id", f"{team}_{aslot}"))
                a_x = float(ar.get("x", rx))
                a_y = float(ar.get("y", ry))
                a_z = float(ar.get("z", 0.0))
                a_cell = self._pos_to_world_cell(a_x, a_y, a_z, is_leg=(aslot == 1))
                a_mhp = max(1.0, float(ar.get("max_hp", 400.0 if aslot == 0 else (225.0 if aslot == 1 else 250.0))))
                a_tgt = self.team_tick_targets.get(team, {}).get(aslot, self.last_target_cell.get(a_id, a_cell))
                allies.append({
                    "slot": aslot,
                    "id": a_id,
                    "alive": bool(ar.get("alive", False)),
                    "weakened": bool(ar.get("weakened", False)),
                    "hp": float(ar.get("hp", 0.0)),
                    "max_hp": a_mhp,
                    "ammo": float(ar.get("ammo", 0.0)),
                    "ammo_max": 500.0 if aslot == 0 else 250.0,
                    "x": a_x,
                    "y": a_y,
                    "cell": a_cell,
                    "target_cell": a_tgt,
                })
            else:
                allies.append({
                    "slot": aslot,
                    "id": f"{team}_{aslot}",
                    "alive": False,
                    "weakened": False,
                    "hp": 0.0,
                    "max_hp": 250.0,
                    "ammo": 0.0,
                    "ammo_max": 250.0,
                    "x": rx,
                    "y": ry,
                    "cell": r_cell,
                    "target_cell": r_cell,
                })

        # Known enemies from THIS robot's private optical memory only
        known_e_cells: List[int] = []
        primary_e_cell = -1
        primary_e_d = 1e9
        for ek in range(3):
            mc = int(mem["cell"][ek])
            if mc >= 0 and float(mem["age"][ek]) < 8.0:
                known_e_cells.append(mc)
                d_e = math.hypot(float(mem["x"][ek]) - rx, float(mem["y"][ek]) - ry)
                if d_e < primary_e_d:
                    primary_e_d = d_e
                    primary_e_cell = mc

        # Precompute ally firing angles to primary_e_cell for ch 10 crossfire geometry
        ally_ang = [0.0, 0.0]
        ally_has_line = [False, False]
        if primary_e_cell >= 0:
            ex = float(self.snapped[primary_e_cell, 0])
            ey = float(self.snapped[primary_e_cell, 1])
            for a_i, al in enumerate(allies):
                if al["alive"] and not al["weakened"]:
                    tc = int(al["target_cell"])
                    ref_c = tc if math.hypot(float(self.snapped[tc, 0]) - ex, float(self.snapped[tc, 1]) - ey) <= 7.5 else int(al["cell"])
                    da = math.hypot(float(self.snapped[ref_c, 0]) - ex, float(self.snapped[ref_c, 1]) - ey)
                    if da <= 8.0:
                        ally_ang[a_i] = math.atan2(float(self.snapped[ref_c, 1]) - ey, float(self.snapped[ref_c, 0]) - ex)
                        ally_has_line[a_i] = True

        # Ego-mirrored zone bits
        own_sup_b = Z_BLUE_SUP if flip else Z_RED_SUP
        enemy_sup_b = Z_RED_SUP if flip else Z_BLUE_SUP
        own_base_b = Z_BLUE_BASE if flip else Z_RED_BASE
        own_out_b = Z_BLUE_OUT if flip else Z_RED_OUT
        opp_out_b = Z_RED_OUT if flip else Z_BLUE_OUT
        own_cb_b = Z_BLUE_CBUFF if flip else Z_RED_CBUFF
        opp_cb_b = Z_RED_CBUFF if flip else Z_BLUE_CBUFF
        own_fort_b = Z_BLUE_FORT if flip else Z_RED_FORT
        opp_fort_b = Z_RED_FORT if flip else Z_BLUE_FORT
        own_fort_act = (own_out_owner != team)
        # Light up Enemy Fortress whenever capturing Base Territory (+3 ctrl/s) OR breaching Base Armor (>=180s) is live!
        opp_fort_breachable = (
            opp_out_hp <= 0.0
            and opp_out_owner == team
            and (opp_base_owner != team or (elapsed_s >= 180.0 and not opp_base_open))
        )

        w_idx = self.world_idx_blue if flip else self.world_idx_red

        def _to_ego(wc: int) -> int:
            return (V10_N - 1 - wc) if flip else wc

        walk_ego = (self.walk_leg if is_leg else self.walk_tun)[w_idx] != 0
        zb_ego = self.zone_bits[w_idx]
        ok_cell = walk_ego & ((zb_ego & enemy_sup_b) == 0)

        # Legal cell action mask [420] + strictly legal anti-ramming, full-HP Supply exit, and empty-ammo rearm guards!
        own_sup_wx = 25.5 if flip else 2.5
        own_sup_wy = 13.5 if flip else 1.5
        in_own_sup_now = bool((int(self.zone_bits[r_cell]) & own_sup_b) != 0)
        enemy_near_own_sup = False
        for ek in range(3):
            if mem["vis_now"][ek] and math.hypot(float(mem["x"][ek]) - own_sup_wx, float(mem["y"][ek]) - own_sup_wy) <= 8.0:
                enemy_near_own_sup = True
                break
        if (not enemy_near_own_sup) and bool(own_t.get("radar_on", False)):
            for rc_d in own_t.get("radar_own_half_contacts", []):
                if isinstance(rc_d, dict) and float(rc_d.get("age", 99.0)) < 3.5:
                    if math.hypot(float(rc_d.get("x", 14.0)) - own_sup_wx, float(rc_d.get("y", 7.5)) - own_sup_wy) <= 8.0:
                        enemy_near_own_sup = True
                        break
        need_hp_heal = (r_hp < r_max_hp * 0.88)
        need_ammo_refill = (
            (r_ammo < 45.0 and own_gold >= 100.0) if slot_idx > 0
            else (r_ammo < 80.0 and r_sen_free_bank >= 40.0)
        )
        fully_ready_leave_sup = (
            r_alive and (not r_weak) and (not need_hp_heal) and (not need_ammo_refill) and (not enemy_near_own_sup)
        )
        # Soft-reset stale "hide in Supply" GRU attractor when finishing a heal/rearm in Own Supply!
        if fully_ready_leave_sup and self.was_in_own_sup.get(robot_id, False) and robot_id in self.gru_h:
            self.gru_h[robot_id] = (self.gru_h[robot_id] * 0.35).astype(np.float32)
        self.was_in_own_sup[robot_id] = in_own_sup_now

        # Track out-of-combat idle duration at non-capturing spots to break GRU fixed-point statues!
        cur_zb = int(self.zone_bits[r_cell])
        is_capturing_obj = (
            ((cur_zb & opp_out_b) != 0 and opp_out_owner != team)
            or ((cur_zb & opp_cb_b) != 0 and opp_out_owner != team)
            or ((cur_zb & own_out_b) != 0 and (own_out_owner != team or own_out_hp <= 0.0))
            or ((cur_zb & own_cb_b) != 0 and (own_out_owner != team or own_out_hp <= 0.0))
            or ((cur_zb & opp_fort_b) != 0 and opp_fort_breachable)
        )
        any_vis_now = any(bool(mem["vis_now"][ek]) for ek in range(3))
        in_own_out_now = bool((cur_zb & own_out_b) != 0)
        # Don't squat passively under Own Outpost at full HP when uncontested; also break any non-capturing OOC statue!
        passive_own_out_squat = (
            slot_idx == 0
            and in_own_out_now
            and r_hp >= r_max_hp * 0.88
            and (not is_capturing_obj)
            and (not any_vis_now)
            and r_hold_s >= 2.0
        )
        if r_alive and (not r_weak) and (not in_own_sup_now) and (not is_capturing_obj) and (
            passive_own_out_squat or ((not any_vis_now) and r_tsc >= 3.0 and r_hold_s >= 2.0)
        ):
            self.ooc_idle_s[robot_id] = min(20.0, self.ooc_idle_s.get(robot_id, 0.0) + dt)
        else:
            self.ooc_idle_s[robot_id] = 0.0
        stale_idle_break = (self.ooc_idle_s.get(robot_id, 0.0) >= 3.5)

        if r_alive and r_weak:
            ok_cure = ((zb_ego & (own_sup_b | own_base_b)) != 0) | (((zb_ego & own_out_b) != 0) & (own_out_hp > 0.0))
            cm = (ok_cell & ok_cure).astype(np.float32)
        elif r_alive and slot_idx > 0 and r_ammo <= 12.0 and own_gold >= 80.0 and float(own_t.get("ammo_17mm_bought", 0.0)) < 990.0 and (not is_capturing_obj):
            # Infantry near-empty (<=12 rds) with gold>=80: route to a legal ammo exchange zone before running gun-locked!
            own_vant_b = Z_BLUE_VANT if flip else Z_RED_VANT
            ok_rearm = ((zb_ego & (own_sup_b | own_base_b | own_vant_b)) != 0) | (((zb_ego & own_out_b) != 0) & (own_out_hp > 0.0))
            cm = (ok_cell & ok_rearm).astype(np.float32)
        else:
            ok_filtered = ok_cell.copy()
            # Never camp inside Own Supply or its immediate 1m corner apron (ego_x < 4.5, ego_y < 5.0) when healthy & supplied!
            if fully_ready_leave_sup:
                ego_xs = (28.0 - self.snapped[w_idx, 0]) if flip else self.snapped[w_idx, 0]
                ego_ys = (15.0 - self.snapped[w_idx, 1]) if flip else self.snapped[w_idx, 1]
                in_sup_apron = ((zb_ego & own_sup_b) != 0) | ((ego_xs < 4.5) & (ego_ys < 5.0))
                no_sup = ok_filtered & (~in_sup_apron)
                if np.any(no_sup):
                    ok_filtered = no_sup
            # Break out-of-combat fixed-point statue idling & full-HP passive Own-Outpost squatting!
            if stale_idle_break:
                wcx_f = self.snapped[w_idx, 0]
                wcy_f = self.snapped[w_idx, 1]
                away_cur = ok_filtered & (np.hypot(wcx_f - rx, wcy_f - ry) >= 2.4)
                if passive_own_out_squat:
                    away_cur = away_cur & ((zb_ego & own_out_b) == 0)
                if np.any(away_cur):
                    ok_filtered = away_cur
            wcx_all = self.snapped[w_idx, 0]
            wcy_all = self.snapped[w_idx, 1]
            wcz_all = self.snapped[w_idx, 2]
            for ek in range(3):
                if mem["vis_now"][ek] and int(mem["cell"][ek]) >= 0:
                    ex_v = float(mem["x"][ek])
                    ey_v = float(mem["y"][ek])
                    ez_v = float(self.snapped[int(mem["cell"][ek]), 2])
                    too_close = (np.hypot(wcx_all - ex_v, wcy_all - ey_v) < 1.60) & (np.abs(wcz_all - ez_v) < 0.30)
                    ok_filtered &= (~too_close)
            cm = (ok_filtered if np.any(ok_filtered) else ok_cell).astype(np.float32)
        if float(cm.sum()) < 0.5:
            cm[_to_ego(r_cell)] = 1.0

        # Spatial tensor [19, 420] -> reshaped to [1, 19, 28, 15]
        sp_flat = np.zeros((V10_OBS_CH, V10_N), dtype=np.float32)
        wcx = self.snapped[w_idx, 0]
        wcy = self.snapped[w_idx, 1]

        sp_flat[0] = ok_cell.astype(np.float32)
        sp_flat[1] = self.snapped[w_idx, 2] / 0.80
        sp_flat[2] = self.cover_density[w_idx]

        # ch 9: enemy_los_count (realistic 5.0m 17mm auto-aim envelope)
        if known_e_cells:
            e_cnt = np.zeros(V10_N, dtype=np.float32)
            for ke in known_e_cells:
                has_l = self.los[w_idx, ke] != 0
                d_ke = np.hypot(wcx - float(self.snapped[ke, 0]), wcy - float(self.snapped[ke, 1]))
                e_cnt += (has_l & (d_ke <= 5.0)).astype(np.float32)
            sp_flat[9] = np.where(ok_cell, np.minimum(1.0, e_cnt / 3.0), 0.0)

        # ch 10: crossfire_opportunity (within 5.0m)
        if primary_e_cell >= 0 and (ally_has_line[0] or ally_has_line[1]):
            ex = float(self.snapped[primary_e_cell, 0])
            ey = float(self.snapped[primary_e_cell, 1])
            d_pe = np.hypot(wcx - ex, wcy - ey)
            xf_ok = ok_cell & (self.los[w_idx, primary_e_cell] != 0) & (d_pe >= 1.5) & (d_pe <= 5.0)
            if np.any(xf_ok):
                my_ang = np.arctan2(wcy - ey, wcx - ex)
                best_xf = np.zeros(V10_N, dtype=np.float32)
                for a_i in range(2):
                    if not ally_has_line[a_i]:
                        continue
                    diff = (my_ang - ally_ang[a_i] + math.pi) % (2.0 * math.pi) - math.pi
                    dth = np.abs(diff)
                    valid_a = xf_ok & (dth >= 0.70) & (dth <= 2.75)
                    val_a = np.where(valid_a, np.sin(np.minimum(dth, math.pi * 0.5)), 0.0).astype(np.float32)
                    best_xf = np.maximum(best_xf, val_a)
                sp_flat[10] = best_xf

        # ch 11: own_los_now (5.0m)
        d_self = np.hypot(wcx - rx, wcy - ry)
        sp_flat[11] = np.where(ok_cell & (self.los[r_cell, w_idx] != 0) & (d_self <= 5.0), 1.0, 0.0)

        # ch 12..16: Zone channels (ch 12 STRICTLY official HP-healing zones only: own_sup=1.0, alive own_out=0.5!)
        sp_flat[12] = np.where(
            (zb_ego & own_sup_b) != 0,
            1.0,
            np.where(((zb_ego & own_out_b) != 0) & (own_out_hp > 0.0), 0.5, 0.0),
        )
        sp_flat[13] = ((zb_ego & (own_out_b | own_cb_b)) != 0).astype(np.float32)
        sp_flat[14] = ((zb_ego & (opp_out_b | opp_cb_b)) != 0).astype(np.float32)
        sp_flat[15] = np.where((zb_ego & own_fort_b) != 0, 1.0 if own_fort_act else 0.35, 0.0)
        sp_flat[16] = np.where((zb_ego & opp_fort_b) != 0, 1.0 if opp_fort_breachable else 0.35, 0.0)

        # ch 17: travel distance gradient from self
        pd = (self.dist_leg if is_leg else self.dist_tun)[r_cell, w_idx]
        sp_flat[17] = np.where(ok_cell, np.maximum(0.0, 1.0 - np.minimum(24.0, pd) / 24.0), 0.0)
        # ch 21: strictly legal own-team incoming-damage danger heatmap
        sp_flat[21] = np.minimum(1.0, self.team_danger_map[team][w_idx])

        # Dynamic robot positions & targets (ch 3..8, ch 18)
        sp_flat[3, _to_ego(r_cell)] = 1.0
        if r_tgt_cell >= 0:
            sp_flat[18, _to_ego(r_tgt_cell)] = 1.0
        for ai, al in enumerate(allies):
            if al["alive"]:
                sp_flat[4 + ai, _to_ego(int(al["cell"]))] = float(al["hp"] / al["max_hp"])

        # ch 6: Sequential 0x0301 Human-Infantry-ONLY teammate target halo (Leg -> Tunnel);
        # Autonomous Sentry (slot_idx == 0) NEVER sends or receives ch 6 intent!
        if slot_idx > 0:
            ch6_2d = sp_flat[6].reshape(V10_W, V10_H)
            for al in allies:
                al_sl = int(al["slot"])
                if al_sl > 0 and al_sl < slot_idx and al["alive"]:
                    u_wc = self.team_tick_targets.get(team, {}).get(al_sl, int(al["target_cell"]))
                    u_ec = _to_ego(int(u_wc))
                    x0, y0 = u_ec // V10_H, u_ec % V10_H
                    ch6_2d[max(0, x0 - 2):min(V10_W, x0 + 3), max(0, y0 - 2):min(V10_H, y0 + 3)] += 0.25
                    ch6_2d[max(0, x0 - 1):min(V10_W, x0 + 2), max(0, y0 - 1):min(V10_H, y0 + 2)] += 0.35
                    ch6_2d[x0, y0] += 0.40

        # ch 7..8 + v11 ch 19..20: own private optical enemies, vulnerability & 2.5s escape prediction!
        any_vis_low_hp = False
        any_vis_nonspin = False
        any_vis_retreating = False
        opp_sup_wx = 2.5 if flip else 25.5
        opp_sup_wy = 1.5 if flip else 13.5
        ch19_2d = sp_flat[19].reshape(V10_W, V10_H)
        ch20_2d = sp_flat[20].reshape(V10_W, V10_H)
        for ek in range(3):
            mc = int(mem["cell"][ek])
            if mc < 0:
                continue
            ec_e = _to_ego(mc)
            if mem["vis_now"][ek]:
                ehp_f = float(mem["hp"][ek])
                sp_flat[7, ec_e] = 0.5 + 0.5 * (1.0 - ehp_f)
                vuln = 0.0
                if ehp_f < 0.50:
                    vuln += 0.50
                if ehp_f < 0.48:
                    any_vis_low_hp = True
                if (not bool(mem["spinning"][ek])) or bool(mem["spindown"][ek]):
                    vuln += 0.50
                    any_vis_nonspin = True
                if vuln > 0.01:
                    vuln = min(1.0, vuln)
                    ex0, ey0 = ec_e // V10_H, ec_e % V10_H
                    ch19_2d[ex0, ey0] = max(float(ch19_2d[ex0, ey0]), vuln)
                    for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        nx, ny = ex0 + dx, ey0 + dy
                        if 0 <= nx < V10_W and 0 <= ny < V10_H:
                            ch19_2d[nx, ny] = max(float(ch19_2d[nx, ny]), 0.45 * vuln)
            if float(mem["age"][ek]) < 12.0:
                dec = math.exp(-float(mem["age"][ek]) / 6.0)
                if dec > sp_flat[8, ec_e]:
                    sp_flat[8, ec_e] = dec
            if float(mem["age"][ek]) < 4.0:
                evx, evy = float(mem["vx"][ek]), float(mem["vy"][ek])
                if math.hypot(evx, evy) > 0.35:
                    px = float(np.clip(float(mem["x"][ek]) + evx * 2.5, 0.5, 27.5))
                    py = float(np.clip(float(mem["y"][ek]) + evy * 2.5, 0.5, 14.5))
                    pred_wc = self._pos_to_world_cell(px, py, 0.0, is_leg=False)
                    pred_ec = _to_ego(pred_wc)
                    pv = 0.90 * math.exp(-float(mem["age"][ek]) / 3.0)
                    px0, py0 = pred_ec // V10_H, pred_ec % V10_H
                    ch20_2d[px0, py0] = max(float(ch20_2d[px0, py0]), pv)
                    for dx in (-1, 0, 1):
                        for dy in (-1, 0, 1):
                            if dx == 0 and dy == 0:
                                continue
                            nx, ny = px0 + dx, py0 + dy
                            if 0 <= nx < V10_W and 0 <= ny < V10_H:
                                ch20_2d[nx, ny] = max(float(ch20_2d[nx, ny]), 0.45 * pv)
                    away_dot = (float(mem["x"][ek]) - rx) * evx + (float(mem["y"][ek]) - ry) * evy
                    sup_dot = (opp_sup_wx - float(mem["x"][ek])) * evx + (opp_sup_wy - float(mem["y"][ek])) * evy
                    if away_dot > 0.25 or sup_dot > 0.35:
                        any_vis_retreating = True

        # v11.2 ch 22: Human Infantry-to-Infantry Operator Voice Callout Map (Leg <-> Tunnel ONLY; strictly 0 for Sentry!)
        buddy_calling = False
        buddy_push_depth = 0.0
        if slot_idx > 0:
            buddy_slot = 3 - slot_idx
            b_rob = own_robots.get(buddy_slot)
            if b_rob is not None and bool(b_rob.get("alive", False)):
                b_id = str(b_rob.get("id", f"{team}_{buddy_slot}"))
                b_wx = float(b_rob.get("x", rx))
                b_ego_x = (28.0 - b_wx) if flip else b_wx
                buddy_push_depth = float(np.clip(b_ego_x / 28.0, 0.0, 1.0))
                if float(b_rob.get("time_since_combat", 99.0)) < 2.5:
                    buddy_calling = True
                b_mem = self.private_mem.get(b_id)
                if b_mem is not None:
                    ch22_2d = sp_flat[22].reshape(V10_W, V10_H)
                    for ek in range(3):
                        if not enemy_alive_by_slot.get(ek, True):
                            continue
                        b_mc = int(b_mem["cell"][ek])
                        b_age = float(b_mem["age"][ek])
                        if b_mc >= 0 and b_age < 3.5:
                            if bool(b_mem["vis_now"][ek]):
                                buddy_calling = True
                            call_ec = _to_ego(b_mc)
                            dec_b = math.exp(-b_age / 3.0)
                            b_vuln = (not bool(b_mem["spinning"][ek])) or bool(b_mem["spindown"][ek])
                            base_v = (1.0 if b_vuln else 0.85) * dec_b
                            cx0, cy0 = call_ec // V10_H, call_ec % V10_H
                            for dx in (-1, 0, 1):
                                nx = cx0 + dx
                                if nx < 0 or nx >= V10_W:
                                    continue
                                for dy in (-1, 0, 1):
                                    ny = cy0 + dy
                                    if ny < 0 or ny >= V10_H:
                                        continue
                                    wv = base_v if (dx == 0 and dy == 0) else (0.58 * base_v)
                                    ch22_2d[nx, ny] = max(float(ch22_2d[nx, ny]), wv)

        # v11.2 ch 23: Official RMUC 2027 Own-Half Visual Radar (ego_x <= 15m) + Sec 5.7.4 Info Wave ('解析波') Map!
        radar_on = bool(own_t.get("radar_on", False))
        iw_fresh = radar_on and bool(own_t.get("info_wave_fresh", False))
        iw_snap = own_t.get("info_wave_snapshot", {}) if iw_fresh else {}
        own_half_invaders = 0
        iw_opp_hp = {0: 0.0, 1: 0.0, 2: 0.0}
        iw_opp_wk = 0
        iw_opp_ammo_sum = 0.0
        iw_opp_gold = 0.0
        if radar_on:
            ch23_2d = sp_flat[23].reshape(V10_W, V10_H)
            if iw_fresh and isinstance(iw_snap, dict):
                iw_opp_gold = float(iw_snap.get("opp_gold", 0.0))
                for er in iw_snap.get("opp_robots", []):
                    if not isinstance(er, dict):
                        continue
                    ek = _archetype_to_slot_idx(str(er.get("archetype", "tunnel_infantry")))
                    eal = bool(er.get("alive", False))
                    emhp = max(1.0, float(er.get("max_hp", 400.0 if ek == 0 else 150.0)))
                    ehpf = float(np.clip(float(er.get("hp", 0.0)) / emhp, 0.0, 1.0)) if eal else 0.0
                    iw_opp_hp[ek] = ehpf
                    if eal and bool(er.get("weakened", False)):
                        iw_opp_wk += 1
                    e_amax = 500.0 if ek == 0 else 250.0
                    iw_opp_ammo_sum += float(er.get("ammo", 0.0)) / e_amax
                    if eal:
                        ewx, ewy, ewz = float(er.get("x", 0.0)), float(er.get("y", 0.0)), float(er.get("z", 0.0))
                        iwc = self._pos_to_world_cell(ewx, ewy, ewz, is_leg=(ek == 1))
                        iec = _to_ego(iwc)
                        e_wk = bool(er.get("weakened", False))
                        e_in_opp_sup = bool((int(self.zone_bits[iwc]) & enemy_sup_b) != 0)
                        # Weakened enemies (30s invuln) OR enemies already healing inside Enemy Supply (forbidden zone)
                        # get a dim status blip (0.20) in ch23 and NEVER paint ch19 prey beacons (prevents spawn camping!).
                        iv = 0.20 if (e_wk or e_in_opp_sup) else (0.55 + 0.45 * (1.0 - ehpf))
                        ix0, iy0 = iec // V10_H, iec % V10_H
                        ch23_2d[ix0, iy0] = max(float(ch23_2d[ix0, iy0]), iv)
                        if (not e_wk) and (not e_in_opp_sup) and ehpf < 0.50:
                            ch19_2d[ix0, iy0] = max(float(ch19_2d[ix0, iy0]), 0.70)
                        e_ego_x = (28.0 - ewx) if flip else ewx
                        if (not e_wk) and e_ego_x <= 15.0:
                            own_half_invaders += 1
            else:
                for rc_d in own_t.get("radar_own_half_contacts", []):
                    if not isinstance(rc_d, dict):
                        continue
                    rage = float(rc_d.get("age", 99.0))
                    if rage >= 3.5:
                        continue
                    rwx, rwy = float(rc_d.get("x", 0.0)), float(rc_d.get("y", 0.0))
                    rwc = self._pos_to_world_cell(rwx, rwy, 0.0, is_leg=False)
                    rec = _to_ego(rwc)
                    rv = 0.75 * math.exp(-rage / 3.0)
                    rx0, ry0 = rec // V10_H, rec % V10_H
                    ch23_2d[rx0, ry0] = max(float(ch23_2d[rx0, ry0]), rv)
                    for dx, dy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        nx, ny = rx0 + dx, ry0 + dy
                        if 0 <= nx < V10_W and 0 <= ny < V10_H:
                            ch23_2d[nx, ny] = max(float(ch23_2d[nx, ny]), 0.40 * rv)
                    own_half_invaders += 1

        # Global Ego Vector [80] (exact 1:1 with rmuc_spatial_v10.cpp)
        vc = np.zeros(V10_OBS_VEC, dtype=np.float32)
        vi = 0
        vc[vi] = r_hp / r_max_hp; vi += 1
        vc[vi] = r_ammo / r_ammo_max; vi += 1
        vc[vi] = r_heat / r_heat_lim; vi += 1
        vc[vi] = 1.0 if r_alive else 0.0; vi += 1
        vc[vi] = 1.0 if r_weak else 0.0; vi += 1
        # v11.3: When dead (alive==0), expose exact respawn_timer & buyback_count in vc[5..6] (1:1 with C++!)
        vc[vi] = min(1.0, r_invuln / 15.0) if r_alive else min(1.0, r_respawn_timer / 45.0); vi += 1
        vc[vi] = min(1.0, r_hold_s / 3.0) if r_alive else min(1.0, float(r_buyback_cnt) / 4.0); vi += 1
        vc[vi] = 1.0 if r_tsc < 2.5 else 0.0; vi += 1
        vc[vi] = 1.0 if slot_idx == 0 else 0.0; vi += 1
        vc[vi] = 1.0 if slot_idx == 1 else 0.0; vi += 1
        vc[vi] = 1.0 if slot_idx == 2 else 0.0; vi += 1
        for s in range(6):
            vc[vi] = 1.0 if r_stance_idx == s else 0.0; vi += 1
        for e_i in range(3):
            vc[vi] = r_enh[e_i] / 15.0; vi += 1
        # Allies [8]
        for al in allies:
            vc[vi] = (al["hp"] / al["max_hp"]) if al["alive"] else 0.0; vi += 1
            vc[vi] = 1.0 if al["weakened"] else 0.0; vi += 1
            vc[vi] = min(1.0, math.hypot(float(al["x"]) - rx, float(al["y"]) - ry) / 15.0); vi += 1
            vc[vi] = float(al["ammo"]) / float(al["ammo_max"]); vi += 1
        # Match & Team Economy/Objectives [20]
        vc[vi] = min(1.0, max(0.0, elapsed_s / 420.0)); vi += 1
        vc[vi] = 1.0; vi += 1  # mode = 1 (full RMUC 2027 match)
        vc[vi] = float(np.clip((own_ctrl - opp_ctrl) / 150.0, -1.0, 1.0)); vi += 1
        vc[vi] = min(1.0, own_gold / 1000.0); vi += 1
        vc[vi] = own_out_hp / 1000.0; vi += 1
        vc[vi] = opp_out_hp / 1000.0; vi += 1
        vc[vi] = 1.0 if own_out_owner == team else -1.0; vi += 1
        vc[vi] = 1.0 if opp_out_owner == team else -1.0; vi += 1
        vc[vi] = 1.0 if own_base_owner == team else -1.0; vi += 1
        vc[vi] = 1.0 if opp_base_owner == team else -1.0; vi += 1
        vc[vi] = own_base_hp / 10000.0; vi += 1
        vc[vi] = opp_base_hp / 10000.0; vi += 1
        vc[vi] = 1.0 if own_base_open else 0.0; vi += 1
        vc[vi] = 1.0 if opp_base_open else 0.0; vi += 1
        vc[vi] = opp_fort_prog / 10.0; vi += 1
        vc[vi] = own_fort_prog / 10.0; vi += 1
        vc[vi] = float(self.steps_since_change.get(robot_id, 0)) / 20.0; vi += 1
        vc[vi] = (1.0 if r_cross_cnt >= 2 else 0.5) if r_cross_timer > 0.0 else 0.0; vi += 1
        vc[vi] = 1.0 if r_tun_cool > 0.0 else 0.0; vi += 1
        vc[vi] = 1.0 if radar_on else 0.0; vi += 1  # Own-half visual radar online status!
        # v11.0 [48..55]: Strictly legal incoming-damage sensing, spin-down state, heat burst margin, optical prey cues
        vc[vi] = float(np.clip(self.team_incoming_dps_ema[team] / 120.0, 0.0, 2.0)); vi += 1
        vc[vi] = float(np.clip(r_recent_dmg_2s / r_max_hp, 0.0, 1.5)); vi += 1
        vc[vi] = 1.0 if r_is_spinning else (-1.0 if r_spin_down > 0.0 else 0.0); vi += 1
        vc[vi] = float(np.clip(r_spin_down / 1.2, 0.0, 1.0)); vi += 1
        vc[vi] = float(np.clip((r_heat_lim - r_heat) / r_heat_lim, 0.0, 1.0)); vi += 1
        vc[vi] = 1.0 if any_vis_low_hp else 0.0; vi += 1
        vc[vi] = 1.0 if any_vis_nonspin else 0.0; vi += 1
        vc[vi] = 1.0 if any_vis_retreating else 0.0; vi += 1
        # v11.1/v11.3 [56..63]: Strictly legal Infantry level/XP (or Sentry free_ammo_bank in vc[57]!), Virtual Heavy Tech Core, Gold safety
        xp_prog = float(np.clip(r_sen_free_bank / 200.0, 0.0, 1.0)) if slot_idx == 0 else 1.0
        if slot_idx > 0 and 1 <= r_level < 10:
            lo_x = XP_THRESHOLDS_V11[r_level - 1]
            hi_x = XP_THRESHOLDS_V11[r_level]
            xp_prog = float(np.clip((r_xp - lo_x) / max(1.0, hi_x - lo_x), 0.0, 1.0))
        own_lv1 = int(own_robots.get(1, {}).get("level", 1))
        own_lv2 = int(own_robots.get(2, {}).get("level", 1))
        own_avg_lv = 0.5 * float(own_lv1 + own_lv2)
        opp_avg_lv = 0.5 * float(enemy_lvl_by_slot[1] + enemy_lvl_by_slot[2])
        own_tc_lv = float(own_t.get("tech_core_level", 0))
        own_tc_inc = float(own_t.get("tech_core_income_per_10s", 0.0))
        opp_tc_lv = float(opp_t.get("tech_core_level", 0))
        vc[vi] = float(r_level) / 10.0; vi += 1
        vc[vi] = xp_prog; vi += 1
        vc[vi] = own_tc_lv / 4.0; vi += 1
        vc[vi] = own_tc_inc / 120.0; vi += 1
        vc[vi] = opp_tc_lv / 4.0; vi += 1
        vc[vi] = own_avg_lv / 10.0; vi += 1
        vc[vi] = opp_avg_lv / 10.0; vi += 1
        vc[vi] = float(np.clip((own_gold - 250.0) / 500.0, -0.5, 1.0)); vi += 1
        # v11.2 [64..71]: Human-Infantry-ONLY kill-feed dead/alive, man-advantage, respawn window & buddy comms (0 for Sentry!)
        if slot_idx > 0:
            own_act_c = 0
            for os_i in range(3):
                or_i = own_robots.get(os_i)
                if or_i is not None and bool(or_i.get("alive", False)) and not bool(or_i.get("weakened", False)):
                    own_act_c += 1
            opp_al_c = sum(1 for ek in range(3) if enemy_alive_by_slot.get(ek, True))
            max_resp_win = 0.0
            dt_map = self.enemy_death_t[team]
            for ek in range(3):
                if not enemy_alive_by_slot.get(ek, True):
                    since_d = max(0.0, elapsed_s - float(dt_map.get(ek, elapsed_s)))
                    est_dur = float(np.clip(10.0 + elapsed_s / 10.0, 10.0, 45.0))
                    max_resp_win = max(max_resp_win, float(np.clip((est_dur - since_d) / 30.0, 0.0, 1.0)))
            vc[vi] = 1.0 if enemy_alive_by_slot.get(0, True) else 0.0; vi += 1
            vc[vi] = 1.0 if enemy_alive_by_slot.get(1, True) else 0.0; vi += 1
            vc[vi] = 1.0 if enemy_alive_by_slot.get(2, True) else 0.0; vi += 1
            vc[vi] = float(own_act_c - opp_al_c) / 3.0; vi += 1
            vc[vi] = float(3 - opp_al_c) / 3.0; vi += 1
            vc[vi] = max_resp_win; vi += 1
            vc[vi] = 1.0 if buddy_calling else 0.0; vi += 1
            vc[vi] = buddy_push_depth; vi += 1
        else:
            for _ in range(8):
                vc[vi] = 0.0; vi += 1
        # v11.2 [72..79]: Official RMUC 2027 Sec 5.7.4 Info Wave ('解析波') & Own-Half Radar Invaders!
        vc[vi] = 1.0 if iw_fresh else 0.0; vi += 1
        if iw_fresh:
            vc[vi] = iw_opp_hp[0]; vi += 1
            vc[vi] = iw_opp_hp[1]; vi += 1
            vc[vi] = iw_opp_hp[2]; vi += 1
            vc[vi] = float(iw_opp_wk) / 3.0; vi += 1
            vc[vi] = float(iw_opp_ammo_sum) / 3.0; vi += 1
            vc[vi] = min(1.0, iw_opp_gold / 1000.0); vi += 1
        else:
            for _ in range(6):
                vc[vi] = 0.0; vi += 1
        vc[vi] = (float(own_half_invaders) / 3.0) if radar_on else 0.0; vi += 1
        # v13.0 [80..95]: Official Radar Double Vulnerability ('双倍易伤') & Dart System ('飞镖系统')
        def _dart_hatch_sig(t_dict: Dict[str, Any]) -> float:
            if not bool(t_dict.get("dart_enabled", False)) or int(t_dict.get("dart_ammo_rem", 0)) <= 0:
                return 0.0
            wins = t_dict.get("dart_win_start", [65.0, 215.0])
            wdur = float(t_dict.get("dart_win_dur", 25.0))
            if isinstance(wins, list):
                for ws in wins:
                    wsf = float(ws)
                    if elapsed_s >= wsf and elapsed_s <= wsf + wdur:
                        return 1.0
                    if elapsed_s >= wsf - 15.0 and elapsed_s < wsf:
                        return 0.5
            return 0.0

        runes_d = m.get("runes", {})
        own_rune = runes_d.get(team, {}) if isinstance(runes_d, dict) else {}
        opp_rune = runes_d.get(opp, {}) if isinstance(runes_d, dict) else {}
        own_large_rune_s = float(own_rune.get("buff_remaining_s", 0.0)) if str(own_rune.get("buff_type", "")) == "large" else 0.0
        opp_large_rune_s = float(opp_rune.get("buff_remaining_s", 0.0)) if str(opp_rune.get("buff_type", "")) == "large" else 0.0
        own_dbl_act = max(float(own_t.get("radar_dbl_active_s", 0.0)), own_large_rune_s)
        opp_dbl_act = max(float(opp_t.get("radar_dbl_active_s", 0.0)), opp_large_rune_s)
        vc[vi] = max(0.0, min(1.0, float(own_t.get("radar_mark_prog", 0.0)))); vi += 1
        vc[vi] = float(own_t.get("radar_dbl_charges", 0)) * 0.5; vi += 1
        vc[vi] = 1.0 if own_dbl_act > 0.0 else 0.0; vi += 1
        vc[vi] = max(0.0, min(1.0, own_dbl_act / 30.0)); vi += 1
        vc[vi] = 1.0 if opp_dbl_act > 0.0 else 0.0; vi += 1
        vc[vi] = max(0.0, min(1.0, opp_dbl_act / 30.0)); vi += 1
        vc[vi] = float(opp_t.get("radar_dbl_charges", 0)) * 0.5; vi += 1
        vc[vi] = 1.0 if bool(own_t.get("dart_enabled", False)) else 0.0; vi += 1
        vc[vi] = _dart_hatch_sig(own_t); vi += 1
        vc[vi] = min(1.0, float(own_t.get("dart_ammo_rem", 0)) / 4.0); vi += 1
        vc[vi] = 1.0 if float(opp_t.get("outpost_hp", 1000.0)) <= 0.0 else 0.0; vi += 1
        vc[vi] = _dart_hatch_sig(opp_t); vi += 1
        vc[vi] = min(1.0, float(opp_t.get("dart_ammo_rem", 0)) / 4.0); vi += 1
        vc[vi] = max(0.0, min(1.0, float(own_t.get("recent_dart_hit_s", 0.0)) / 12.0)); vi += 1
        vc[vi] = max(0.0, min(1.0, float(opp_t.get("recent_dart_hit_s", 0.0)) / 12.0)); vi += 1
        vc[vi] = 0.5 * ((1.0 if bool(own_t.get("radar_vuln_enabled", False)) else 0.0) + (1.0 if bool(own_t.get("dart_enabled", False)) else 0.0)); vi += 1
        # v13.1 [96..103]: Wide Comeback Urgency, Ctrl Rate Diff, Legal 0x020B Ally Frontline & Info-Wave Active Field Count!
        own_ctrl_rate = (1.0 if (own_out_owner == team and opp_out_owner == team) else 0.0) + (3.0 if (own_base_owner == team and opp_base_owner == team) else 0.0)
        opp_ctrl_rate = (1.0 if (own_out_owner == opp and opp_out_owner == opp) else 0.0) + (3.0 if (own_base_owner == opp and opp_base_owner == opp) else 0.0)
        time_rem = max(5.0, 420.0 - elapsed_s)
        vc[vi] = float(np.clip((own_ctrl - opp_ctrl) / 400.0, -1.0, 1.0)); vi += 1
        vc[vi] = float(np.clip((own_ctrl_rate - opp_ctrl_rate) / 4.0, -1.0, 1.0)); vi += 1
        vc[vi] = float(np.clip(max(0.0, opp_ctrl - own_ctrl) / max(15.0, time_rem * 3.0), 0.0, 1.0)); vi += 1
        own_front_c = 0
        max_al_x = 0.0
        for al in allies:
            if al["alive"] and (not al["weakened"]):
                al_ex = (28.0 - float(al["x"])) if flip else float(al["x"])
                if al_ex >= 14.0:
                    own_front_c += 1
                max_al_x = max(max_al_x, max(0.0, min(1.0, al_ex / 28.0)))
        vc[vi] = float(own_front_c) * 0.5; vi += 1
        vc[vi] = max_al_x; vi += 1
        if iw_fresh and isinstance(iw_snap, dict):
            own_act_iw = (1 if (r_alive and not r_weak) else 0) + sum(1 for al in allies if al["alive"] and not al["weakened"])
            opp_field_act = 0
            opp_sup_wk = 0
            for er in iw_snap.get("opp_robots", []):
                if not isinstance(er, dict):
                    continue
                ewx, ewy = float(er.get("x", 0.0)), float(er.get("y", 0.0))
                iwc = self._pos_to_world_cell(ewx, ewy, float(er.get("z", 0.0)), is_leg=False)
                in_esup = bool((int(self.zone_bits[iwc]) & enemy_sup_b) != 0)
                e_wk = bool(er.get("weakened", False))
                if (not e_wk) and (not in_esup):
                    opp_field_act += 1
                else:
                    opp_sup_wk += 1
            vc[vi] = float(opp_field_act) / 3.0; vi += 1
            vc[vi] = float(np.clip(float(own_act_iw - opp_field_act) / 3.0, -1.0, 1.0)); vi += 1
            vc[vi] = float(opp_sup_wk) / 3.0; vi += 1
        else:
            vc[vi] = 0.0; vi += 1
            vc[vi] = 0.0; vi += 1
            vc[vi] = 0.0; vi += 1
        # v13.1 [104..107]: Strictly legal Sentry stance_cd, target distance/retreat vector & near-combat enemy count!
        prev_tgt_wc = self.last_target_cell.get(robot_id, r_cell)
        tx_m, ty_m = float(self.snapped[prev_tgt_wc, 0]), float(self.snapped[prev_tgt_wc, 1])
        dist_tgt_m = math.hypot(tx_m - rx, ty_m - ry)
        ego_rx_m = (28.0 - rx) if flip else rx
        ego_tx_m = (28.0 - tx_m) if flip else tx_m
        vis_e_7m = 0
        for ek in range(3):
            mc = int(mem["cell"][ek])
            if mc >= 0 and bool(mem["vis_now"][ek]):
                ex_m, ey_m = float(self.snapped[mc, 0]), float(self.snapped[mc, 1])
                if math.hypot(ex_m - rx, ey_m - ry) <= 7.5:
                    vis_e_7m += 1
        vc[vi] = min(1.0, max(0.0, r_stance_cd / 5.0)) if slot_idx == 0 else 0.0; vi += 1
        vc[vi] = min(1.0, dist_tgt_m / 12.0); vi += 1
        vc[vi] = float(np.clip((ego_rx_m - ego_tx_m) / 12.0, -1.0, 1.0)); vi += 1
        vc[vi] = min(1.0, float(vis_e_7m) / 3.0); vi += 1
        assert vi == V10_OBS_VEC, f"Expected {V10_OBS_VEC}D ego vec, built {vi}D"

        sp = np.nan_to_num(sp_flat.reshape(1, V10_OBS_CH, V10_W, V10_H), nan=0.0, posinf=0.0, neginf=0.0)
        vc_b = np.nan_to_num(vc.reshape(1, V10_OBS_VEC), nan=0.0, posinf=0.0, neginf=0.0)
        cm_b = cm.reshape(1, V10_N)
        sm_b = sm.reshape(1, 6)
        em_b = em.reshape(1, 3)

        meta = {
            "robot_id": robot_id,
            "team": team,
            "flip": flip,
            "slot_idx": slot_idx,
            "is_leg": is_leg,
            "r_cell": r_cell,
            "r_alive": r_alive,
            "r_weak": r_weak,
            "r_hp": r_hp,
            "r_max_hp": r_max_hp,
            "r_heat": r_heat,
            "r_heat_lim": r_heat_lim,
            "r_ammo": r_ammo,
            "r_free_bank": r_sen_free_bank,
            "r_stance_idx": r_stance_idx,
            "r_stance_cd": r_stance_cd,
            "r_enh": r_enh,
            "r_recent_dmg_2s": r_recent_dmg_2s,
            "elapsed_s": elapsed_s,
            "own_ctrl": own_ctrl,
            "opp_ctrl": opp_ctrl,
            "own_t": own_t,
            "opp_t": opp_t,
            "own_large_rune_s": own_large_rune_s,
            "opp_large_rune_s": opp_large_rune_s,
            "allies": allies,
            "mem": mem,
            "radar_on": radar_on,
            "iw_fresh": iw_fresh,
            "iw_snap": iw_snap,
            "dt": dt,
            "stale_idle_break": stale_idle_break,
            "rx": rx,
            "ry": ry,
            "any_vis_now": any_vis_now,
            "r_tsc": r_tsc,
        }
        return sp, vc_b, cm_b, sm_b, em_b, meta

    def _choose_legal_position_stance(self, target_world_cell: int, meta: Dict[str, Any]) -> int:
        """LOS-aware 6-stance controller evaluated AFTER current-tick target_world_cell is chosen (1:1 with C++ v15.2!)."""
        r_stance_idx = int(meta.get("r_stance_idx", 0))
        if (not bool(meta.get("r_alive", False))) or bool(meta.get("r_weak", False)) or float(meta.get("r_stance_cd", 0.0)) > 0.05:
            return r_stance_idx

        team = str(meta["team"])
        flip = bool(meta["flip"])
        r_cell = int(meta["r_cell"])
        rx, ry = float(meta["rx"]), float(meta["ry"])
        tx_n, ty_n = float(self.snapped[target_world_cell, 0]), float(self.snapped[target_world_cell, 1])
        dist_tgt_n = math.hypot(tx_n - rx, ty_n - ry)
        ego_rx_n = (28.0 - rx) if flip else rx
        ego_tx_n = (28.0 - tx_n) if flip else tx_n
        retreating_vec = ego_rx_n - ego_tx_n
        r_hp = float(meta.get("r_hp", 400.0))
        r_max_hp = max(1.0, float(meta.get("r_max_hp", 400.0)))
        hp_frac = r_hp / r_max_hp
        heat_frac = float(meta.get("r_heat", 0.0)) / max(1.0, float(meta.get("r_heat_lim", 260.0)))
        r_enh = meta.get("r_enh", [15.0, 15.0, 15.0])
        r_recent_dmg_2s = float(meta.get("r_recent_dmg_2s", 0.0))
        elapsed_s = float(meta.get("elapsed_s", 0.0))
        own_t = meta.get("own_t", {})
        opp_t = meta.get("opp_t", {})
        allies = meta.get("allies", [])
        mem = meta.get("mem", {})
        radar_on = bool(meta.get("radar_on", False))
        iw_fresh = bool(meta.get("iw_fresh", False))
        iw_snap = meta.get("iw_snap", {})

        opp_fort_b = (1 << 5) if team == "red" else (1 << 4)
        opp_out_b = (1 << 7) if team == "red" else (1 << 6)
        cb_b = (1 << 8) | (1 << 9)
        key_mask_b = opp_fort_b | cb_b | opp_out_b
        on_key_obj = ((int(self.zone_bits[r_cell]) & key_mask_b) != 0) or (
            (int(self.zone_bits[target_world_cell]) & key_mask_b) != 0 and dist_tgt_n <= 3.5
        )

        allies_near_8m = 0
        for al in allies:
            if al.get("alive", False) and (not al.get("weakened", False)):
                if math.hypot(float(al["x"]) - rx, float(al["y"]) - ry) <= 8.5:
                    allies_near_8m += 1

        vis_now_cnt = 0
        any_vis_low_hp_st = False
        enemies_8_5m = 0
        enemies_11m = 0
        los_threats_7_5m = 0
        los_threats_8_5m = 0

        iw_by_slot: Dict[int, Dict[str, Any]] = {}
        if iw_fresh and isinstance(iw_snap, dict):
            for er in iw_snap.get("opp_robots", []):
                if isinstance(er, dict) and bool(er.get("alive", False)) and (not bool(er.get("weakened", False))):
                    iw_by_slot[_archetype_to_slot_idx(str(er.get("archetype", "tunnel_infantry")))] = er
        rad_by_slot: Dict[int, Dict[str, Any]] = {}
        if radar_on:
            for rc_d in own_t.get("radar_own_half_contacts", []):
                if isinstance(rc_d, dict) and float(rc_d.get("age", 99.0)) <= 2.5:
                    rad_by_slot[_archetype_to_slot_idx(str(rc_d.get("archetype", "tunnel_infantry")))] = rc_d

        for ek in range(3):
            ex_p, ey_p = -1.0, -1.0
            e_cell = -1
            has_p = False
            direct_vis = False
            mc = int(mem["cell"][ek])
            if bool(mem["vis_now"][ek]) and mc >= 0:
                ex_p, ey_p = float(mem["x"][ek]), float(mem["y"][ek])
                e_cell = mc
                has_p = True
                direct_vis = True
                vis_now_cnt += 1
                if float(mem["hp"][ek]) < 0.50:
                    any_vis_low_hp_st = True
            elif mc >= 0 and float(mem["age"][ek]) <= 3.0:
                ex_p, ey_p = float(mem["x"][ek]), float(mem["y"][ek])
                e_cell = mc
                has_p = True
            elif ek in rad_by_slot:
                rc_d = rad_by_slot[ek]
                ex_p, ey_p = float(rc_d.get("x", -1.0)), float(rc_d.get("y", -1.0))
                if ex_p >= 0.0:
                    e_cell = self._pos_to_world_cell(ex_p, ey_p, 0.0, is_leg=(ek == 1))
                    has_p = True
            elif ek in iw_by_slot:
                er = iw_by_slot[ek]
                ex_p, ey_p = float(er.get("x", -1.0)), float(er.get("y", -1.0))
                if ex_p >= 0.0:
                    e_cell = self._pos_to_world_cell(ex_p, ey_p, float(er.get("z", 0.0)), is_leg=(ek == 1))
                    has_p = True
            if has_p:
                d_e = math.hypot(ex_p - rx, ey_p - ry)
                has_line = direct_vis or (0 <= e_cell < V10_N and int(self.los[r_cell, e_cell]) != 0)
                if d_e <= 5.5 and has_line:
                    los_threats_7_5m += 1
                if d_e <= 6.5:
                    enemies_8_5m += 1
                    if has_line:
                        los_threats_8_5m += 1
                if d_e <= 10.0:
                    enemies_11m += 1

        opp_ox, opp_oy = (10.976, 3.600) if flip else (17.024, 11.400)
        opp_out_hp = float(opp_t.get("outpost_hp", 0.0))
        opp_out_los = (int(self.los_red_out[r_cell]) != 0) if flip else (int(self.los_blue_out[r_cell]) != 0)
        opp_out_d = math.hypot(opp_ox - rx, opp_oy - ry)
        in_siege = (opp_out_hp > 0.0) and opp_out_los and (1.8 <= opp_out_d <= 5.2)
        ctrl_deficit = float(meta.get("opp_ctrl", 0.0)) - float(meta.get("own_ctrl", 0.0))
        opp_dbl_s = max(float(opp_t.get("radar_dbl_active_s", 0.0)), float(meta.get("opp_large_rune_s", 0.0)))
        own_dbl_s = max(float(own_t.get("radar_dbl_active_s", 0.0)), float(meta.get("own_large_rune_s", 0.0)))
        taking_fire = (r_recent_dmg_2s >= 16.0)
        active_style = str(meta.get("active_style", "balanced")).lower()
        retreat_hp = 0.38 if active_style == "blitz" else (0.50 if active_style == "fortress" else 0.45)
        clutch_hp = 0.44 if active_style == "blitz" else (0.58 if active_style == "fortress" else 0.52)
        enh_def_hp = 0.55 if active_style == "blitz" else (0.68 if active_style == "fortress" else 0.62)
        siege_hp = 0.56 if active_style == "blitz" else (0.74 if active_style == "fortress" else 0.68)
        duel_hp = 0.48 if active_style == "blitz" else (0.64 if active_style == "fortress" else 0.56)
        enh_atk_heat = 0.30 if active_style == "blitz" else (0.50 if active_style == "fortress" else 0.42)

        # 1. Low-HP Retreat
        if hp_frac < retreat_hp and retreating_vec >= 2.0 and dist_tgt_n >= 2.5:
            if los_threats_7_5m >= 1 or taking_fire:
                return 5 if r_enh[2] > 0.5 else 2
            if enemies_11m >= 1 and r_enh[0] > 0.5:
                return 3
            return 0
        # 2. Safe Transit (reserve 15s enh_mobile for low-HP escapes & late deficit sprints, NOT opening burn!)
        if los_threats_8_5m == 0 and (not taking_fire) and vis_now_cnt == 0 and dist_tgt_n >= 2.8 and ((not on_key_obj) or dist_tgt_n >= 3.6):
            if elapsed_s >= 45.0 and dist_tgt_n >= 7.5 and ctrl_deficit > 35.0 and r_enh[0] > 0.5:
                return 3
            return 0
        # 3. Clutch / High-Pressure Survival (strictly gated on real LOS threats or active incoming fire!)
        if (
            (los_threats_7_5m >= 2)
            or (hp_frac < clutch_hp and (los_threats_8_5m >= 1 or taking_fire))
            or (opp_dbl_s > 0.0 and (los_threats_8_5m >= 1 or taking_fire))
            or (on_key_obj and los_threats_7_5m >= 1 and allies_near_8m == 0 and (not in_siege))
        ):
            if r_enh[2] > 0.5 and (hp_frac < enh_def_hp or los_threats_7_5m >= 2 or opp_dbl_s > 0.0 or taking_fire):
                return 5
            return 2
        # 4. Physics-Optimal Outpost Siege & 1v1 Advantage Firepower (3x cooling Attack / 0-heat Enh_Attack!)
        if in_siege and los_threats_7_5m == 0 and (not taking_fire):
            if r_enh[1] > 0.5 and (heat_frac >= (0.18 if active_style == "blitz" else 0.25) or opp_out_hp <= (780.0 if active_style == "blitz" else 650.0)):
                return 4
            return 1
        if in_siege and los_threats_7_5m <= 1 and hp_frac >= siege_hp and r_recent_dmg_2s < 22.0 and opp_dbl_s <= 0.0:
            if r_enh[1] > 0.5 and heat_frac >= (0.25 if active_style == "blitz" else 0.35):
                return 4
            return 1
        if (
            vis_now_cnt >= 1
            and los_threats_7_5m <= 1
            and opp_dbl_s <= 0.0
            and hp_frac >= duel_hp
            and (allies_near_8m >= 1 or r_recent_dmg_2s < 32.0)
        ):
            if r_enh[1] > 0.5 and (heat_frac >= enh_atk_heat or own_dbl_s > 0.0 or any_vis_low_hp_st):
                return 4
            if heat_frac >= (0.38 if active_style == "blitz" else 0.48):
                return 1
        # 5. Combat / Objective Default
        if los_threats_8_5m >= 1 or taking_fire or (on_key_obj and enemies_8_5m >= 1):
            return 2
        if dist_tgt_n >= 2.2:
            return 0
        return 2 if on_key_obj else 0

    def infer_from_payload(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        sp, vc, cm, sm, em, meta = self.build_obs(payload)
        team = str(meta["team"])
        robot_id = str(meta["robot_id"])
        slot_idx = int(meta["slot_idx"])
        is_leg = bool(meta["is_leg"])
        flip = bool(meta["flip"])

        req_mode = str(payload.get("tactical_mode", "auto"))
        active_style = self.set_team_tactical_mode(team, req_mode)
        meta["active_style"] = active_style
        model_tag, sess, _, spec = self.team_models.get(team, self.models[0])
        m_ch = int(spec["m_ch"])
        m_vc = int(spec["m_vc"])
        has_gru = bool(spec["has_gru"])
        has_fine = bool(spec["has_fine"])
        gdim = int(spec["gru_dim"])

        feed: Dict[str, Any] = {
            "spatial": sp[:, :m_ch],
            "vec": vc[:, :m_vc],
            "cell_mask": cm,
            "stance_mask": sm,
            "econ_mask": em,
        }
        if has_gru:
            h_in = self.gru_h.get(robot_id)
            if h_in is None or h_in.shape != (1, gdim):
                h_in = np.zeros((1, gdim), dtype=np.float32)
            feed["h_in"] = h_in

        out = sess.run(None, feed)
        out_map = {nm: val for nm, val in zip(spec["out_names"], out)}
        sec_logits = out_map["sector_logits"]
        st_logits = out_map["stance_logits"]
        in_logits = out_map["intent_logits"]
        ec_logits = out_map["econ_logits"]
        if has_gru and "h_out" in out_map:
            # Time-normalize GRU state evolution to the 1.5s training cadence so running at 2 Hz / event bursts
            # preserves exact GRU temporal memory while keeping CNN+MLP tactical heads 100% instant!
            dt_step = float(meta.get("dt", 1.5))
            alpha_h = min(1.0, max(0.25, dt_step / 1.5))
            h_prev = feed["h_in"]
            h_raw = out_map["h_out"].astype(np.float32)
            self.gru_h[robot_id] = (h_prev + alpha_h * (h_raw - h_prev)).astype(np.float32)

        # Mask legal sectors defensively & select top-k or argmax
        sec_legal = (cm @ self.gather.T)[0] > 0.5
        masked_sec = np.where(sec_legal, sec_logits[0].astype(np.float32), -1e9)
        rng = self.rngs.get(team)
        eff_temp = 0.42 if bool(meta.get("stale_idle_break", False)) else self.sample_temp
        if rng is not None and eff_temp > 1e-3 and self.top_k > 1:
            ego_sec = _sample_top_k_logit(masked_sec, rng=rng, k=self.top_k, temperature=eff_temp)
        else:
            ego_sec = int(np.argmax(masked_sec))

        if has_fine and "fine_logits" in out_map:
            # Stage B: Exact 1m fine-cell selection within chosen macro sector!
            fl = out_map["fine_logits"][0].astype(np.float32)
            in_sec_legal = (self.c2s == ego_sec) & (cm[0] > 0.5)
            if np.any(in_sec_legal):
                masked_fl = np.where(in_sec_legal, fl, -1e9)
                ego_cell = int(np.argmax(masked_fl))
            else:
                ego_cell = int(
                    resolve_sectors_to_cells(
                        np.array([ego_sec], dtype=np.int32),
                        cm,
                        np.array([is_leg], dtype=bool),
                        self.tables,
                    )[0]
                )
        else:
            ego_cell = int(
                resolve_sectors_to_cells(
                    np.array([ego_sec], dtype=np.int32),
                    cm,
                    np.array([is_leg], dtype=bool),
                    self.tables,
                )[0]
            )
        world_cell = (V10_N - 1 - ego_cell) if flip else ego_cell

        # Anti-sleepwalk guard: force Sentry back to Own Supply when dry-gun & free supply ammo is banked!
        forced_rearm = False
        if slot_idx == 0 and bool(meta.get("r_alive", False)) and (not bool(meta.get("r_weak", False))):
            s_ammo = float(meta.get("r_ammo", 100.0))
            s_bank = float(meta.get("r_free_bank", 0.0))
            r_cell_cur = int(meta.get("r_cell", world_cell))
            opp_fort_bit = Z_BLUE_FORT if team == "red" else Z_RED_FORT
            on_opp_fort_now = (int(self.zone_bits[r_cell_cur]) & opp_fort_bit) != 0
            if (not on_opp_fort_now) and ((s_ammo <= 20.0 and s_bank >= 80.0) or (s_ammo <= 8.0 and s_bank >= 40.0)):
                own_sup_bit = Z_RED_SUP if team == "red" else Z_BLUE_SUP
                sup_cells = np.flatnonzero((self.zone_bits & own_sup_bit) != 0)
                if len(sup_cells) > 0:
                    world_cell = int(sup_cells[len(sup_cells) // 2])
                    forced_rearm = True

        prev_tgt = self.last_target_cell.get(robot_id, -1)
        dt_step_equiv = min(1.5, max(0.10, float(meta.get("dt", 1.5)))) / 1.5
        if prev_tgt == world_cell:
            self.steps_since_change[robot_id] = min(30.0, float(self.steps_since_change.get(robot_id, 0.0)) + dt_step_equiv)
        else:
            self.last_target_cell[robot_id] = world_cell
            self.steps_since_change[robot_id] = 0.0
        self.team_tick_targets.setdefault(team, {})[slot_idx] = world_cell

        wx, wy = world_cell // V10_H, world_cell % V10_H
        rm_xyz = [
            float(self.snapped[world_cell, 0]),
            float(self.snapped[world_cell, 1]),
            float(self.snapped[world_cell, 2]),
        ]

        masked_st = np.where(sm[0] > 0.5, st_logits[0].astype(np.float32), -1e9)
        masked_ec = np.where(em[0] > 0.5, ec_logits[0].astype(np.float32), -1e9)
        intent_idx = int(np.argmax(in_logits[0]))
        econ_idx = int(np.argmax(masked_ec))

        ptag_prefix = "RL11" if (has_gru and has_fine) else "RL10"
        act: Dict[str, Any] = {
            "robot_id": robot_id,
            "policy_tag": f"{ptag_prefix}[{model_tag}]",
            "tactical_style": active_style,
            "tactical_mode": self.team_requested_mode.get(team, "auto"),
            "available_styles": sorted(self.models_by_style.keys()),
            "target_rm_pos": rm_xyz,
            "target_node_id": f"S({wx},{wy})",
            "fire_intent": INTENT_NAMES[intent_idx],
            "econ_cmd": ECON_NAMES[econ_idx],
        }
        if slot_idx == 0:
            st_final = 0 if forced_rearm else self._choose_legal_position_stance(world_cell, meta)
            act["stance"] = STANCE_NAMES[st_final]
        return act


def serve(
    host: str,
    port: int,
    sentry_dir: Path,
    infantry_dir: Path,
    commit_window_s: float = 4.5,
    v10_dir: Path = SENTRY_RL_ROOT / "pretrained" / "v15_rmuc2027_real",
    v10_temp: float = 0.22,
) -> None:
    v10_onnx_files = SpatialV10PolicyBackend.find_onnx_models(v10_dir)
    if not v10_onnx_files and v10_dir.name in ("v15_rmuc2027_real", "v14_5_opt", "v14_3_predator_league"):
        for cand_name in ("v14_5_opt", "v14_3_predator_league", "v14_predator_league", "v13_0_predator_league", "v12_1_spatial_league", "v11_5_spatial_league", "v11_4_spatial_league", "v11_3_spatial_league", "v11_2_spatial_league", "v11_1_spatial_league", "v11_0_spatial_league", "v10_3_spatial_league"):
            fb_dir = SENTRY_RL_ROOT / "pretrained" / cand_name
            v10_onnx_files = SpatialV10PolicyBackend.find_onnx_models(fb_dir)
            if v10_onnx_files:
                v10_dir = fb_dir
                break
    if v10_onnx_files:
        v10_backend = SpatialV10PolicyBackend(v10_onnx_files, sample_temp=v10_temp)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind((host, port))
        srv.listen(4)
        print(
            f"[RLBridge] Listening on {host}:{port} (v10 Spatial Squad mode, {len(v10_onnx_files)} models from {v10_dir})...",
            flush=True,
        )
        while True:
            conn, addr = srv.accept()
            print(f"[RLBridge] Godot connected from {addr} [v10 Spatial]", flush=True)
            buf = ""
            last_elapsed = -1.0
            v10_backend.reset_match()
            try:
                while True:
                    data = conn.recv(65536)
                    if not data:
                        break
                    buf += data.decode("utf-8", errors="ignore")
                    while "\n" in buf:
                        line, buf = buf.split("\n", 1)
                        line = line.strip()
                        if not line:
                            continue
                        payload = json.loads(line)
                        elapsed_s = float(payload.get("elapsed_s", 0.0))
                        if elapsed_s < last_elapsed - 1.0:
                            v10_backend.reset_match()
                        last_elapsed = elapsed_s
                        act = v10_backend.infer_from_payload(payload)
                        conn.sendall((json.dumps(act) + "\n").encode("utf-8"))
            except Exception as exc:
                print(f"[RLBridge] Connection error: {exc}", flush=True)
            finally:
                conn.close()
                print("[RLBridge] Godot disconnected.", flush=True)

    print(f"[RLBridge] No v10 ONNX models in {v10_dir}; falling back to v9.2 Sentry + Infantry.", flush=True)
    engine = create_engine()
    sentry_onnx = _pick_onnx(
        sentry_dir,
        (
            "sentry_actor_v9_2_demo.onnx",
            "sentry_actor_v9_1_demo.onnx",
            "sentry_actor_v9_0.onnx",
            "sentry_actor_v8_3_rules_fixed.onnx",
            "sentry_actor_v8_2_long_horizon.onnx",
            "sentry_actor_v8_0_rmuc2027_pointer_heat.onnx",
        ),
    )
    sentry_tag = "RL9.2" if "v9_2" in sentry_onnx.name else ("RL9.1" if "v9_1" in sentry_onnx.name else ("RL9.0" if "v9_0" in sentry_onnx.name else ("RL8.3" if "v8_3" in sentry_onnx.name else ("RL8.2" if "v8_2" in sentry_onnx.name else "RL8.0"))))
    sentry_runner = ONNXActorRunner(sentry_onnx, tag=sentry_tag, has_stance=True)
    # Optional league-alt checkpoint for Blue team to maximize AI-vs-AI strategic diversity!
    sentry_alt_onnx = sentry_dir / "sentry_league_alt.onnx"
    sentry_runner_alt = ONNXActorRunner(sentry_alt_onnx, tag=sentry_tag, has_stance=True) if sentry_alt_onnx.exists() else None

    inf_onnx = _pick_onnx(
        infantry_dir,
        (
            "infantry_actor_v9_2_demo.onnx",
            "infantry_actor_v9_1_demo.onnx",
            "infantry_actor_v9_0.onnx",
            "infantry_actor_v8_3_rules_fixed.onnx",
            "infantry_actor_v8_2_long_horizon.onnx",
            "infantry_actor_v8_1_coop.onnx",
        ),
    )
    inf_tag = "RL9.2" if "v9_2" in inf_onnx.name else ("RL9.1" if "v9_1" in inf_onnx.name else ("RL9.0" if "v9_0" in inf_onnx.name else ("RL8.3" if "v8_3" in inf_onnx.name else ("RL8.2" if "v8_2" in inf_onnx.name else "RL8.1"))))
    infantry_runner = ONNXActorRunner(inf_onnx, tag=inf_tag, has_stance=False) if inf_onnx.exists() else None
    inf_alt_onnx = infantry_dir / "infantry_league_alt.onnx"
    infantry_runner_alt = ONNXActorRunner(inf_alt_onnx, tag=inf_tag, has_stance=False) if inf_alt_onnx.exists() else None

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((host, port))
    srv.listen(4)
    print(f"[RLBridge] Listening on {host}:{port} ({sentry_tag} Sentry + {inf_tag} Infantry, commit_window={commit_window_s:.1f}s)...", flush=True)

    def _draw_match_doctrines() -> Dict[str, str]:
        d_red, d_blue = random.sample(TEAM_DOCTRINES, 2)
        print(f"[RLBridge] Match Doctrines (Anti-Mirror): RED={d_red} vs BLUE={d_blue}", flush=True)
        return {"red": d_red, "blue": d_blue}

    while True:
        conn, addr = srv.accept()
        print(f"[RLBridge] Godot connected from {addr}", flush=True)
        buf = ""
        last_elapsed = -1.0
        last_belief_sync_t: Dict[str, float] = {}
        telemetry_cache: Dict[str, Dict[str, Any]] = {}
        last_target_by_robot: Dict[str, int] = {}
        committed_since_by_robot: Dict[str, float] = {}
        steps_since_change: Dict[str, int] = {}
        match_doctrines = _draw_match_doctrines()
        match_rngs = {
            "red": np.random.default_rng(int(time.time_ns() & 0xFFFFFFFF)),
            "blue": np.random.default_rng(int((time.time_ns() ^ 0x9E3779B9) & 0xFFFFFFFF)),
        }
        blue_uses_alt = bool(random.random() < 0.70)
        try:
            while True:
                data = conn.recv(65536)
                if not data:
                    break
                buf += data.decode("utf-8", errors="ignore")
                while "\n" in buf:
                    line, buf = buf.split("\n", 1)
                    line = line.strip()
                    if not line:
                        continue
                    payload = json.loads(line)
                    elapsed_s = float(payload.get("elapsed_s", 0.0))
                    robot_id = str(payload.get("robot_id", "red_sentry"))
                    team = str(payload.get("team", "red"))
                    slot = str(payload.get("slot", "sentry"))

                    if elapsed_s < last_elapsed - 1.0:
                        sentry_runner.hidden_by_robot.clear()
                        if sentry_runner_alt is not None:
                            sentry_runner_alt.hidden_by_robot.clear()
                        if infantry_runner is not None:
                            infantry_runner.hidden_by_robot.clear()
                        if infantry_runner_alt is not None:
                            infantry_runner_alt.hidden_by_robot.clear()
                        last_belief_sync_t.clear()
                        telemetry_cache.clear()
                        last_target_by_robot.clear()
                        committed_since_by_robot.clear()
                        steps_since_change.clear()
                        match_doctrines = _draw_match_doctrines()
                        match_rngs = {
                            "red": np.random.default_rng(int(time.time_ns() & 0xFFFFFFFF)),
                            "blue": np.random.default_rng(int((time.time_ns() ^ 0x9E3779B9) & 0xFFFFFFFF)),
                        }
                        blue_uses_alt = bool(random.random() < 0.70)
                    last_elapsed = elapsed_s

                    sync_engine_from_payload(engine, payload, last_belief_sync_t, telemetry_cache)
                    st_chg = steps_since_change.get(robot_id, 0)

                    s_robot = engine.robots.get(f"{team}_{slot}")
                    mins_el = max(1, math.ceil(max(1.0, elapsed_s) / 60.0))
                    bb_cost = mins_el * 80.0 + 20.0
                    rh_cost = 50.0 + mins_el * 20.0
                    can_bb = 1.0 if (s_robot is not None and not s_robot.alive and engine.teams[team].gold >= bb_cost) else 0.0
                    can_rh = 1.0 if (s_robot is not None and s_robot.alive and not s_robot.weakened and s_robot.hp < s_robot.max_hp * 0.45 and engine.teams[team].gold >= rh_cost) else 0.0
                    econ_mask = np.array([1.0, can_bb, can_rh], dtype=np.float32)

                    # Pure RL inference: ZERO heavy hardcoded script biases!
                    # Let the trained RL policy make real tactical choices; diversity comes solely from dual league checkpoints + mild sampling temp=0.35.
                    n_nodes = len(engine.graph.nodes)
                    half = n_nodes // 2
                    node_bias = np.zeros(n_nodes, dtype=np.float32)
                    intent_bias = np.zeros(3, dtype=np.float32)

                    if slot == "sentry" or infantry_runner is None:
                        action_mask = build_sentry_action_mask(engine, team)
                        obs = build_sentry_obs(engine, team, steps_since_target_change=st_chg)
                        node_feats = build_sentry_node_feats(engine, team, action_mask)
                        runner = sentry_runner_alt if (team == "blue" and blue_uses_alt and sentry_runner_alt is not None) else sentry_runner
                        act = runner.infer(
                            robot_id, team, obs, node_feats, action_mask, econ_mask, engine.graph.nodes,
                            node_bias=node_bias, intent_bias=intent_bias, rng=match_rngs[team], sample_temp=0.35,
                        )
                    else:
                        action_mask = build_infantry_action_mask(engine, team, slot)
                        obs = build_infantry_obs_229(engine, team, slot, steps_since_target_change=st_chg)
                        node_feats = build_infantry_node_feats_24(engine, team, slot, action_mask)
                        runner = infantry_runner_alt if (team == "blue" and blue_uses_alt and infantry_runner_alt is not None) else infantry_runner
                        act = runner.infer(
                            robot_id, team, obs, node_feats, action_mask, econ_mask, engine.graph.nodes,
                            node_bias=node_bias, intent_bias=intent_bias, rng=match_rngs[team], sample_temp=0.35,
                        )

                    masked_logits = act.pop("_masked_logits", None)
                    new_tgt = int(act.get("target_node_idx", -1))
                    prev_tgt = last_target_by_robot.get(robot_id, -1)
                    prev_since = committed_since_by_robot.get(robot_id, -999.0)

                    # Target commitment hysteresis: keep long-horizon commitment until robot arrives or window expires
                    if (
                        commit_window_s > 0.0
                        and prev_tgt >= 0
                        and prev_tgt != new_tgt
                        and s_robot is not None
                        and s_robot.alive
                        and (s_robot.hp / max(1.0, s_robot.max_hp)) >= 0.30
                        and (elapsed_s - prev_since) < commit_window_s
                        and masked_logits is not None
                    ):
                        prev_ego = prev_tgt if team == "red" else ((prev_tgt + half) % n_nodes)
                        new_ego = new_tgt if team == "red" else ((new_tgt + half) % n_nodes)
                        prev_node = engine.graph.nodes[prev_tgt]
                        dist_to_prev = math.hypot(s_robot.x - prev_node.x, s_robot.y - prev_node.y)
                        if action_mask[prev_ego] > 0.5 and dist_to_prev > 1.35:
                            logit_gain = float(masked_logits[new_ego] - masked_logits[prev_ego])
                            if logit_gain < 1.15:
                                new_tgt = prev_tgt
                                act["target_node_idx"] = prev_tgt
                                act["target_node_id"] = prev_node.id

                    # Immediately propagate chosen target onto engine.robots so next teammate in 0x0301 sequence sees it live!
                    if s_robot is not None and 0 <= new_tgt < n_nodes:
                        s_robot.target_node_idx = new_tgt

                    if last_target_by_robot.get(robot_id) == new_tgt:
                        steps_since_change[robot_id] = min(30, st_chg + 1)
                    else:
                        last_target_by_robot[robot_id] = new_tgt
                        committed_since_by_robot[robot_id] = elapsed_s
                        steps_since_change[robot_id] = 0
                    conn.sendall((json.dumps(act) + "\n").encode("utf-8"))
        except Exception as exc:
            print(f"[RLBridge] Connection error: {exc}", flush=True)
        finally:
            conn.close()
            print("[RLBridge] Godot disconnected.", flush=True)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=19827)
    ap.add_argument("--v10-dir", type=Path, default=SENTRY_RL_ROOT / "pretrained" / "v15_rmuc2027_real")
    ap.add_argument("--v10-temp", type=float, default=0.10)
    ap.add_argument("--model-dir", type=Path, default=SENTRY_RL_ROOT / "pretrained" / "v9_2_demo_sentry")
    ap.add_argument("--infantry-dir", type=Path, default=SENTRY_RL_ROOT / "pretrained" / "v9_2_demo_infantry")
    ap.add_argument("--commit-window-s", type=float, default=4.5)
    args = ap.parse_args()
    serve(
        args.host,
        args.port,
        args.model_dir,
        args.infantry_dir,
        commit_window_s=args.commit_window_s,
        v10_dir=args.v10_dir,
        v10_temp=args.v10_temp,
    )


if __name__ == "__main__":
    main()
