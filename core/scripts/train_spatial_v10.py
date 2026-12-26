#!/usr/bin/env python3
"""CLI entrypoint for v10 3v3 Spatial Squad CTDE MAPPO & PSRO Exploiter League training."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import sys

os.environ.setdefault("KMP_DUPLICATE_LIB_OK", "TRUE")

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.trainer import SpatialSquadTrainer, SpatialTrainConfig


def main() -> None:
    p = argparse.ArgumentParser(description="Train v10 3v3 Spatial RMUC 2027 Squad / League Exploiter")
    p.add_argument("--total-steps", type=int, default=2_500_000)
    p.add_argument("--num-envs", type=int, default=64)
    p.add_argument("--rollout-steps", type=int, default=48)
    p.add_argument("--full-match-prob", type=float, default=0.0)
    p.add_argument("--pure-win", action="store_true", help="100% pure official terminal +-1 win/loss, ZERO manual dense reward!")
    p.add_argument("--gamma", type=float, default=None)
    p.add_argument("--gae-lambda", type=float, default=None)
    p.add_argument("--lr-start", type=float, default=4.0e-4)
    p.add_argument("--lr-end", type=float, default=4.0e-5)
    p.add_argument("--ent-start", type=float, default=0.025)
    p.add_argument("--ent-end", type=float, default=0.004)
    p.add_argument("--self-play-start", type=int, default=450_000)
    p.add_argument("--self-play-prob", type=float, default=0.45)
    p.add_argument("--fixed-opponents", type=str, default="")
    p.add_argument("--fixed-opponent-prob", type=float, default=0.0)
    p.add_argument("--novelty-refs", type=str, default="")
    p.add_argument("--novelty-coef", type=float, default=0.0)
    p.add_argument("--tactical-style", type=str, default="balanced", choices=["balanced", "blitz", "fortress"])
    p.add_argument("--num-experts", type=int, default=1)
    p.add_argument("--per-expert-bias", action="store_true")
    p.add_argument("--router-mi-coef", type=float, default=0.015)
    p.add_argument("--expert-div-coef", type=float, default=0.0)
    p.add_argument("--router-tv-coef", type=float, default=0.0)
    p.add_argument("--expert-lr-mult", type=float, default=1.0)
    p.add_argument("--stance-lr-mult", type=float, default=1.0)
    p.add_argument("--pfsp-beta", type=float, default=1.5)
    p.add_argument("--endgame-curriculum", type=float, default=0.0)
    p.add_argument("--mixed-human-ally-prob", type=float, default=0.0, help="Fraction of envs where Red Infantry use diverse scripted human-like teammates (Sentry RL adapts!)")
    p.add_argument("--train-experts", type=str, default="")
    p.add_argument("--resume", type=str, default=None)
    p.add_argument("--reset-stance-head", action="store_true")
    p.add_argument("--reset-policy-heads", action="store_true")
    p.add_argument("--eval-every", type=int, default=25)
    p.add_argument("--eval-episodes", type=int, default=48)
    p.add_argument("--seed", type=int, default=2027)
    p.add_argument("--device", type=str, default="cuda")
    p.add_argument("--save-dir", type=str, default=str(ROOT / "checkpoints" / "v10_0_skirmish"))
    args = p.parse_args()

    fix_opps = [s.strip() for s in args.fixed_opponents.split(",") if s.strip()]
    nov_refs = [s.strip() for s in args.novelty_refs.split(",") if s.strip()]

    cfg = SpatialTrainConfig(
        total_steps=args.total_steps,
        num_envs=args.num_envs,
        rollout_steps=args.rollout_steps,
        full_match_prob=args.full_match_prob,
        pure_win_reward=args.pure_win,
        gamma=(args.gamma if args.gamma is not None else (0.996 if args.pure_win else 0.985)),
        gae_lambda=(args.gae_lambda if args.gae_lambda is not None else (0.97 if args.pure_win else 0.95)),
        lr_start=args.lr_start,
        lr_end=args.lr_end,
        ent_coef_start=args.ent_start,
        ent_coef_end=args.ent_end,
        self_play_start_step=args.self_play_start,
        self_play_prob=args.self_play_prob,
        fixed_opponents=fix_opps,
        fixed_opponent_prob=args.fixed_opponent_prob,
        novelty_refs=nov_refs,
        novelty_coef=args.novelty_coef,
        tactical_style=args.tactical_style,
        num_experts=args.num_experts,
        per_expert_bias=args.per_expert_bias,
        router_mi_coef=args.router_mi_coef,
        expert_div_coef=args.expert_div_coef,
        router_tv_coef=args.router_tv_coef,
        expert_lr_mult=args.expert_lr_mult,
        stance_lr_mult=args.stance_lr_mult,
        pfsp_beta=args.pfsp_beta,
        endgame_curriculum_prob=args.endgame_curriculum,
        mixed_human_ally_prob=args.mixed_human_ally_prob,
        train_experts=args.train_experts,
        resume_ckpt=args.resume,
        reset_stance_head=args.reset_stance_head,
        reset_policy_heads=args.reset_policy_heads,
        eval_every_updates=args.eval_every,
        eval_episodes=args.eval_episodes,
        seed=args.seed,
        device=args.device,
        save_dir=args.save_dir,
    )
    trainer = SpatialSquadTrainer(cfg)
    best = trainer.train()
    print(f"\n[DONE] Best eval for {cfg.save_dir}: {best}", flush=True)


if __name__ == "__main__":
    main()
