#!/usr/bin/env python3
"""Train 2-Infantry Cooperative MAPPO Policy with Frozen v8.0 Sentry on Godot-Calibrated RMUC 2027 Map."""

from __future__ import annotations

import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.rl.infantry_ppo import InfantryMAPPOConfig, InfantryMAPPOTrainer


def main() -> None:
    p = argparse.ArgumentParser(description="Train Cooperative 2-Infantry MAPPO with Frozen v8.0 Sentry")
    p.add_argument("--total-steps", type=int, default=2_000_000)
    p.add_argument("--num-envs", type=int, default=12)
    p.add_argument("--eval-episodes", type=int, default=20)
    p.add_argument("--device", type=str, default="auto")
    p.add_argument("--seed", type=int, default=2027)
    p.add_argument(
        "--frozen-sentry",
        type=str,
        default=str(ROOT / "pretrained" / "v8_0_rmuc2027_pointer_heat" / "best.pt"),
    )
    p.add_argument("--resume", type=str, default=None)
    p.add_argument("--lr-start", type=float, default=None)
    p.add_argument("--ent-start", type=float, default=None)
    p.add_argument("--ent-end", type=float, default=None)
    p.add_argument("--self-play-start", type=int, default=None)
    p.add_argument(
        "--save-dir",
        type=str,
        default=str(ROOT / "checkpoints" / "v8_1_infantry_coop"),
    )
    args = p.parse_args()

    cfg_kwargs = dict(
        total_steps=args.total_steps,
        num_envs=args.num_envs,
        eval_episodes=args.eval_episodes,
        device=args.device,
        seed=args.seed,
        resume_ckpt=args.resume,
        frozen_sentry_ckpt=args.frozen_sentry,
        save_dir=args.save_dir,
    )
    if args.lr_start is not None:
        cfg_kwargs["lr_start"] = args.lr_start
    if args.ent_start is not None:
        cfg_kwargs["ent_coef_start"] = args.ent_start
    if args.ent_end is not None:
        cfg_kwargs["ent_coef_end"] = args.ent_end
    if args.self_play_start is not None:
        cfg_kwargs["self_play_start_step"] = args.self_play_start
    cfg = InfantryMAPPOConfig(**cfg_kwargs)
    print(f"=== Starting RMUC 2027 Frozen-Sentry 2-Infantry Cooperative MAPPO (v8.1) ===", flush=True)
    print(
        f"FrozenSentry={Path(cfg.frozen_sentry_ckpt).name} | Device={cfg.device} | Envs={cfg.num_envs} (x2 inf) | TotalSteps={cfg.total_steps:,}",
        flush=True,
    )
    trainer = InfantryMAPPOTrainer(cfg, configs_dir=ROOT / "configs")
    final_eval = trainer.train()
    print(f"\nTraining complete. Final Eval: {final_eval}", flush=True)
    print(f"Checkpoints saved under: {cfg.save_dir}", flush=True)


if __name__ == "__main__":
    main()
