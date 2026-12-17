#!/usr/bin/env python3
"""30-second self-generated multi-style BC + Terminal +-1 Critic warm-start (ZERO external data, 100% official RMUC 2027 rules!)."""

from __future__ import annotations

import argparse
import time
from pathlib import Path
import sys
from typing import List

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.env import CRITIC_VEC, H, N_CELLS, OBS_CH, OBS_VEC, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.network import SpatialSquadActorCritic
from sentry_sim.spatial_v10.sector_map import build_sector_tables
from sentry_sim.spatial_v10.trainer import evaluate_squad


def collect_self_generated_demos(num_episodes: int = 128, gamma: float = 0.996, seed: int = 3001) -> dict:
    t0 = time.perf_counter()
    E = 64
    env = SpatialVecEnvV10(num_envs=E, seed=seed)
    env.set_pure_win(True)
    rng = np.random.default_rng(seed)
    c2s = build_sector_tables()["cell_to_sector"]

    modes = np.ones(E, dtype=np.int32)
    r_styles = rng.integers(0, 4, size=E, dtype=np.int32)
    b_styles = rng.integers(0, 4, size=E, dtype=np.int32)
    env.reset(modes, b_styles)
    ubr = np.zeros(E, dtype=np.int32)

    # Per-env trajectory accumulators
    ep_bufs = [[] for _ in range(E)]
    sp_list: List[np.ndarray] = []
    vc_list: List[np.ndarray] = []
    cv_list: List[np.ndarray] = []
    cm_list: List[np.ndarray] = []
    sm_list: List[np.ndarray] = []
    em_list: List[np.ndarray] = []
    act_list: List[np.ndarray] = []
    val_tgt_list: List[np.ndarray] = []
    is_win_list: List[np.ndarray] = []

    done_eps = 0
    win_eps = 0
    while done_eps < num_episodes:
        sp, vc, cv, cm, sm, em = env.get_red_obs()
        ra = env.get_scripted_acts(0, r_styles)  # [E, 3, 4] with fine cells

        # Apply exact sequential 0x0301 ch 6 halo so BC observations match PPO/eval 1:1!
        sp_seq = sp.copy()
        sp_seq[:, 1, 6, :, :] = 0.0
        sp_seq[:, 2, 6, :, :] = 0.0
        for slot in range(2):
            fc = ra[:, slot, 0]
            alive_m = vc[:, slot, 3] > 0.5
            cx, cy = fc // H, fc % H
            for dst in range(slot + 1, 3):
                for e in np.flatnonzero(alive_m):
                    x0, y0 = int(cx[e]), int(cy[e])
                    sp_seq[e, dst, 6, max(0, x0 - 2):min(W, x0 + 3), max(0, y0 - 2):min(H, y0 + 3)] += 0.25
                    sp_seq[e, dst, 6, max(0, x0 - 1):min(W, x0 + 2), max(0, y0 - 1):min(H, y0 + 2)] += 0.35
                    sp_seq[e, dst, 6, x0, y0] += 0.40

        pol_a = np.zeros((E, 3, 5), dtype=np.int32)
        pol_a[:, :, 0] = c2s[ra[:, :, 0]]
        pol_a[:, :, 1] = ra[:, :, 0]
        pol_a[:, :, 2] = ra[:, :, 1]
        pol_a[:, :, 3] = ra[:, :, 2]
        pol_a[:, :, 4] = ra[:, :, 3]

        # Subsample every 2nd step (every 3s) for compact, diverse, high-signal dataset
        for e in range(E):
            if len(ep_bufs[e]) < 285:
                ep_bufs[e].append((
                    sp_seq[e].astype(np.float16),
                    vc[e].copy(),
                    cv[e].copy(),
                    cm[e].copy(),
                    sm[e].copy(),
                    em[e].copy(),
                    pol_a[e].copy(),
                ))

        next_bs = rng.integers(0, 4, size=E, dtype=np.int32)
        _, dones, ep_stats, _ = env.step(ra, None, ubr, modes, next_bs)
        for e in np.flatnonzero(dones):
            w = int(round(float(ep_stats[e, 1])))
            traj = ep_bufs[e]
            ep_bufs[e] = []
            r_styles[e] = int(rng.integers(0, 4))
            if done_eps >= num_episodes or len(traj) < 20:
                continue
            done_eps += 1
            term_r = 1.0 if w == 0 else (-1.0 if w == 1 else -0.1)
            if w == 0:
                win_eps += 1
            L = len(traj)
            # Keep every 2nd frame for diversity (all frames for critic value!)
            for idx in range(0, L, 2):
                sp_i, vc_i, cv_i, cm_i, sm_i, em_i, act_i = traj[idx]
                disc = term_r * (gamma ** (L - 1 - idx))
                sp_list.append(sp_i)
                vc_list.append(vc_i)
                cv_list.append(np.repeat(cv_i[None, :], 3, axis=0))
                cm_list.append(cm_i)
                sm_list.append(sm_i)
                em_list.append(em_i)
                act_list.append(act_i)
                val_tgt_list.append(np.full(3, disc, dtype=np.float32))
                is_win_list.append(np.full(3, 1.0 if w == 0 else 0.0, dtype=np.float32))

    env.close()
    dt = time.perf_counter() - t0
    sp_arr = np.concatenate(sp_list, axis=0)  # [N, 19, 28, 15] float16
    vc_arr = np.concatenate(vc_list, axis=0)
    cv_arr = np.concatenate(cv_list, axis=0)
    cm_arr = np.concatenate(cm_list, axis=0)
    sm_arr = np.concatenate(sm_list, axis=0)
    em_arr = np.concatenate(em_list, axis=0)
    act_arr = np.concatenate(act_list, axis=0)
    val_arr = np.concatenate(val_tgt_list, axis=0)
    win_arr = np.concatenate(is_win_list, axis=0)
    bb_cnt = int(((act_arr[:, 4] == 1) & (win_arr > 0.5)).sum())
    rh_cnt = int(((act_arr[:, 4] == 2) & (win_arr > 0.5)).sum())
    ec_ch_cnt = int((((em_arr[:, 1] > 0.5) | (em_arr[:, 2] > 0.5)) & (win_arr > 0.5)).sum())
    print(
        f"[BC Data] Collected {done_eps} official 420s matches ({win_eps} Red wins) -> {len(val_arr):,} agent samples "
        f"({int(win_arr.sum()):,} winning Actor samples | econ_choices={ec_ch_cnt:,}, buyback={bb_cnt:,}, rem_heal={rh_cnt:,}) in {dt:.2f}s!",
        flush=True,
    )
    return {
        "sp": sp_arr, "vc": vc_arr, "cv": cv_arr, "cm": cm_arr,
        "sm": sm_arr, "em": em_arr, "act": act_arr, "val": val_arr, "win": win_arr,
    }


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--episodes", type=int, default=140)
    p.add_argument("--epochs", type=int, default=12)
    p.add_argument("--batch-size", type=int, default=1024)
    p.add_argument("--lr", type=float, default=1.2e-3)
    p.add_argument("--out", type=str, default=str(ROOT / "checkpoints" / "v10_2_bc_warmstart" / "best.pt"))
    args = p.parse_args()

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    data = collect_self_generated_demos(num_episodes=args.episodes)

    model = SpatialSquadActorCritic().to(device)
    opt = torch.optim.Adam(model.parameters(), lr=args.lr, eps=1e-5)
    rng = np.random.default_rng(42)

    N_tot = len(data["val"])
    t0 = time.perf_counter()
    for ep in range(1, args.epochs + 1):
        model.train()
        perm = rng.permutation(N_tot)
        tot_aloss = tot_vloss = tot_acc = 0.0
        tot_ec_hit = tot_ec_cnt = 0.0
        nb = 0
        for s in range(0, N_tot, args.batch_size):
            mb = perm[s : s + args.batch_size]
            sp = torch.from_numpy(data["sp"][mb].astype(np.float32)).to(device, non_blocking=True)
            vc = torch.from_numpy(data["vc"][mb]).to(device, non_blocking=True)
            cv = torch.from_numpy(data["cv"][mb]).to(device, non_blocking=True)
            cm = torch.from_numpy(data["cm"][mb]).to(device, non_blocking=True)
            sm = torch.from_numpy(data["sm"][mb]).to(device, non_blocking=True)
            em = torch.from_numpy(data["em"][mb]).to(device, non_blocking=True)
            act = torch.from_numpy(data["act"][mb]).long().to(device, non_blocking=True)
            vt = torch.from_numpy(data["val"][mb]).to(device, non_blocking=True)
            wm = torch.from_numpy(data["win"][mb]).to(device, non_blocking=True)

            with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                sec_l, fine_l_all, st_l, in_l, ec_l, critic_ctx, _ = model.forward_actor(sp, vc, cm, sm, em)
                val_p = model.forward_value(cv, critic_ctx)

                # Actor BC strictly on WINNING episodes & alive legal targets (NO label_smoothing over -1e9 masked logits!)
                alive_w = wm * (vc[:, 3] > 0.5).float()
                target_valid = (sec_l.gather(1, act[:, 0:1]).squeeze(1) > -1e5).float() * alive_w
                w_sum = torch.clamp(target_valid.sum(), min=1.0)
                l_sec = (F.cross_entropy(sec_l, act[:, 0], reduction="none") * target_valid).sum() / w_sum

                # Stage B: Within-sector 1m fine-cell BC loss
                masked_fine = model.mask_fine_logits_for_sector(fine_l_all, act[:, 0], cm)
                fine_valid = (masked_fine.gather(1, act[:, 1:2]).squeeze(1) > -1e5).float() * target_valid
                l_fine = (F.cross_entropy(masked_fine, act[:, 1], reduction="none") * fine_valid).sum() / torch.clamp(fine_valid.sum(), min=1.0)

                st_valid = (st_l.gather(1, act[:, 2:3]).squeeze(1) > -1e5).float() * alive_w
                l_st = (F.cross_entropy(st_l, act[:, 2], reduction="none") * st_valid).sum() / torch.clamp(st_valid.sum(), min=1.0)
                # Label-smoothed intent BC so Infantry stays open to discovering Outpost siege via pure +-1 RL!
                l_in = (F.cross_entropy(in_l, act[:, 3], reduction="none", label_smoothing=0.12) * alive_w).sum() / torch.clamp(alive_w.sum(), min=1.0)
                # Leave econ_head UNBIASED during BC (weight=0.0): let pure +-1 PPO discover Buyback & Remote Heal trade-offs!
                ec_has_choice = ((em[:, 1] > 0.5) | (em[:, 2] > 0.5)).float()
                ec_valid = (ec_l.gather(1, act[:, 4:5]).squeeze(1) > -1e5).float() * wm * ec_has_choice
                a_loss = l_sec + 0.55 * l_fine + 0.35 * l_st + 0.25 * l_in

                # Critic pretraining on ALL episodes' true discounted +-1 terminal win/loss!
                v_loss = F.mse_loss(val_p, vt)
                loss = a_loss + 1.0 * v_loss

            opt.zero_grad(set_to_none=True)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()

            with torch.no_grad():
                pred_sec = sec_l.argmax(dim=-1)
                acc = ((pred_sec == act[:, 0]).float() * target_valid).sum() / w_sum
                pred_ec = ec_l.argmax(dim=-1)
                tot_ec_hit += float(((pred_ec == act[:, 4]).float() * ec_valid).sum().item())
                tot_ec_cnt += float(ec_valid.sum().item())
            tot_aloss += float(a_loss.item())
            tot_vloss += float(v_loss.item())
            tot_acc += float(acc.item())
            nb += 1

        if ep in (1, 4, 8, args.epochs):
            ec_acc_p = 100.0 * tot_ec_hit / max(1.0, tot_ec_cnt)
            print(
                f"[BC Epoch {ep:2d}/{args.epochs}] t={time.perf_counter()-t0:4.1f}s | "
                f"actor_ce={tot_aloss/nb:.3f} | sec_top1={tot_acc/nb*100:5.1f}% | econ_acc={ec_acc_p:5.1f}% | critic_mse={tot_vloss/nb:.4f}",
                flush=True,
            )

    # Evaluate BC warm-start immediately on 100% official RMUC 2027 rules!
    ev = evaluate_squad(model, device, mode=1, num_episodes=24, opponent_models=None, seed=4242, temperature=0.45)
    ev_g = evaluate_squad(model, device, mode=1, num_episodes=24, opponent_models=None, seed=4242, deterministic=True)
    print(
        f"[BC Eval temp=0.45] win={ev['winrate']*100:5.1f}% draw={ev['drawrate']*100:4.1f}% | "
        f"K/D={ev['kills_r']:.2f}/{ev['kills_b']:.2f} | ctrl={ev['ctrl_diff']:+6.1f} | "
        f"spread={ev['avg_spread_m']:.2f}m | xf={ev['crossfire_rate']*100:4.1f}% | bb={ev['bodyblock_rate']*100:4.1f}% | heals={ev['low_hp_heals']:.2f}",
        flush=True,
    )
    print(
        f"[BC Eval greedy   ] win={ev_g['winrate']*100:5.1f}% draw={ev_g['drawrate']*100:4.1f}% | "
        f"K/D={ev_g['kills_r']:.2f}/{ev_g['kills_b']:.2f} | ctrl={ev_g['ctrl_diff']:+6.1f} | "
        f"spread={ev_g['avg_spread_m']:.2f}m | xf={ev_g['crossfire_rate']*100:4.1f}% | bb={ev_g['bodyblock_rate']*100:4.1f}% | heals={ev_g['low_hp_heals']:.2f}",
        flush=True,
    )

    out_p = Path(args.out)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    torch.save(
        {
            "arch": model.arch,
            "model_state_dict": model.state_dict(),
            "mean_visit": ev["mean_visit"],
            "metrics": {k: v for k, v in ev.items() if k != "mean_visit"},
        },
        out_p,
    )
    print(f"Saved BC warm-start checkpoint -> {out_p}", flush=True)


if __name__ == "__main__":
    main()
