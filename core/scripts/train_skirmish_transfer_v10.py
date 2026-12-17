#!/usr/bin/env python3
"""Direction C: Two-Stage Pure +-1 Curriculum (3v3 Pick-off Skirmish -> Full 420s Official Match).

Strictly 100% official RMUC 2027 physics and pure terminal +-1 win/loss (pure_win_reward=True,
ZERO manual dense reward shaping, ZERO custom rules):
  - Stage 1 (Skirmish Specialist, mode=0, full_match_prob=0.0):
      Warm-starts from clean BC, trains on 3v3 pure combat skirmishes (40s) with pure +-1
      win/loss (gamma=0.985, gae_lambda=0.95) + 40% self-play to master 3v1 pick-offs,
      flanking, crossfire angles, and low-HP retreat/kiting without 420s credit-assignment noise.
      Saves `<save_dir>/stage1_skirmish/best.pt`.
  - Stage 2 (Full-Match Transfer, mode=1, full_match_prob=1.0):
      Immediately resumes from Stage 1's `best.pt` and trains on full 420s official RMUC 2027
      matches with pure +-1 terminal win/loss (gamma=0.996, gae_lambda=0.97) + 35% self-play.
      Saves final `<save_dir>/best.pt`.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
import time
from typing import Dict, Optional

import torch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.trainer import (
    SpatialSquadTrainer,
    SpatialTrainConfig,
    evaluate_squad,
    js_divergence,
    load_spatial_actor,
)


def main() -> None:
    p = argparse.ArgumentParser(
        description="Direction C: Two-Stage Pure +-1 Skirmish -> Full-Match Transfer (v10)"
    )
    p.add_argument("--resume", type=str, default=str(ROOT / "checkpoints" / "v10_3_bc_warmstart" / "best.pt"),
                   help="Clean BC warm-start checkpoint for Stage 1")
    p.add_argument("--total-steps", type=int, default=None,
                   help="Optional combined budget (splits 40%% Stage 1 / 60%% Stage 2 unless stage steps set)")
    p.add_argument("--skirmish-steps", type=int, default=None,
                   help="Stage 1 pure +-1 skirmish steps (default 240000)")
    p.add_argument("--match-steps", type=int, default=None,
                   help="Stage 2 pure +-1 full-match steps (default 360000)")
    p.add_argument("--num-envs", type=int, default=64)
    p.add_argument("--rollout-steps", type=int, default=64)
    # Stage 1 (Skirmish) hyperparameters
    p.add_argument("--stage1-gamma", type=float, default=0.985)
    p.add_argument("--stage1-gae-lambda", type=float, default=0.95)
    p.add_argument("--stage1-lr-start", type=float, default=3.0e-4)
    p.add_argument("--stage1-lr-end", type=float, default=1.0e-4)
    p.add_argument("--stage1-ent-start", type=float, default=0.006)
    p.add_argument("--stage1-ent-end", type=float, default=0.002)
    p.add_argument("--stage1-sp-prob", type=float, default=0.40)
    p.add_argument("--stage1-sp-start", type=int, default=60_000)
    p.add_argument("--stage1-zero-sum", action="store_true",
                   help="Use pure zero-sum combat trade reward (kills/deaths/dmg/win, ZERO route shaping) in Stage 1 only for fast zero-BC bootstrap; Stage 2 stays 100%% pure +-1!")
    # Stage 2 (Full 420s Official Match) hyperparameters
    p.add_argument("--stage2-gamma", type=float, default=0.996)
    p.add_argument("--stage2-gae-lambda", type=float, default=0.97)
    p.add_argument("--stage2-lr-start", type=float, default=2.5e-4)
    p.add_argument("--stage2-lr-end", type=float, default=5.0e-5)
    p.add_argument("--stage2-ent-start", type=float, default=0.005)
    p.add_argument("--stage2-ent-end", type=float, default=0.0012)
    p.add_argument("--stage2-sp-prob", type=float, default=0.45)
    p.add_argument("--stage2-sp-start", type=int, default=80_000)
    # Evaluation & output
    p.add_argument("--eval-every", type=int, default=10)
    p.add_argument("--eval-episodes", type=int, default=24)
    p.add_argument("--eval-ref-policy", type=str, default=None,
                   help="Optional frozen Main policy for a final head-to-head comparison after Stage 2")
    p.add_argument("--seed", type=int, default=5001)
    p.add_argument("--device", type=str, default="cuda")
    p.add_argument("--save-dir", type=str, default=str(ROOT / "checkpoints" / "v10_3_skirmish_transfer"))
    args = p.parse_args()

    # Resolve Stage 1 & Stage 2 step budgets cleanly (20% Skirmish / 80% Official 420s Match!)
    if args.total_steps is not None:
        s1_steps = args.skirmish_steps if args.skirmish_steps is not None else max(1, int(round(args.total_steps * 0.20)))
        s2_steps = args.match_steps if args.match_steps is not None else max(1, args.total_steps - s1_steps)
    else:
        s1_steps = args.skirmish_steps if args.skirmish_steps is not None else 120_000
        s2_steps = args.match_steps if args.match_steps is not None else 480_000

    save_root = Path(args.save_dir)
    save_root.mkdir(parents=True, exist_ok=True)
    stage1_dir = save_root / "stage1_skirmish"

    t_all = time.perf_counter()

    # =========================================================================
    # STAGE 1: 3v3 Pure FPS Pick-off Skirmish (mode=0, 100% pure +-1 win/loss)
    # =========================================================================
    s1_sp_start = min(args.stage1_sp_start, max(1, s1_steps // 4))
    s1_sp_interval = max(1, min(50_000, max(1, s1_steps // 4)))

    print(
        f"\n================ [Direction C | STAGE 1: Pure +-1 3v3 Skirmish] ================\n"
        f"  steps={s1_steps:,} | mode=0 (full_match_prob=0.0) | pure_win=True\n"
        f"  gamma={args.stage1_gamma} | gae_lambda={args.stage1_gae_lambda} | sp_prob={args.stage1_sp_prob} (start={s1_sp_start:,})\n"
        f"  resume={args.resume}\n"
        f"  save_dir={stage1_dir}",
        flush=True,
    )

    cfg_s1 = SpatialTrainConfig(
        total_steps=s1_steps,
        num_envs=args.num_envs,
        rollout_steps=args.rollout_steps,
        gamma=args.stage1_gamma,
        gae_lambda=args.stage1_gae_lambda,
        lr_start=args.stage1_lr_start,
        lr_end=args.stage1_lr_end,
        ent_coef_start=args.stage1_ent_start,
        ent_coef_end=args.stage1_ent_end,
        full_match_prob=0.0,
        pure_win_reward=(not args.stage1_zero_sum),
        self_play_start_step=s1_sp_start,
        self_play_prob=args.stage1_sp_prob,
        self_play_save_interval=s1_sp_interval,
        resume_ckpt=args.resume if args.resume else None,
        eval_every_updates=args.eval_every,
        eval_episodes=args.eval_episodes,
        seed=args.seed,
        device=args.device,
        save_dir=str(stage1_dir),
    )
    trainer_s1 = SpatialSquadTrainer(cfg_s1)
    best_s1 = trainer_s1.train()

    s1_best_pt = stage1_dir / "best.pt"
    if not s1_best_pt.exists():
        raise RuntimeError(f"Stage 1 did not produce expected checkpoint: {s1_best_pt}")
    print(f"\n[Direction C | STAGE 1 DONE] Saved {s1_best_pt} | best_eval={best_s1}", flush=True)

    # =========================================================================
    # STAGE 2: Full 420s Official RMUC 2027 Match Transfer (mode=1, pure +-1)
    # =========================================================================
    s2_sp_start = min(args.stage2_sp_start, max(1, s2_steps // 3))
    s2_sp_interval = max(1, min(80_000, max(1, s2_steps // 4)))

    print(
        f"\n================ [Direction C | STAGE 2: Pure +-1 Full 420s Match] ================\n"
        f"  steps={s2_steps:,} | mode=1 (full_match_prob=1.0) | pure_win=True\n"
        f"  gamma={args.stage2_gamma} | gae_lambda={args.stage2_gae_lambda} | sp_prob={args.stage2_sp_prob} (start={s2_sp_start:,})\n"
        f"  resume={s1_best_pt}\n"
        f"  save_dir={save_root}",
        flush=True,
    )

    cfg_s2 = SpatialTrainConfig(
        total_steps=s2_steps,
        num_envs=args.num_envs,
        rollout_steps=args.rollout_steps,
        gamma=args.stage2_gamma,
        gae_lambda=args.stage2_gae_lambda,
        lr_start=args.stage2_lr_start,
        lr_end=args.stage2_lr_end,
        ent_coef_start=args.stage2_ent_start,
        ent_coef_end=args.stage2_ent_end,
        full_match_prob=1.0,
        pure_win_reward=True,
        self_play_start_step=s2_sp_start,
        self_play_prob=args.stage2_sp_prob,
        self_play_save_interval=s2_sp_interval,
        resume_ckpt=str(s1_best_pt),
        reset_econ_head=True,
        eval_every_updates=args.eval_every,
        eval_episodes=args.eval_episodes,
        seed=args.seed + 100,
        device=args.device,
        save_dir=str(save_root),
    )
    trainer_s2 = SpatialSquadTrainer(cfg_s2)
    best_s2 = trainer_s2.train()

    final_best_pt = save_root / "best.pt"
    if not final_best_pt.exists():
        raise RuntimeError(f"Stage 2 did not produce expected checkpoint: {final_best_pt}")

    # Optional final head-to-head benchmark vs frozen Ref Main
    vs_ref_eval: Optional[Dict[str, object]] = None
    if args.eval_ref_policy:
        dev = torch.device(args.device if (args.device != "cuda" or torch.cuda.is_available()) else "cpu")
        final_m, final_v = load_spatial_actor(final_best_pt, dev)
        ref_m, ref_v = load_spatial_actor(args.eval_ref_policy, dev)
        ev_h2h = evaluate_squad(
            final_m, dev, mode=1, num_episodes=args.eval_episodes,
            opponent_models=[ref_m], seed=args.seed + 999, temperature=0.40,
        )
        jsd_ref = js_divergence(final_v, ref_v) if (final_v is not None and ref_v is not None) else 0.0
        vs_ref_eval = {k: v for k, v in ev_h2h.items() if k != "mean_visit"}
        vs_ref_eval["jsd_vs_ref"] = jsd_ref
        print(
            f"\n  >>> H2H vs {args.eval_ref_policy}: win={ev_h2h['winrate']*100:5.1f}% "
            f"| K/D={ev_h2h['kills_r']:.2f}/{ev_h2h['kills_b']:.2f} "
            f"| ctrl_d={ev_h2h['ctrl_diff']:+6.1f} | jsd_vs_ref={jsd_ref:.3f}",
            flush=True,
        )

    elapsed_s = time.perf_counter() - t_all
    summary = {
        "stage1_ckpt": str(s1_best_pt),
        "final_ckpt": str(final_best_pt),
        "skirmish_steps": s1_steps,
        "match_steps": s2_steps,
        "elapsed_s": round(elapsed_s, 1),
        "stage1_best_eval": best_s1,
        "stage2_best_eval": best_s2,
        "vs_ref_eval": vs_ref_eval,
    }
    with open(save_root / "transfer_summary.json", "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2)

    print(
        f"\n[DONE Direction C] Elapsed={elapsed_s:.1f}s | Stage1={s1_best_pt} | Final={final_best_pt}\n"
        f"  Stage1 best: {best_s1}\n"
        f"  Stage2 best: {best_s2}",
        flush=True,
    )


if __name__ == "__main__":
    main()
