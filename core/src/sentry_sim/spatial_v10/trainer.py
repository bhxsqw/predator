"""Ultra-fast GPU CTDE MAPPO + Win-Gated JSD Diversity Exploiter / PSRO League Trainer (v10)."""

from __future__ import annotations

import json
import math
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

from sentry_sim.spatial_v10.env import CRITIC_VEC, EP_STATS_DIM, H, N_CELLS, OBS_CH, OBS_VEC, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.network import SpatialDeployActor, SpatialSquadActorCritic, arch_from_ckpt
from sentry_sim.spatial_v10.sector_map import build_sector_tables, resolve_sectors_to_cells

_SECTOR_TABLES = build_sector_tables()


def js_divergence(p: np.ndarray, q: np.ndarray) -> float:
    """Normalized Jensen-Shannon Divergence in [0, 1] (base-2 log)."""
    p = np.asarray(p, dtype=np.float64)
    q = np.asarray(q, dtype=np.float64)
    p = p / max(1e-12, p.sum())
    q = q / max(1e-12, q.sum())
    m = 0.5 * (p + q)
    mask_p = p > 1e-12
    mask_q = q > 1e-12
    kl_p = float(np.sum(p[mask_p] * np.log2(p[mask_p] / np.maximum(1e-12, m[mask_p]))))
    kl_q = float(np.sum(q[mask_q] * np.log2(q[mask_q] / np.maximum(1e-12, m[mask_q]))))
    return float(np.clip(0.5 * (kl_p + kl_q), 0.0, 1.0))


def load_spatial_actor(ckpt_path: str | Path, device: torch.device) -> Tuple[SpatialSquadActorCritic, Optional[np.ndarray]]:
    ckpt = torch.load(ckpt_path, map_location=device, weights_only=False)
    arch = arch_from_ckpt(ckpt["arch"])
    model = SpatialSquadActorCritic(**arch).to(device)
    model.load_state_dict(ckpt["model_state_dict"], strict=False)
    model.eval()
    visit = ckpt.get("mean_visit", None)
    if visit is not None:
        visit = np.asarray(visit, dtype=np.float32)
    return model, visit


@dataclass
class SpatialTrainConfig:
    total_steps: int = 1_500_000   # Total agent-steps (3 agents per env step!)
    num_envs: int = 64             # 64 envs x 3 agents = 192 parallel spatial agents!
    rollout_steps: int = 48        # 192 x 48 = 9,216 agent-steps/update
    ppo_epochs: int = 3
    num_minibatches: int = 4       # 2,304 samples/minibatch in bf16 on RTX 4060!
    gamma: float = 0.985
    gae_lambda: float = 0.95
    clip_coef: float = 0.18
    vf_coef: float = 0.50
    ent_coef_start: float = 0.006
    ent_coef_end: float = 0.0012
    lr_start: float = 6.0e-4
    lr_end: float = 6.0e-5
    max_grad_norm: float = 0.6
    # Curriculum mode probability: 0.0 = pure skirmish (40s), 1.0 = pure full match (420s), 0.65 = mixed!
    full_match_prob: float = 0.0
    pure_win_reward: bool = False
    # Optional KL anchor toward BC/reference policy (gentle AlphaStar regularizer, 0.0 = off)
    kl_ref_ckpt: Optional[str] = None
    kl_coef: float = 0.0
    # Self-play & League opponent config
    self_play_start_step: int = 350_000
    self_play_prob: float = 0.50
    self_play_save_interval: int = 200_000
    self_play_pool_max: int = 8
    fixed_opponents: List[str] = field(default_factory=list)
    fixed_opponent_prob: float = 0.0
    # Win-gated JSD behavioral diversity for Exploiters (0.0 for normal Main Squad)
    novelty_refs: List[str] = field(default_factory=list)
    novelty_coef: float = 0.0
    # Tactical doctrine specialization ('balanced' | 'blitz' | 'fortress') for multi-style strategy pool!
    tactical_style: str = "balanced"
    # v13.0 PredatorMoE: End-to-end GRU-driven soft tactical formation router & PFSP PSRO opponent weighting
    num_experts: int = 1
    per_expert_bias: bool = False
    router_mi_coef: float = 0.015
    expert_div_coef: float = 0.0
    router_tv_coef: float = 0.0
    expert_lr_mult: float = 1.0
    stance_lr_mult: float = 1.0
    pfsp_beta: float = 1.5
    endgame_curriculum_prob: float = 0.0
    mixed_human_ally_prob: float = 0.0 # v15: Red Infantry replaced by diverse scripted human-like teammates so Sentry RL generalizes to real operators!
    # Optional warm-start checkpoint
    resume_ckpt: Optional[str] = None
    reset_econ_head: bool = False  # Re-init econ_head unbiased when entering full match (pure +-1 trade-off learning!)
    reset_stance_head: bool = False  # Re-init stance_head unbiased when fixing stance CD/shaping!
    reset_policy_heads: bool = False  # Re-init macro/fine/router heads while preserving vision & 6-stance mastery!
    train_experts: str = ""  # v14.3: Comma-separated expert indices (e.g. '0,4') to fine-tune while freezing shared backbone & other experts!
    save_dir: str = "checkpoints/v10_0_skirmish"
    eval_every_updates: int = 25
    eval_episodes: int = 48
    seed: int = 2027
    device: str = "cuda"


def _act_squad_sequential(
    model: SpatialSquadActorCritic,
    sp: np.ndarray,       # [K, 3, OBS_CH, W, H] (mutated in-place on ch 6 with live 0x0301 teammate targets!)
    vc: np.ndarray,       # [K, 3, OBS_VEC]
    cm: np.ndarray,       # [K, 3, N_CELLS]
    sm: np.ndarray,       # [K, 3, 6]
    em: np.ndarray,       # [K, 3, 3]
    device: torch.device,
    cv: Optional[np.ndarray] = None,       # [K, CRITIC_VEC]
    h_state: Optional[np.ndarray] = None,  # [K, 3, gru_dim]
    deterministic: bool = False,
    temperature: float = 1.0,
) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Exact sequential 0x0301 squad inference: Sentry(0) -> Leg(1) -> Tunnel(2).
    Returns:
      env_acts_out [K, 3, 4] (with fine cell_idx 0..419 for C++ env!)
      pol_acts_out [K, 3, 5] ([sec, fine_cell, stance, intent, econ] for PPO log_prob!)
      logp_out     [K, 3]
      val_out      [K, 3]
      h_out        [K, 3, gru_dim]
    """
    K = sp.shape[0]
    gdim = int(getattr(model, "gru_dim", 64))
    env_acts_out = np.zeros((K, 3, 4), dtype=np.int32)
    pol_acts_out = np.zeros((K, 3, 5), dtype=np.int32)
    logp_out = np.zeros((K, 3), dtype=np.float32)
    st_logp_out = np.zeros((K, 3), dtype=np.float32)
    val_out = np.zeros((K, 3), dtype=np.float32)
    h_out_arr = np.zeros((K, 3, gdim), dtype=np.float32)
    h_in_arr = h_state if (h_state is not None and h_state.shape == (K, 3, gdim)) else np.zeros((K, 3, gdim), dtype=np.float32)
    use_amp = (device.type == "cuda")
    m_ch = int(getattr(model, "obs_ch", OBS_CH))
    m_vc = int(getattr(model, "obs_vec", OBS_VEC))
    m_cv = int(getattr(model, "critic_vec", CRITIC_VEC))
    cv_t = torch.from_numpy(cv[:, :m_cv]).to(device, non_blocking=True) if cv is not None else None

    sp[:, 1, 6, :, :] = 0.0
    sp[:, 2, 6, :, :] = 0.0

    for slot in range(3):
        h_slot_t = torch.from_numpy(h_in_arr[:, slot]).to(device, non_blocking=True) if getattr(model, "use_gru", False) else None
        with torch.no_grad(), torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=use_amp):
            a_t, lp_t, v_t, ho_t = model.act(
                torch.from_numpy(sp[:, slot, :m_ch]).to(device, non_blocking=True),
                torch.from_numpy(vc[:, slot, :m_vc]).to(device, non_blocking=True),
                torch.from_numpy(cm[:, slot]).to(device, non_blocking=True),
                torch.from_numpy(sm[:, slot]).to(device, non_blocking=True),
                torch.from_numpy(em[:, slot]).to(device, non_blocking=True),
                critic_vec=cv_t,
                h_in=h_slot_t,
                deterministic=deterministic,
                temperature=temperature,
            )
        a_np = a_t.cpu().numpy()  # [K, 5]: [sec, fine_cell, stance, intent, econ]
        pol_acts_out[:, slot] = a_np
        logp_out[:, slot] = lp_t.cpu().numpy()
        if getattr(model, "_last_st_logp", None) is not None:
            st_logp_out[:, slot] = model._last_st_logp.cpu().numpy()
        val_out[:, slot] = v_t.cpu().numpy()
        h_out_arr[:, slot] = ho_t.float().cpu().numpy()

        if getattr(model, "use_fine_cell", False):
            fine_cells = a_np[:, 1].astype(np.int32)
        else:
            is_leg_arr = np.full(K, slot == 1, dtype=bool)
            fine_cells = resolve_sectors_to_cells(a_np[:, 0], cm[:, slot], is_leg_arr, _SECTOR_TABLES)
        env_acts_out[:, slot, 0] = fine_cells
        env_acts_out[:, slot, 1] = a_np[:, 2]
        env_acts_out[:, slot, 2] = a_np[:, 3]
        env_acts_out[:, slot, 3] = a_np[:, 4]

        # Propagate resolved fine cell ONLY from Leg (slot=1) -> Tunnel (slot=2); Sentry (slot=0) NEVER sends or receives ch 6 intent!
        if slot == 1:
            alive_mask = vc[:, slot, 3] > 0.5
            cx = fine_cells // H
            cy = fine_cells % H
            dst_slot = 2
            if True:
                for e in np.flatnonzero(alive_mask):
                    x0, y0 = int(cx[e]), int(cy[e])
                    x2_lo, x2_hi = max(0, x0 - 2), min(W, x0 + 3)
                    y2_lo, y2_hi = max(0, y0 - 2), min(H, y0 + 3)
                    sp[e, dst_slot, 6, x2_lo:x2_hi, y2_lo:y2_hi] += 0.25
                    x1_lo, x1_hi = max(0, x0 - 1), min(W, x0 + 2)
                    y1_lo, y1_hi = max(0, y0 - 1), min(H, y0 + 2)
                    sp[e, dst_slot, 6, x1_lo:x1_hi, y1_lo:y1_hi] += 0.35
                    sp[e, dst_slot, 6, x0, y0] += 0.40

    model._last_squad_st_logp = st_logp_out
    return env_acts_out, pol_acts_out, logp_out, val_out, h_out_arr


@torch.no_grad()
def evaluate_squad(
    model: SpatialSquadActorCritic,
    device: torch.device,
    mode: int = 0,
    num_episodes: int = 48,
    opponent_models: Optional[List[SpatialSquadActorCritic]] = None,
    seed: int = 9001,
    deterministic: bool = False,
    temperature: float = 0.45,
    red_aim: float = -1.0,
    blue_aim: float = -1.0,
    scenario_override: int = -1,
) -> Dict[str, object]:
    """Run fast parallel evaluation in C++ and return rich FPS + MOBA behavioral metrics."""
    E = min(32, max(8, num_episodes))
    env = SpatialVecEnvV10(num_envs=E, seed=seed)
    if red_aim > 0.0 and blue_aim > 0.0:
        env.set_eval_aim(red_aim, blue_aim)
    if scenario_override > 0:
        env.set_curriculum(1.0, scenario_override)
    modes = np.full(E, mode, dtype=np.int32)
    bstyles = np.arange(E, dtype=np.int32) % 4
    env.reset(modes, bstyles)

    use_rl_opp = opponent_models is not None and len(opponent_models) > 0
    opp_assign = np.arange(E) % len(opponent_models) if use_rl_opp else np.zeros(E, dtype=np.int32)
    use_blue_rl = np.ones(E, dtype=np.int32) if use_rl_opp else np.zeros(E, dtype=np.int32)

    gdim = int(getattr(model, "gru_dim", 64))
    red_h = np.zeros((E, 3, gdim), dtype=np.float32)
    opp_h = np.zeros((E, 3, gdim), dtype=np.float32)

    wins = draws = losses = 0
    ctrl_diffs: List[float] = []
    rk_list: List[float] = []
    bk_list: List[float] = []
    spreads: List[float] = []
    xf_rates: List[float] = []
    bb_rates: List[float] = []
    heals: List[float] = []
    pk_list: List[float] = []
    sd_list: List[float] = []
    bb_cnt_list: List[float] = []
    rh_cnt_list: List[float] = []
    end_gold_list: List[float] = []
    out_kill_list: List[float] = []
    dmg_dealt_list: List[float] = []
    dmg_taken_list: List[float] = []
    visits: List[np.ndarray] = []

    model.eval()
    steps = 0
    max_steps = 460 * max(1, (num_episodes + E - 1) // E)
    while (wins + draws + losses) < num_episodes and steps < max_steps:
        steps += 1
        sp, vc, _, cm, sm, em = env.get_red_obs()
        red_acts, _, _, _, red_h = _act_squad_sequential(
            model, sp, vc, cm, sm, em, device, h_state=red_h, deterministic=deterministic, temperature=temperature
        )

        blue_acts = None
        if use_rl_opp:
            bsp, bvc, bcm, bsm, bem = env.get_blue_obs()
            blue_acts = np.zeros((E, 3, 4), dtype=np.int32)
            for m_idx, om in enumerate(opponent_models):  # type: ignore[arg-type]
                e_ids = np.flatnonzero(opp_assign == m_idx)
                if len(e_ids) == 0:
                    continue
                ba_np, _, _, _, bh_new = _act_squad_sequential(
                    om, bsp[e_ids], bvc[e_ids], bcm[e_ids], bsm[e_ids], bem[e_ids],
                    device, h_state=opp_h[e_ids], deterministic=deterministic, temperature=temperature,
                )
                blue_acts[e_ids] = ba_np
                opp_h[e_ids] = bh_new

        _, dones, ep_stats, ep_visit = env.step(red_acts, blue_acts, use_blue_rl, modes, (bstyles + steps) % 4)
        for e in np.flatnonzero(dones):
            red_h[e] = 0.0
            opp_h[e] = 0.0
            if (wins + draws + losses) >= num_episodes:
                break
            st = ep_stats[e]
            w = int(round(float(st[1])))
            if w == 0:
                wins += 1
            elif w == 1:
                losses += 1
            else:
                draws += 1
            ctrl_diffs.append(float(st[2]))
            rk_list.append(float(st[3]))
            bk_list.append(float(st[4]))
            spreads.append(float(st[5]))
            xf_rates.append(float(st[6]))
            bb_rates.append(float(st[7]))
            heals.append(float(st[8]))
            pk_list.append(float(st[10]) if len(st) > 10 else 0.0)
            sd_list.append(float(st[11]) if len(st) > 11 else 0.0)
            bb_cnt_list.append(float(st[12]) if len(st) > 12 else 0.0)
            rh_cnt_list.append(float(st[13]) if len(st) > 13 else 0.0)
            end_gold_list.append(float(st[14]) if len(st) > 14 else 0.0)
            out_kill_list.append(float(st[15]) if len(st) > 15 else 0.0)
            dmg_dealt_list.append(float(st[16]) if len(st) > 16 else 0.0)
            dmg_taken_list.append(float(st[17]) if len(st) > 17 else 0.0)
            visits.append(ep_visit[e].copy())

    env.close()
    tot = max(1, wins + draws + losses)
    mean_visit = np.mean(visits, axis=0).astype(np.float32) if visits else np.full(N_CELLS, 1.0 / N_CELLS, dtype=np.float32)
    mean_kr = float(np.mean(rk_list)) if rk_list else 0.0
    mean_kb = float(np.mean(bk_list)) if bk_list else 0.0
    mean_dd = float(np.mean(dmg_dealt_list)) if dmg_dealt_list else 0.0
    mean_dt = float(np.mean(dmg_taken_list)) if dmg_taken_list else 0.0
    return {
        "winrate": float(wins / tot),
        "drawrate": float(draws / tot),
        "ctrl_diff": float(np.mean(ctrl_diffs)) if ctrl_diffs else 0.0,
        "kills_r": mean_kr,
        "kills_b": mean_kb,
        "kd_ratio": float(mean_kr / max(0.5, mean_kb)),
        "dmg_trade_ratio": float(mean_dd / max(1.0, mean_dt)),
        "avg_spread_m": float(np.mean(spreads)) if spreads else 0.0,
        "crossfire_rate": float(np.mean(xf_rates)) if xf_rates else 0.0,
        "bodyblock_rate": float(np.mean(bb_rates)) if bb_rates else 0.0,
        "low_hp_heals": float(np.mean(heals)) if heals else 0.0,
        "pursuit_kills_r": float(np.mean(pk_list)) if pk_list else 0.0,
        "spindown_deaths_r": float(np.mean(sd_list)) if sd_list else 0.0,
        "buybacks_r": float(np.mean(bb_cnt_list)) if bb_cnt_list else 0.0,
        "remote_heals_r": float(np.mean(rh_cnt_list)) if rh_cnt_list else 0.0,
        "end_gold_r": float(np.mean(end_gold_list)) if end_gold_list else 0.0,
        "outpost_kills_r": float(np.mean(out_kill_list)) if out_kill_list else 0.0,
        "mean_visit": mean_visit,
    }


def export_spatial_onnx(ckpt_path: str | Path, out_onnx: str | Path) -> Path:
    ckpt = torch.load(ckpt_path, map_location="cpu", weights_only=False)
    arch = arch_from_ckpt(ckpt["arch"])
    ac = SpatialSquadActorCritic(**arch)
    ac.load_state_dict(ckpt["model_state_dict"])
    ac.eval()
    deploy = SpatialDeployActor(ac)
    deploy.eval()
    out_p = Path(out_onnx)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    sp = torch.zeros(1, ac.obs_ch, W, H, dtype=torch.float32)
    vc = torch.zeros(1, ac.obs_vec, dtype=torch.float32)
    cm = torch.ones(1, N_CELLS, dtype=torch.float32)
    sm = torch.ones(1, 6, dtype=torch.float32)
    em = torch.ones(1, 3, dtype=torch.float32)
    if ac.use_gru:
        h_in = torch.zeros(1, ac.gru_dim, dtype=torch.float32)
        torch.onnx.export(
            deploy,
            (sp, vc, cm, sm, em, h_in),
            str(out_p),
            input_names=["spatial", "vec", "cell_mask", "stance_mask", "econ_mask", "h_in"],
            output_names=["sector_logits", "fine_logits", "stance_logits", "intent_logits", "econ_logits", "h_out"],
            opset_version=17,
            dynamo=False,
        )
    else:
        torch.onnx.export(
            deploy,
            (sp, vc, cm, sm, em),
            str(out_p),
            input_names=["spatial", "vec", "cell_mask", "stance_mask", "econ_mask"],
            output_names=["sector_logits", "stance_logits", "intent_logits", "econ_logits"],
            opset_version=17,
            dynamo=False,
        )
    return out_p


class SpatialSquadTrainer:
    def __init__(self, cfg: SpatialTrainConfig) -> None:
        self.cfg = cfg
        self.device = torch.device(cfg.device if (cfg.device != "cuda" or torch.cuda.is_available()) else "cpu")
        torch.manual_seed(cfg.seed)
        np.random.seed(cfg.seed)
        self.rng = np.random.default_rng(cfg.seed)

        self.save_dir = Path(cfg.save_dir)
        self.save_dir.mkdir(parents=True, exist_ok=True)
        self.pool_dir = self.save_dir / "pool"
        self.pool_dir.mkdir(exist_ok=True)

        self.env = SpatialVecEnvV10(num_envs=cfg.num_envs, seed=cfg.seed)
        if cfg.pure_win_reward:
            self.env.set_pure_win(True)
        if cfg.endgame_curriculum_prob > 0.0:
            self.env.set_curriculum(cfg.endgame_curriculum_prob, -1)
        self.model = SpatialSquadActorCritic(
            obs_ch=OBS_CH,
            obs_vec=OBS_VEC,
            critic_vec=CRITIC_VEC,
            num_experts=cfg.num_experts,
            per_expert_bias=cfg.per_expert_bias,
        ).to(self.device)
        if cfg.resume_ckpt:
            ck = torch.load(cfg.resume_ckpt, map_location=self.device, weights_only=False)
            sd = ck["model_state_dict"]
            cur_sd = self.model.state_dict()
            patched = {}
            for k, v in sd.items():
                if k not in cur_sd:
                    continue
                if v.shape == cur_sd[k].shape:
                    patched[k] = v
                elif v.ndim == 2 and v.shape[0] == cur_sd[k].shape[0] and v.shape[1] < cur_sd[k].shape[1]:
                    # Zero-pad expanded input columns (e.g. 80D -> 96D Radar-Vuln/Darts or 104D -> 120D CTDE critic!)
                    w_new = torch.zeros_like(cur_sd[k])
                    w_new[:, : v.shape[1]] = v
                    patched[k] = w_new
            missing, unexpected = self.model.load_state_dict(patched, strict=False)
            print(
                f"[Resume] Loaded weights from {cfg.resume_ckpt} (matched={len(patched)}, missing={len(missing)})",
                flush=True,
            )
        if cfg.reset_econ_head:
            nn.init.orthogonal_(self.model.econ_head.weight, gain=0.05)
            nn.init.zeros_(self.model.econ_head.bias)
            print("[EconHead] Re-initialized econ_head unbiased (50/50 exploration for pure +-1 trade-off learning!)", flush=True)
        if cfg.reset_stance_head:
            nn.init.orthogonal_(self.model.stance_head.weight, gain=0.05)
            nn.init.zeros_(self.model.stance_head.bias)
            print("[StanceHead] Re-initialized stance_head unbiased for clean stance_cd/shaping learning!", flush=True)
        if cfg.reset_policy_heads:
            def _reinit_lin(m: nn.Module, g: float) -> None:
                if isinstance(m, (nn.Linear, nn.Conv2d)):
                    nn.init.orthogonal_(m.weight, gain=g)
                    if m.bias is not None:
                        nn.init.zeros_(m.bias)
            self.model.query_proj.apply(lambda m: _reinit_lin(m, 0.6))
            _reinit_lin(self.model.spatial_bias_head, 0.1)
            if self.model.use_fine_cell:
                self.model.fine_query_proj.apply(lambda m: _reinit_lin(m, 0.6))
                _reinit_lin(self.model.fine_bias_head, 0.1)
            _reinit_lin(self.model.intent_head, 0.05)
            if self.model.moe_router is not None:
                self.model.moe_router.apply(lambda m: _reinit_lin(m, 0.05))
            print("[PolicyHeads] Re-initialized macro/fine/router heads for autonomous style discovery (vision & stance kept!)", flush=True)

        self.kl_ref_model: Optional[SpatialSquadActorCritic] = None
        if cfg.kl_ref_ckpt and cfg.kl_coef > 0.0:
            self.kl_ref_model, _ = load_spatial_actor(cfg.kl_ref_ckpt, self.device)

        self._train_exp_indices: List[int] = []
        self.router_ref_model: Optional[SpatialSquadActorCritic] = None
        if cfg.train_experts and self.model.num_experts > 1:
            sel_exp = sorted({int(x.strip()) for x in cfg.train_experts.split(",") if x.strip()})
            self._train_exp_indices = sel_exp
            if cfg.resume_ckpt:
                self.router_ref_model, _ = load_spatial_actor(cfg.resume_ckpt, self.device)
            K = self.model.num_experts
            trainable_prefixes = ("moe_router.", "critic.", "stance_v_head.")
            expert_head_modules = [
                (self.model.query_proj[-1], self.model.key_dim),
                (self.model.intent_head, 3),
                (self.model.econ_head, 3),
            ]
            if self.model.per_expert_bias:
                expert_head_modules.append((self.model.spatial_bias_head, 1))
            if self.model.use_fine_cell:
                expert_head_modules.append((self.model.fine_query_proj[-1], self.model.fine_key_dim))
            expert_param_ids = set()
            for mod, stride in expert_head_modules:
                mask_rows = torch.zeros(K * stride, dtype=torch.float32, device=self.device)
                for ei in sel_exp:
                    if 0 <= ei < K:
                        mask_rows[ei * stride:(ei + 1) * stride] = 1.0
                for p in mod.parameters():
                    expert_param_ids.add(id(p))
                    w_mask = mask_rows.view(-1, *([1] * (p.ndim - 1)))
                    p.register_hook(lambda g, m=w_mask: g * m)
            for pname, p in self.model.named_parameters():
                if pname.startswith(trainable_prefixes) or id(p) in expert_param_ids:
                    p.requires_grad_(True)
                else:
                    p.requires_grad_(False)
            print(f"[TrainExperts] Selective MoE fine-tune: experts={sel_exp} + moe_router + critic (shared backbone & other experts frozen!)", flush=True)

        expert_prefixes = ("query_proj.", "spatial_bias_head.", "fine_query_proj.", "fine_bias_head.", "intent_head.", "econ_head.")
        stance_prefixes = ("stance_mlp.", "stance_head.")
        p_base, p_exp, p_st = [], [], []
        for pname, p in self.model.named_parameters():
            if not p.requires_grad:
                continue
            if pname.startswith(stance_prefixes):
                p_st.append(p)
            elif pname.startswith(expert_prefixes):
                p_exp.append(p)
            else:
                p_base.append(p)
        param_groups = [{"params": p_base, "lr": cfg.lr_start, "lr_mult": 1.0}]
        if p_exp:
            param_groups.append({"params": p_exp, "lr": cfg.lr_start * cfg.expert_lr_mult, "lr_mult": float(cfg.expert_lr_mult)})
        if p_st:
            param_groups.append({"params": p_st, "lr": cfg.lr_start * cfg.stance_lr_mult, "lr_mult": float(cfg.stance_lr_mult)})
        self.optimizer = torch.optim.Adam(param_groups, lr=cfg.lr_start, eps=1e-5)

        # Load fixed league opponents (for Exploiter / PSRO Main training!)
        self.fixed_opp_models: List[SpatialSquadActorCritic] = []
        for p in cfg.fixed_opponents:
            m, _ = load_spatial_actor(p, self.device)
            self.fixed_opp_models.append(m)

        # Load behavioral novelty reference visitation distributions (for Exploiters!)
        self.novelty_ref_visits: List[np.ndarray] = []
        for p in cfg.novelty_refs:
            _, v = load_spatial_actor(p, self.device)
            if v is not None:
                self.novelty_ref_visits.append(v)

        # Self-play snapshot pool
        self.sp_models: List[SpatialSquadActorCritic] = []
        self.sp_paths: List[str] = []

        n_params = sum(p.numel() for p in self.model.parameters())
        print(
            f"[SpatialV10] Device={self.device} | Params={n_params:,} | Envs={cfg.num_envs} (x3={cfg.num_envs*3} agents) "
            f"| FullMatchProb={cfg.full_match_prob:.2f} | FixedOpps={len(self.fixed_opp_models)} | NovRefs={len(self.novelty_ref_visits)}",
            flush=True,
        )

    def _sample_modes_and_styles(self) -> Tuple[np.ndarray, np.ndarray]:
        E = self.cfg.num_envs
        modes = (self.rng.random(E) < self.cfg.full_match_prob).astype(np.int32)
        bstyles = self.rng.integers(0, 4, size=E, dtype=np.int32)
        return modes, bstyles

    def _save_ckpt(self, name: str, mean_visit: Optional[np.ndarray] = None, metrics: Optional[dict] = None) -> Path:
        p = self.save_dir / name
        payload = {
            "arch": self.model.arch,
            "model_state_dict": self.model.state_dict(),
            "cfg": asdict(self.cfg),
            "mean_visit": mean_visit,
            "metrics": metrics or {},
        }
        torch.save(payload, p)
        return p

    def train(self) -> Dict[str, object]:
        cfg = self.cfg
        E = cfg.num_envs
        T = cfg.rollout_steps
        A = E * 3  # 3 joint agents per env!
        steps_per_upd = T * A
        num_updates = max(1, (cfg.total_steps + steps_per_upd - 1) // steps_per_upd)

        modes, bstyles = self._sample_modes_and_styles()
        self.env.reset(modes, bstyles)

        # Assign Blue opponent per env: -1=scripted, 0..F-1=fixed_opp, F..=sp_pool
        opp_source = np.full(E, -1, dtype=np.int32)
        fixed_opp_win_ema = np.full(max(1, len(self.fixed_opp_models)), 0.50, dtype=np.float64)
        # v15: Mixed human-like teammate mode (env e has Red Infantry controlled by scripted style 0..3; PPO PG masked to Sentry!)
        red_human_ally_env = np.zeros(E, dtype=bool)
        red_ally_styles = self.rng.integers(0, 4, size=E, dtype=np.int32)
        if cfg.mixed_human_ally_prob > 0.0:
            red_human_ally_env[:] = self.rng.random(E) < cfg.mixed_human_ally_prob

        def _assign_opp(e_idx: int, global_step: int) -> None:
            n_fix = len(self.fixed_opp_models)
            n_sp = len(self.sp_models)
            u = self.rng.random()
            if n_fix > 0 and u < cfg.fixed_opponent_prob:
                if n_fix > 1 and cfg.pfsp_beta > 0.0:
                    w_pfsp = np.power(np.clip(1.05 - fixed_opp_win_ema[:n_fix], 0.08, 1.05), cfg.pfsp_beta)
                    probs = w_pfsp / np.sum(w_pfsp)
                    opp_source[e_idx] = int(self.rng.choice(n_fix, p=probs))
                else:
                    opp_source[e_idx] = int(self.rng.integers(0, n_fix))
            elif n_sp > 0 and global_step >= cfg.self_play_start_step and u < (cfg.fixed_opponent_prob + cfg.self_play_prob):
                opp_source[e_idx] = n_fix + int(self.rng.integers(0, n_sp))
            else:
                opp_source[e_idx] = -1

        # Seed step-0 self-play snapshot when pure zero-BC self-play starts immediately (self_play_start_step == 0)!
        if cfg.self_play_prob > 0.0 and cfg.self_play_start_step <= 0 and len(self.sp_models) == 0:
            sp0_path = self.pool_dir / "snap_0.pt"
            torch.save({"arch": self.model.arch, "model_state_dict": self.model.state_dict()}, sp0_path)
            snap0_m, _ = load_spatial_actor(sp0_path, self.device)
            self.sp_models.append(snap0_m)
            self.sp_paths.append(str(sp0_path))
            for e_i in range(E):
                _assign_opp(e_i, 0)

        for e in range(E):
            _assign_opp(e, 0)

        # Rollout storage (on CPU pinned/fast numpy -> moved in minibatches to RTX 4060!)
        gdim = int(self.model.gru_dim)
        buf_sp = np.zeros((T, A, OBS_CH, W, H), dtype=np.float32)
        buf_vc = np.zeros((T, A, OBS_VEC), dtype=np.float32)
        buf_cv = np.zeros((T, A, CRITIC_VEC), dtype=np.float32)
        buf_cm = np.zeros((T, A, N_CELLS), dtype=np.float32)
        buf_sm = np.zeros((T, A, 6), dtype=np.float32)
        buf_em = np.zeros((T, A, 3), dtype=np.float32)
        buf_h = np.zeros((T, A, gdim), dtype=np.float32)
        buf_act = np.zeros((T, A, 5), dtype=np.int32)
        buf_logp = np.zeros((T, A), dtype=np.float32)
        buf_st_logp = np.zeros((T, A), dtype=np.float32)
        buf_val = np.zeros((T, A), dtype=np.float32)
        buf_rew = np.zeros((T, A), dtype=np.float32)
        buf_done = np.zeros((T, A), dtype=np.float32)
        buf_rl_mask = np.ones((T, A), dtype=np.float32)
        K_exp = int(self.model.num_experts)
        buf_prev_rw = np.zeros((T, A, K_exp), dtype=np.float32)
        buf_has_prev_rw = np.zeros((T, A), dtype=np.float32)
        prev_rw_state = np.zeros((A, K_exp), dtype=np.float32)
        has_prev_rw_state = np.zeros((A,), dtype=np.float32)

        red_h = np.zeros((E, 3, gdim), dtype=np.float32)
        opp_h = np.zeros((E, 3, gdim), dtype=np.float32)

        global_step = 0
        next_sp_save = cfg.self_play_save_interval if cfg.self_play_start_step <= 0 else cfg.self_play_start_step
        best_score = -1e9
        best_eval: Dict[str, object] = {}
        t0 = time.perf_counter()

        recent_wins: List[float] = []
        recent_spreads: List[float] = []
        recent_xfs: List[float] = []
        recent_bbs: List[float] = []
        recent_heals: List[float] = []
        recent_pks: List[float] = []
        recent_sdds: List[float] = []
        recent_jsds: List[float] = []

        for upd in range(1, num_updates + 1):
            frac = float(upd - 1) / max(1, num_updates - 1)
            lr_now = cfg.lr_start + (cfg.lr_end - cfg.lr_start) * frac
            ent_now = cfg.ent_coef_start + (cfg.ent_coef_end - cfg.ent_coef_start) * frac
            for pg in self.optimizer.param_groups:
                pg["lr"] = lr_now * float(pg.get("lr_mult", 1.0))

            self.model.eval()
            for step_t in range(T):
                sp, vc, cv, cm, sm, em = self.env.get_red_obs()
                buf_h[step_t] = red_h.reshape(A, gdim)
                # Sequential 0x0301 execution mutates sp[:, 1..2, 6] IN-PLACE so saved buffer matches exact eval obs!
                red_acts, pol_acts, lp_np, val_np, red_h = _act_squad_sequential(
                    self.model, sp, vc, cm, sm, em, self.device, cv=cv, h_state=red_h, deterministic=False, temperature=1.0
                )
                step_rl_mask = np.ones((E, 3), dtype=np.float32)
                if cfg.mixed_human_ally_prob > 0.0 and np.any(red_human_ally_env):
                    h_ids = np.flatnonzero(red_human_ally_env)
                    sc_red = self.env.get_scripted_acts(0, red_ally_styles)
                    red_acts[h_ids, 1:3, :] = sc_red[h_ids, 1:3, :]
                    step_rl_mask[h_ids, 1:3] = 0.0
                buf_rl_mask[step_t] = step_rl_mask.reshape(A)
                buf_prev_rw[step_t] = prev_rw_state
                buf_has_prev_rw[step_t] = has_prev_rw_state
                if K_exp > 1 and self.model._last_router_weights is not None:
                    # Capture live router weights per squad step via a fast batched eval or reuse; here zero-overhead:
                    with torch.no_grad():
                        _, _, _, _, _, _, _ = self.model.forward_actor(
                            torch.from_numpy(sp.reshape(A, OBS_CH, W, H)).to(self.device),
                            torch.from_numpy(vc.reshape(A, OBS_VEC)).to(self.device),
                            torch.from_numpy(cm.reshape(A, N_CELLS)).to(self.device),
                            torch.from_numpy(sm.reshape(A, 6)).to(self.device),
                            torch.from_numpy(em.reshape(A, 3)).to(self.device),
                            h_in=torch.from_numpy(buf_h[step_t]).to(self.device),
                        )
                        prev_rw_state = self.model._last_router_weights.detach().cpu().numpy().reshape(A, K_exp)
                        has_prev_rw_state.fill(1.0)
                cv_rep = np.repeat(cv[:, None, :], 3, axis=1).reshape(A, CRITIC_VEC)
                buf_sp[step_t] = sp.reshape(A, OBS_CH, W, H)
                buf_vc[step_t] = vc.reshape(A, OBS_VEC)
                buf_cv[step_t] = cv_rep
                buf_cm[step_t] = cm.reshape(A, N_CELLS)
                buf_sm[step_t] = sm.reshape(A, 6)
                buf_em[step_t] = em.reshape(A, 3)
                buf_act[step_t] = pol_acts.reshape(A, 5)
                buf_logp[step_t] = lp_np.reshape(A)
                buf_st_logp[step_t] = getattr(self.model, "_last_squad_st_logp", np.zeros((E, 3), dtype=np.float32)).reshape(A)
                buf_val[step_t] = val_np.reshape(A)

                # Compute Blue RL actions sequentially for envs assigned to fixed/self-play models
                use_blue_rl = (opp_source >= 0).astype(np.int32)
                blue_acts = None
                if np.any(use_blue_rl):
                    bsp, bvc, bcm, bsm, bem = self.env.get_blue_obs()
                    blue_acts = np.zeros((E, 3, 4), dtype=np.int32)
                    all_opps = self.fixed_opp_models + self.sp_models
                    for oi, om in enumerate(all_opps):
                        e_ids = np.flatnonzero(opp_source == oi)
                        if len(e_ids) == 0:
                            continue
                        ba_np, _, _, _, bh_new = _act_squad_sequential(
                            om, bsp[e_ids], bvc[e_ids], bcm[e_ids], bsm[e_ids], bem[e_ids],
                            self.device, h_state=opp_h[e_ids], deterministic=False, temperature=0.80,
                        )
                        blue_acts[e_ids] = ba_np
                        opp_h[e_ids] = bh_new

                next_modes, next_bstyles = self._sample_modes_and_styles()
                prev_own_out = vc[:, 0, 32].copy()
                prev_opp_out = vc[:, 0, 33].copy()
                rews, dones, ep_stats, ep_visit = self.env.step(red_acts, blue_acts, use_blue_rl, next_modes, next_bstyles)

                # Win-gated JSD Behavioral Novelty + Tactical Style Specialization (balanced | blitz | fortress)
                rew_mod = rews.copy()
                style_name = str(cfg.tactical_style or "balanced").lower()
                if style_name in ("blitz", "fortress"):
                    is_full = (vc[:, 0, 29] > 0.5)
                    alive_m = (vc[:, :, 3] > 0.5) & (vc[:, :, 4] < 0.5)
                    hp_m = vc[:, :, 0]
                    pos_ec = np.argmax(sp[:, :, 3, :, :].reshape(E, 3, N_CELLS), axis=-1)
                    pos_x = (pos_ec // H).astype(np.float32) + 0.5
                    tgt_x = (np.clip(red_acts[:, :, 0], 0, N_CELLS - 1) // H).astype(np.float32) + 0.5
                    t_frac = vc[:, 0, 28]
                    own_out_ow = vc[:, 0, 34]
                    sp_next_peek, vc_next_peek, _, _, _, _ = self.env.get_red_obs()
                    not_done_full = is_full & (dones == 0)
                    if style_name == "blitz":
                        # Aggressive tempo: forward Outpost/Highland siege pressure & rapid Outpost breaking
                        d_opp_out = np.where(not_done_full, np.maximum(0.0, prev_opp_out - vc_next_peek[:, 0, 33]), 0.0)
                        rew_mod += (2.8 * d_opp_out)[:, None]
                        fwd_push = is_full[:, None] & alive_m & (hp_m >= 0.52) & (prev_opp_out[:, None] > 0.01) & (tgt_x >= 16.0)
                        rew_mod += np.where(fwd_push, np.array([0.030, 0.018, 0.018], dtype=np.float32)[None, :], 0.0)
                        siege_on = is_full[:, None] & alive_m & (prev_opp_out[:, None] > 0.01) & (pos_x >= 14.0) & (red_acts[:, :, 2] == 1)
                        rew_mod += np.where(siege_on, 0.022, 0.0)
                    elif style_name == "fortress":
                        # Disciplined counter-punch & control: hold mid/own highland, protect Own Outpost, punish reckless low-HP dives
                        mid_hold = is_full[:, None] & alive_m & (hp_m >= 0.48) & (pos_x >= 9.0) & (pos_x <= 16.5) & (prev_own_out[:, None] > 0.25)
                        rew_mod += np.where(mid_hold, 0.022, 0.0)
                        out_safe = is_full & (t_frac >= 0.22) & (prev_own_out > 0.45) & (own_out_ow > 0.0)
                        rew_mod += np.where(out_safe, 0.018, 0.0)[:, None]
                        reckless_dive = is_full[:, None] & alive_m & (hp_m < 0.48) & (pos_x >= 16.5)
                        rew_mod -= np.where(reckless_dive, 0.038, 0.0)
                        home_def_pen = is_full[:, None] & alive_m & (own_out_ow[:, None] < 0.0) & (tgt_x >= 18.0)
                        rew_mod -= np.where(home_def_pen, 0.025, 0.0)
                for e in np.flatnonzero(dones):
                    red_h[e] = 0.0
                    opp_h[e] = 0.0
                    st = ep_stats[e]
                    w = int(round(float(st[1])))
                    win_f = 1.0 if w == 0 else (0.5 if w < 0 else 0.0)
                    osrc_e = int(opp_source[e])
                    if 0 <= osrc_e < len(self.fixed_opp_models):
                        fixed_opp_win_ema[osrc_e] = 0.92 * fixed_opp_win_ema[osrc_e] + 0.08 * win_f
                    recent_wins.append(win_f)
                    recent_spreads.append(float(st[5]))
                    recent_xfs.append(float(st[6]))
                    recent_bbs.append(float(st[7]))
                    recent_heals.append(float(st[8]))
                    recent_pks.append(float(st[10]) if len(st) > 10 else 0.0)
                    recent_sdds.append(float(st[11]) if len(st) > 11 else 0.0)
                    win_gate = 1.0 if w == 0 else (0.25 if w < 0 else 0.0)
                    if self.novelty_ref_visits and cfg.novelty_coef > 0.0:
                        min_jsd = min(js_divergence(ep_visit[e], rv) for rv in self.novelty_ref_visits)
                        recent_jsds.append(min_jsd)
                        # Win-gated: full novelty bonus when winning, 0.25x on draw, 0.0 on loss (never throw games!)
                        rew_mod[e] += float(cfg.novelty_coef * win_gate * min_jsd)
                    if win_gate > 0.5:
                        ep_kr = float(st[3])
                        ep_kb = max(0.5, float(st[4]))
                        ep_outk = float(st[15]) if len(st) > 15 else 0.0
                        ep_dd = float(st[16]) if len(st) > 16 else 0.0
                        ep_dt = max(1.0, float(st[17]) if len(st) > 17 else 1.0)
                        if style_name == "blitz":
                            rew_mod[e] += 2.2 * ep_outk + 1.2 * float(np.clip((ep_kr - 5.0) / 5.0, 0.0, 1.0))
                        elif style_name == "fortress":
                            kd_ep = ep_kr / ep_kb
                            tr_ep = ep_dd / ep_dt
                            own_out_alive = 1.0 if float(prev_own_out[e]) > 0.05 else 0.0
                            rew_mod[e] += (
                                1.8 * float(np.clip((kd_ep - 1.15) / 1.4, 0.0, 1.0))
                                + 1.4 * float(np.clip((tr_ep - 1.05) / 0.8, 0.0, 1.0))
                                + 1.1 * float(np.clip(float(st[2]) / 400.0, 0.0, 1.0))
                                + 1.0 * own_out_alive
                            )
                    _assign_opp(int(e), global_step)
                    if cfg.mixed_human_ally_prob > 0.0:
                        red_human_ally_env[e] = bool(self.rng.random() < cfg.mixed_human_ally_prob)
                        red_ally_styles[e] = int(self.rng.integers(0, 4))

                buf_rew[step_t] = rew_mod.reshape(A)
                buf_done[step_t] = np.repeat(dones.astype(np.float32), 3)
                for e_d in np.flatnonzero(dones):
                    has_prev_rw_state[e_d * 3 : (e_d + 1) * 3] = 0.0
                global_step += A

            # Bootstrap last value for GAE (using exact carried red_h!)
            sp_n, vc_n, cv_n, cm_n, sm_n, em_n = self.env.get_red_obs()
            cv_n_rep = np.repeat(cv_n[:, None, :], 3, axis=1).reshape(A, CRITIC_VEC)
            with torch.no_grad():
                _, _, next_val_t, _ = self.model.act(
                    torch.from_numpy(sp_n.reshape(A, OBS_CH, W, H)).to(self.device),
                    torch.from_numpy(vc_n.reshape(A, OBS_VEC)).to(self.device),
                    torch.from_numpy(cm_n.reshape(A, N_CELLS)).to(self.device),
                    torch.from_numpy(sm_n.reshape(A, 6)).to(self.device),
                    torch.from_numpy(em_n.reshape(A, 3)).to(self.device),
                    critic_vec=torch.from_numpy(cv_n_rep).to(self.device),
                    h_in=torch.from_numpy(red_h.reshape(A, gdim)).to(self.device),
                )
            next_val = next_val_t.cpu().numpy()

            # Compute GAE
            adv = np.zeros((T, A), dtype=np.float32)
            last_gae = np.zeros(A, dtype=np.float32)
            for t_i in reversed(range(T)):
                next_nonterm = 1.0 - buf_done[t_i]
                next_v = next_val if t_i == T - 1 else buf_val[t_i + 1]
                delta = buf_rew[t_i] + cfg.gamma * next_v * next_nonterm - buf_val[t_i]
                last_gae = delta + cfg.gamma * cfg.gae_lambda * next_nonterm * last_gae
                adv[t_i] = last_gae
            ret = adv + buf_val
            # Factored short-horizon Sentry stance return (gamma_st=0.82 -> ~5-step / 7.5s window matching stance_cd=5.0s!)
            st_rew = np.clip(buf_rew, -4.0, 4.0)
            st_ret = np.zeros((T, A), dtype=np.float32)
            running_st = np.zeros((A,), dtype=np.float32)
            for t_i in reversed(range(T)):
                running_st = st_rew[t_i] + 0.82 * (1.0 - buf_done[t_i]) * running_st
                st_ret[t_i] = running_st
            b_st_logp = buf_st_logp.reshape(T * A)
            b_st_ret = st_ret.reshape(T * A)

            # Flatten & PPO update on GPU
            B = T * A
            b_sp = buf_sp.reshape(B, OBS_CH, W, H)
            b_vc = buf_vc.reshape(B, OBS_VEC)
            b_cv = buf_cv.reshape(B, CRITIC_VEC)
            b_cm = buf_cm.reshape(B, N_CELLS)
            b_sm = buf_sm.reshape(B, 6)
            b_em = buf_em.reshape(B, 3)
            b_h = buf_h.reshape(B, gdim)
            b_act = buf_act.reshape(B, 5)
            b_logp = buf_logp.reshape(B)
            b_adv = adv.reshape(B)
            b_ret = ret.reshape(B)
            b_val = buf_val.reshape(B)
            b_prev_rw = buf_prev_rw.reshape(B, K_exp)
            b_has_prev_rw = buf_has_prev_rw.reshape(B)
            b_rl_mask = buf_rl_mask.reshape(B)

            b_adv = (b_adv - b_adv.mean()) / (b_adv.std() + 1e-8)

            self.model.train()
            mb_size = max(64, B // cfg.num_minibatches)
            ent_vals = []
            moe_usage_acc = None
            moe_std_acc = 0.0
            moe_ediv_acc = 0.0
            moe_usage_cnt = 0
            use_amp = (self.device.type == "cuda")
            for _ in range(cfg.ppo_epochs):
                perm = self.rng.permutation(B)
                for start in range(0, B, mb_size):
                    mb = perm[start : start + mb_size]
                    with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=use_amp):
                        new_lp, ent, new_v = self.model.evaluate_actions(
                            torch.from_numpy(b_sp[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_vc[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_cv[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_cm[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_sm[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_em[mb]).to(self.device, non_blocking=True),
                            torch.from_numpy(b_act[mb]).long().to(self.device, non_blocking=True),
                            h_in=torch.from_numpy(b_h[mb]).to(self.device, non_blocking=True),
                        )
                        old_lp = torch.from_numpy(b_logp[mb]).to(self.device, non_blocking=True)
                        mb_adv = torch.from_numpy(b_adv[mb]).to(self.device, non_blocking=True)
                        mb_ret = torch.from_numpy(b_ret[mb]).to(self.device, non_blocking=True)
                        old_v = torch.from_numpy(b_val[mb]).to(self.device, non_blocking=True)

                        ratio = torch.exp(torch.clamp(new_lp.float() - old_lp.float(), -10.0, 10.0))
                        pg1 = -mb_adv * ratio
                        pg2 = -mb_adv * torch.clamp(ratio, 1.0 - cfg.clip_coef, 1.0 + cfg.clip_coef)
                        mb_rl_m = torch.from_numpy(b_rl_mask[mb]).to(self.device, non_blocking=True)
                        rl_denom = torch.clamp(mb_rl_m.sum(), min=1.0)
                        pg_loss = (torch.max(pg1, pg2) * mb_rl_m).sum() / rl_denom

                        v_clip = old_v + torch.clamp(new_v.float() - old_v, -cfg.clip_coef, cfg.clip_coef)
                        v_loss = 0.5 * torch.max((new_v.float() - mb_ret) ** 2, (v_clip - mb_ret) ** 2).mean()
                        ent_mean = (ent.float() * mb_rl_m).sum() / rl_denom
                        loss = pg_loss + cfg.vf_coef * v_loss - ent_now * ent_mean
                        mb_sm_t = torch.from_numpy(b_sm[mb]).to(self.device, non_blocking=True)
                        st_active = (mb_sm_t.sum(dim=-1) > 1.5)
                        if bool(st_active.any()) and self.model._last_st_logp is not None and self.model._last_st_ent is not None and self.model._last_st_val is not None:
                            new_st_lp = self.model._last_st_logp.float()[st_active]
                            new_st_ent = self.model._last_st_ent.float()[st_active]
                            st_v = self.model._last_st_val.float()[st_active]
                            old_st_lp = torch.from_numpy(b_st_logp[mb]).to(self.device, non_blocking=True)[st_active]
                            st_ret_mb = torch.from_numpy(b_st_ret[mb]).to(self.device, non_blocking=True)[st_active]
                            st_v_loss = 0.5 * ((st_v - st_ret_mb) ** 2).mean()
                            st_a = st_ret_mb - st_v.detach()
                            if st_a.numel() > 2:
                                st_a = (st_a - st_a.mean()) / (st_a.std() + 1e-6)
                            st_ratio = torch.exp(torch.clamp(new_st_lp - old_st_lp, -10.0, 10.0))
                            st_pg1 = -st_a * st_ratio
                            st_pg2 = -st_a * torch.clamp(st_ratio, 1.0 - cfg.clip_coef, 1.0 + cfg.clip_coef)
                            st_pg = torch.max(st_pg1, st_pg2).mean()
                            st_ent_coef = max(0.0045, ent_now * 2.5)
                            loss = loss + 0.55 * st_pg + 0.25 * st_v_loss - st_ent_coef * new_st_ent.mean()
                        # v13.0 PredatorMoE Sharp Mutual Information regularizer:
                        # Minimizing (1.20 * H_cond - 1.50 * H_marg) has its unique global optimum at
                        # sharp, decisive per-state dynamic switching (low H_cond) with balanced multi-expert
                        # utilization across match situations (high H_marg) — prevents both uniform averaging & collapse!
                        rw = self.model._last_router_weights
                        if rw is not None and (cfg.router_mi_coef > 0.0 or self._train_exp_indices):
                            w_mean = rw.mean(dim=0)
                            if cfg.router_mi_coef > 0.0 and not self._train_exp_indices:
                                h_marg = -(w_mean * torch.log(w_mean + 1e-8)).sum()
                                h_cond = -(rw * torch.log(rw + 1e-8)).sum(dim=-1).mean()
                                loss = loss + cfg.router_mi_coef * (1.20 * h_cond - 1.50 * h_marg)
                            w_np = w_mean.detach().cpu().numpy()
                            moe_usage_acc = w_np if moe_usage_acc is None else (moe_usage_acc + w_np)
                            moe_std_acc += float(rw.detach().std(dim=0).mean().item())
                            moe_usage_cnt += 1
                        if rw is not None and self._train_exp_indices:
                            mb_vc_t = torch.from_numpy(b_vc[mb]).to(self.device, non_blocking=True)
                            cb_urg = mb_vc_t[:, 98]
                            ctrl_n = mb_vc_t[:, 96]
                            norm_mask = (cb_urg < 0.05) & (ctrl_n > -0.08)
                            if self.router_ref_model is not None and bool(norm_mask.any()):
                                with torch.no_grad():
                                    self.router_ref_model.forward_actor(
                                        torch.from_numpy(b_sp[mb]).to(self.device, non_blocking=True),
                                        mb_vc_t,
                                        torch.from_numpy(b_cm[mb]).to(self.device, non_blocking=True),
                                        torch.from_numpy(b_sm[mb]).to(self.device, non_blocking=True),
                                        torch.from_numpy(b_em[mb]).to(self.device, non_blocking=True),
                                        h_in=torch.from_numpy(b_h[mb]).to(self.device, non_blocking=True),
                                    )
                                    ref_rw = self.router_ref_model._last_router_weights
                                if ref_rw is not None:
                                    anchor_l = (((rw - ref_rw) ** 2).sum(dim=-1) * norm_mask.float()).sum() / torch.clamp(norm_mask.float().sum(), min=1.0)
                                    loss = loss + 2.5 * anchor_l
                            cb_mask = (cb_urg >= 0.10) | (ctrl_n <= -0.10)
                            if bool(cb_mask.any()):
                                sel_prob = sum(rw[:, ei] for ei in self._train_exp_indices)
                                cb_l = -(torch.log(torch.clamp(sel_prob, min=1e-4)) * cb_mask.float()).sum() / torch.clamp(cb_mask.float().sum(), min=1.0)
                                loss = loss + 0.18 * cb_l
                        if rw is not None and cfg.router_tv_coef > 0.0:
                            mb_prw = torch.from_numpy(b_prev_rw[mb]).to(self.device, non_blocking=True)
                            mb_hp = torch.from_numpy(b_has_prev_rw[mb]).to(self.device, non_blocking=True)
                            if float(mb_hp.sum().item()) > 0.5:
                                tv = ((rw - mb_prw).abs().sum(dim=-1) * mb_hp).sum() / torch.clamp(mb_hp.sum(), min=1.0)
                                loss = loss + cfg.router_tv_coef * tv
                        esec = self.model._last_expert_sec_logits
                        if esec is not None and K_exp > 1:
                            ep = F.softmax(esec.float(), dim=-1)  # [B, K, 98]
                            ep_log = torch.log(torch.clamp(ep, min=1e-8))
                            jsd_sum = torch.tensor(0.0, device=self.device)
                            n_pairs = 0
                            for i_e in range(K_exp):
                                for j_e in range(i_e + 1, K_exp):
                                    pm = 0.5 * (ep[:, i_e] + ep[:, j_e])
                                    pm_log = torch.log(torch.clamp(pm, min=1e-8))
                                    kl_i = (ep[:, i_e] * (ep_log[:, i_e] - pm_log)).sum(dim=-1)
                                    kl_j = (ep[:, j_e] * (ep_log[:, j_e] - pm_log)).sum(dim=-1)
                                    jsd_sum = jsd_sum + 0.5 * (kl_i + kl_j).mean()
                                    n_pairs += 1
                            mean_ediv = jsd_sum / max(1, n_pairs)
                            moe_ediv_acc += float(mean_ediv.detach().item())
                            if cfg.expert_div_coef > 0.0:
                                loss = loss - cfg.expert_div_coef * torch.clamp(mean_ediv, max=0.45)

                    self.optimizer.zero_grad(set_to_none=True)
                    loss.backward()
                    nn.utils.clip_grad_norm_(self.model.parameters(), cfg.max_grad_norm)
                    self.optimizer.step()
                    ent_vals.append(float(ent_mean.item()))

            # Snapshot into self-play pool
            if global_step >= next_sp_save and cfg.self_play_prob > 0.0:
                next_sp_save += cfg.self_play_save_interval
                sp_path = self.pool_dir / f"snap_{global_step}.pt"
                torch.save({"arch": self.model.arch, "model_state_dict": self.model.state_dict()}, sp_path)
                snap_m, _ = load_spatial_actor(sp_path, self.device)
                self.sp_models.append(snap_m)
                self.sp_paths.append(str(sp_path))
                if len(self.sp_models) > cfg.self_play_pool_max:
                    self.sp_models.pop(0)
                    self.sp_paths.pop(0)

            # Logging
            if upd % 10 == 0 or upd == 1 or upd == num_updates:
                dt_s = time.perf_counter() - t0
                sps = global_step / max(1e-3, dt_s)
                w_m = float(np.mean(recent_wins[-120:])) if recent_wins else 0.0
                sp_m = float(np.mean(recent_spreads[-120:])) if recent_spreads else 0.0
                xf_m = float(np.mean(recent_xfs[-120:])) if recent_xfs else 0.0
                bb_m = float(np.mean(recent_bbs[-120:])) if recent_bbs else 0.0
                hl_m = float(np.mean(recent_heals[-120:])) if recent_heals else 0.0
                jsd_str = f" | jsd={float(np.mean(recent_jsds[-120:])):.3f}" if recent_jsds else ""
                moe_str = ""
                if moe_usage_acc is not None and moe_usage_cnt > 0:
                    mu = moe_usage_acc / float(moe_usage_cnt)
                    msw = moe_std_acc / float(moe_usage_cnt)
                    med = moe_ediv_acc / float(moe_usage_cnt)
                    moe_str = " | moe=[" + ",".join(f"{x:.2f}" for x in mu) + f"] sw={msw:.2f} ediv={med:.3f}"
                print(
                    f"[Upd {upd:4d}/{num_updates}] step={global_step:8d} | SPS={sps:7.0f} "
                    f"| win={w_m*100:5.1f}% | spread={sp_m:4.2f}m | xf={xf_m*100:4.1f}% | bb={bb_m*100:4.1f}% "
                    f"| heal={hl_m:4.2f} | ent={np.mean(ent_vals):.2f} | sp={len(self.sp_models)}{jsd_str}{moe_str}",
                    flush=True,
                )

            # Periodic structured evaluation
            if upd % cfg.eval_every_updates == 0 or upd == num_updates:
                eval_mode = 1 if cfg.full_match_prob >= 0.5 else 0
                ev_opp = self.fixed_opp_models if self.fixed_opp_models else None
                ev = evaluate_squad(
                    self.model, self.device, mode=eval_mode, num_episodes=cfg.eval_episodes,
                    opponent_models=ev_opp, seed=9001 + upd, temperature=0.40,
                )
                mv: np.ndarray = ev["mean_visit"]  # type: ignore[assignment]
                min_jsd = min((js_divergence(mv, rv) for rv in self.novelty_ref_visits), default=0.0)
                opp_lbl = "FixedLeague" if ev_opp else "Scripted4Style"
                print(
                    f"  >>> EVAL vs {opp_lbl} (mode={eval_mode}) @ {global_step:,}: "
                    f"win={ev['winrate']*100:5.1f}% | K/D={ev['kills_r']:.2f}/{ev['kills_b']:.2f} (r={ev['kd_ratio']:.2f}, dmgTr={ev['dmg_trade_ratio']:.2f}) "
                    f"| pk={ev['pursuit_kills_r']:.1f} | sdd={ev['spindown_deaths_r']:.2f} "
                    f"| ctrl_d={ev['ctrl_diff']:+6.1f} | spread={ev['avg_spread_m']:.2f}m "
                    f"| xf={ev['crossfire_rate']*100:4.1f}% | bb={ev['bodyblock_rate']*100:4.1f}% "
                    f"| heals={ev['low_hp_heals']:.2f} | econ(bb={ev['buybacks_r']:.2f},rh={ev['remote_heals_r']:.2f},g={ev['end_gold_r']:.0f},outK={ev['outpost_kills_r']:.2f}) | min_jsd={min_jsd:.3f}",
                    flush=True,
                )
                ev_clean = {k: v for k, v in ev.items() if k != "mean_visit"}
                ev_clean["min_jsd"] = min_jsd
                # Anti-Exploit Fight-Macro Balanced Selection Score (NEVER crown negative-K/D cheese as best.pt!):
                kd_bon = 0.15 * min(1.25, float(ev["kd_ratio"])) + 0.15 * min(1.25, float(ev["dmg_trade_ratio"]))
                cheese_pen = 0.0
                if float(ev["kd_ratio"]) < 0.85:
                    cheese_pen += 0.25 * (0.85 - float(ev["kd_ratio"]))
                if float(ev["dmg_trade_ratio"]) < 0.85:
                    cheese_pen += 0.25 * (0.85 - float(ev["dmg_trade_ratio"]))
                style_bon = 0.0
                if float(ev["winrate"]) >= 0.48:
                    if str(cfg.tactical_style).lower() == "blitz":
                        style_bon = 0.20 * float(ev["outpost_kills_r"])
                    elif str(cfg.tactical_style).lower() == "fortress":
                        style_bon = 0.14 * min(1.0, max(0.0, float(ev["kd_ratio"]) - 1.0)) + 0.10 * min(1.0, max(0.0, float(ev["dmg_trade_ratio"]) - 1.0))
                sel_score = float(ev["winrate"]) + kd_bon + style_bon - cheese_pen + (0.45 * min_jsd if (self.novelty_ref_visits and float(ev["winrate"]) >= 0.48) else 0.0)
                if self._train_exp_indices and cfg.endgame_curriculum_prob > 0.0:
                    ev_cb = evaluate_squad(
                        self.model, self.device, mode=1, num_episodes=16,
                        opponent_models=ev_opp, seed=9501 + upd, temperature=0.30,
                        scenario_override=12,
                    )
                    print(
                        f"  >>> EVAL_CB_L2 @ {global_step:,}: win={ev_cb['winrate']*100:5.1f}% "
                        f"| outK={ev_cb['outpost_kills_r']:.2f} | ctrl_d={ev_cb['ctrl_diff']:+6.1f}",
                        flush=True,
                    )
                    ev_clean["cb_l2_winrate"] = ev_cb["winrate"]
                    ev_clean["cb_l2_outK"] = ev_cb["outpost_kills_r"]
                    sel_score = (0.45 * float(ev["winrate"]) + 0.55 * float(ev_cb["winrate"])) if (float(ev["winrate"]) >= 0.45 or best_eval is None) else -1.0
                if sel_score >= best_score:
                    best_score = sel_score
                    best_eval = ev_clean
                    self._save_ckpt("best.pt", mean_visit=mv, metrics=ev_clean)
                self._save_ckpt("latest.pt", mean_visit=mv, metrics=ev_clean)

        self.env.close()
        return best_eval
