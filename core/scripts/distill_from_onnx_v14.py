#!/usr/bin/env python3
"""Distill pre-exported v14.3 ONNX league policies back into trainable PyTorch `.pt` checkpoints.

Supports:
  1. Multi-expert PredatorMoE-6 warm-start distillation from 6 ONNX teachers
     (default: v14_3_predator_league's 6 styles -> num_experts=6, per_expert_bias=True),
     including simultaneous router warm-start toward Teacher 0 (GM) + Critic value pre-warming.
  2. Single-teacher ONNX -> PyTorch `.pt` clone (num_experts=1) for ultra-fast GPU-batched
     fixed opponents during PSRO / Exploiter PPO fine-tuning (e.g. Bastion_v14, GM_v14_3).
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
import sys
import time
from pathlib import Path
from typing import List, Tuple

os.environ.setdefault("KMP_DUPLICATE_LIB_OK", "TRUE")

import numpy as np
import onnxruntime as ort
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / "src") not in sys.path:
    sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.env import CRITIC_VEC, H, N_CELLS, OBS_CH, OBS_VEC, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.network import SpatialSquadActorCritic
from sentry_sim.spatial_v10.sector_map import build_sector_tables

_SEC_GATHER = build_sector_tables()["gather"] > 0.5  # [98, 420]


def _masked_kl(student_logits: torch.Tensor, teacher_logits: torch.Tensor, valid_mask: torch.Tensor) -> torch.Tensor:
    m = valid_mask > 0.5
    has_any = m.any(dim=-1)
    if not bool(has_any.any()):
        return torch.tensor(0.0, device=student_logits.device)
    s = torch.where(m, student_logits.float(), torch.tensor(-1e9, device=student_logits.device))
    t = torch.where(m, teacher_logits.float(), torch.tensor(-1e9, device=student_logits.device))
    log_ps = F.log_softmax(s, dim=-1)
    pt = F.softmax(t, dim=-1)
    log_pt = F.log_softmax(t, dim=-1)
    kl = (pt * (log_pt - log_ps)).sum(dim=-1)
    return kl[has_any].mean()


class OnnxTeacher:
    """Thread-safe multi-session ONNX teacher wrapper for fast batched squad rollouts."""

    def __init__(self, onnx_path: Path, num_workers: int = 8) -> None:
        self.path = Path(onnx_path)
        self.sessions: List[ort.InferenceSession] = []
        for _ in range(max(1, num_workers)):
            opts = ort.SessionOptions()
            opts.intra_op_num_threads = 1
            opts.inter_op_num_threads = 1
            opts.log_severity_level = 3
            self.sessions.append(
                ort.InferenceSession(str(self.path), sess_options=opts, providers=["CPUExecutionProvider"])
            )

    def _run_one(self, args_tuple):
        wi, sp_1, vc_1, cm_1, sm_1, em_1, h_1 = args_tuple
        sess = self.sessions[wi % len(self.sessions)]
        return sess.run(
            None,
            {
                "spatial": sp_1,
                "vec": vc_1,
                "cell_mask": cm_1,
                "stance_mask": sm_1,
                "econ_mask": em_1,
                "h_in": h_1,
            },
        )

    def act_and_logits(
        self,
        pool: ThreadPoolExecutor,
        sp: np.ndarray,       # [K, 3, 24, 28, 15] (mutated in-place on ch6)
        vc: np.ndarray,       # [K, 3, 108]
        cm: np.ndarray,       # [K, 3, 420]
        sm: np.ndarray,       # [K, 3, 6]
        em: np.ndarray,       # [K, 3, 3]
        h_in: np.ndarray,     # [K, 3, 64]
        rng: np.random.Generator,
        temp: float = 0.45,
    ) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        K = sp.shape[0]
        acts = np.zeros((K, 3, 4), dtype=np.int32)
        h_out = np.zeros_like(h_in)
        sec_out = np.zeros((K, 3, 98), dtype=np.float32)
        fine_out = np.zeros((K, 3, N_CELLS), dtype=np.float32)
        st_out = np.zeros((K, 3, 6), dtype=np.float32)
        in_out = np.zeros((K, 3, 3), dtype=np.float32)
        ec_out = np.zeros((K, 3, 3), dtype=np.float32)

        sp[:, 1, 6, :, :] = 0.0
        sp[:, 2, 6, :, :] = 0.0

        for slot in range(3):
            tasks = [
                (e, sp[e : e + 1, slot], vc[e : e + 1, slot], cm[e : e + 1, slot], sm[e : e + 1, slot], em[e : e + 1, slot], h_in[e : e + 1, slot])
                for e in range(K)
            ]
            results = list(pool.map(self._run_one, tasks))
            for e, (sec_l, fine_l, st_l, int_l, eco_l, ho) in enumerate(results):
                sec_out[e, slot] = sec_l[0]
                fine_out[e, slot] = fine_l[0]
                st_out[e, slot] = st_l[0]
                in_out[e, slot] = int_l[0]
                ec_out[e, slot] = eco_l[0]
                h_out[e, slot] = ho[0]

                if temp <= 1e-4:
                    sec_i = int(np.argmax(sec_l[0]))
                else:
                    l = sec_l[0] / temp
                    l -= l.max()
                    p = np.exp(l)
                    p /= p.sum()
                    sec_i = int(rng.choice(len(p), p=p))
                legal = _SEC_GATHER[sec_i] & (cm[e, slot] > 0.5)
                if not legal.any():
                    legal = cm[e, slot] > 0.5
                fl = np.where(legal, fine_l[0], -1e9)
                if temp <= 1e-4:
                    fine_c = int(np.argmax(fl))
                else:
                    l = fl / temp
                    l -= l.max()
                    p = np.exp(l)
                    p /= p.sum()
                    fine_c = int(rng.choice(len(p), p=p))
                st_i = int(np.argmax(st_l[0]))
                int_i = int(np.argmax(int_l[0]))
                eco_i = int(np.argmax(eco_l[0]))
                acts[e, slot] = (fine_c, st_i, int_i, eco_i)

                if slot < 2 and vc[e, slot, 3] > 0.5:
                    x0, y0 = fine_c // H, fine_c % H
                    for dst in range(slot + 1, 3):
                        sp[e, dst, 6, max(0, x0 - 2) : min(W, x0 + 3), max(0, y0 - 2) : min(H, y0 + 3)] += 0.25
                        sp[e, dst, 6, max(0, x0 - 1) : min(W, x0 + 2), max(0, y0 - 1) : min(H, y0 + 2)] += 0.35
                        sp[e, dst, 6, x0, y0] += 0.40

        return acts, sec_out, fine_out, st_out, in_out, ec_out, h_out


def main() -> None:
    ap = argparse.ArgumentParser(description="Distill ONNX league models into trainable PyTorch .pt checkpoints")
    ap.add_argument("--teachers", type=str, required=True, help="Comma-separated ONNX file paths")
    ap.add_argument("--updates", type=int, default=45)
    ap.add_argument("--num-envs", type=int, default=48)
    ap.add_argument("--rollout-steps", type=int, default=32)
    ap.add_argument("--lr", type=float, default=9.0e-4)
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--seed", type=int, default=14400)
    ap.add_argument("--device", type=str, default="cuda")
    ap.add_argument("--per-expert-bias", action="store_true")
    ap.add_argument("--save-dir", type=str, required=True)
    args = ap.parse_args()

    device = torch.device(args.device if (args.device != "cuda" or torch.cuda.is_available()) else "cpu")
    torch.manual_seed(args.seed)
    rng = np.random.default_rng(args.seed)

    teacher_paths = [Path(s.strip()) for s in args.teachers.split(",") if s.strip()]
    K = len(teacher_paths)
    assert K >= 1
    teachers = [OnnxTeacher(p, num_workers=args.workers) for p in teacher_paths]

    student = SpatialSquadActorCritic(
        obs_ch=OBS_CH,
        obs_vec=OBS_VEC,
        critic_vec=CRITIC_VEC,
        num_experts=K,
        use_stance_ctx=True,
        per_expert_bias=(args.per_expert_bias and K > 1),
    ).to(device)

    print(
        f"[ONNX->PT Distill] K={K} | per_expert_bias={student.per_expert_bias} "
        f"| Params={sum(p.numel() for p in student.parameters()):,} | Device={device}",
        flush=True,
    )

    optimizer = torch.optim.Adam(student.parameters(), lr=args.lr, eps=1e-5)
    env = SpatialVecEnvV10(num_envs=args.num_envs, seed=args.seed)
    env.set_pos_stance_ctrl(True)
    env.set_curriculum(0.20, -1)

    E = args.num_envs
    T = args.rollout_steps
    gdim = int(student.gru_dim)
    modes = np.ones(E, dtype=np.int32)
    bstyles = rng.integers(0, 4, size=E, dtype=np.int32)
    env.reset(modes, bstyles)

    env_expert = np.arange(E, dtype=np.int32) % K
    t_h = np.zeros((E, 3, gdim), dtype=np.float32)
    s_h = np.zeros((E, 3, gdim), dtype=np.float32)
    opp_h = np.zeros((E, 3, gdim), dtype=np.float32)

    save_dir = Path(args.save_dir)
    save_dir.mkdir(parents=True, exist_ok=True)
    t0 = time.perf_counter()

    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for upd in range(1, args.updates + 1):
            frac = 1.0 - (upd - 1) / max(1, args.updates)
            for pg in optimizer.param_groups:
                pg["lr"] = max(1.5e-4, args.lr * frac)

            sp_list, vc_list, cv_list, cm_list, sm_list, em_list, sh_list, ex_list = [], [], [], [], [], [], [], []
            t_sec_list, t_fine_list, t_st_list, t_in_list, t_ec_list = [], [], [], [], []
            rew_buf = np.zeros((T, E, 3), dtype=np.float32)
            done_buf = np.zeros((T, E), dtype=np.float32)

            student.eval()
            for step_i in range(T):
                sp, vc, cv, cm, sm, em = env.get_red_obs()
                bsp, bvc, bcm, bsm, bem = env.get_blue_obs()

                red_acts = np.zeros((E, 3, 4), dtype=np.int32)
                blue_acts = np.zeros((E, 3, 4), dtype=np.int32)
                use_blue_rl = (np.arange(E) % 2 == 0).astype(np.int32)

                t_sec_step = np.zeros((E, 3, 98), dtype=np.float32)
                t_fine_step = np.zeros((E, 3, N_CELLS), dtype=np.float32)
                t_st_step = np.zeros((E, 3, 6), dtype=np.float32)
                t_in_step = np.zeros((E, 3, 3), dtype=np.float32)
                t_ec_step = np.zeros((E, 3, 3), dtype=np.float32)

                for ek in range(K):
                    e_ids = np.flatnonzero(env_expert == ek)
                    if len(e_ids) == 0:
                        continue
                    sp_sub = sp[e_ids].copy()
                    ra_k, sl_k, fl_k, st_k, in_k, ec_k, th_new = teachers[ek].act_and_logits(
                        pool, sp_sub, vc[e_ids], cm[e_ids], sm[e_ids], em[e_ids], t_h[e_ids], rng, temp=0.45
                    )
                    sp[e_ids] = sp_sub  # Keep sequential 0x0301 ch6 teammate targets!
                    red_acts[e_ids] = ra_k
                    t_sec_step[e_ids] = sl_k
                    t_fine_step[e_ids] = fl_k
                    t_st_step[e_ids] = st_k
                    t_in_step[e_ids] = in_k
                    t_ec_step[e_ids] = ec_k
                    t_h[e_ids] = th_new

                with torch.no_grad():
                    sh_prev = s_h.copy()
                    _, _, _, _, _, _, sh_new_t = student.forward_actor(
                        torch.from_numpy(sp.reshape(E * 3, OBS_CH, W, H)).to(device),
                        torch.from_numpy(vc.reshape(E * 3, OBS_VEC)).to(device),
                        torch.from_numpy(cm.reshape(E * 3, N_CELLS)).to(device),
                        torch.from_numpy(sm.reshape(E * 3, 6)).to(device),
                        torch.from_numpy(em.reshape(E * 3, 3)).to(device),
                        h_in=torch.from_numpy(s_h.reshape(E * 3, gdim)).to(device),
                    )
                    s_h = sh_new_t.cpu().numpy().reshape(E, 3, gdim)

                for ek in range(K):
                    b_ids = np.flatnonzero((use_blue_rl == 1) & (((env_expert + 1) % K) == ek))
                    if len(b_ids) == 0:
                        continue
                    ba_k, _, _, _, _, _, oh_new = teachers[ek].act_and_logits(
                        pool, bsp[b_ids].copy(), bvc[b_ids], bcm[b_ids], bsm[b_ids], bem[b_ids], opp_h[b_ids], rng, temp=0.55
                    )
                    blue_acts[b_ids] = ba_k
                    opp_h[b_ids] = oh_new

                sp_list.append(sp.reshape(E * 3, OBS_CH, W, H).copy())
                vc_list.append(vc.reshape(E * 3, OBS_VEC).copy())
                cv_list.append(np.repeat(cv, 3, axis=0).copy())
                cm_list.append(cm.reshape(E * 3, N_CELLS).copy())
                sm_list.append(sm.reshape(E * 3, 6).copy())
                em_list.append(em.reshape(E * 3, 3).copy())
                sh_list.append(sh_prev.reshape(E * 3, gdim).copy())
                ex_list.append(np.repeat(env_expert, 3).copy())
                t_sec_list.append(t_sec_step.reshape(E * 3, 98))
                t_fine_list.append(t_fine_step.reshape(E * 3, N_CELLS))
                t_st_list.append(t_st_step.reshape(E * 3, 6))
                t_in_list.append(t_in_step.reshape(E * 3, 3))
                t_ec_list.append(t_ec_step.reshape(E * 3, 3))

                next_bstyles = rng.integers(0, 4, size=E, dtype=np.int32)
                rews, dones, _, _ = env.step(red_acts, blue_acts, use_blue_rl, modes, next_bstyles)
                rew_buf[step_i] = rews
                done_buf[step_i] = dones.astype(np.float32)
                for e in np.flatnonzero(dones):
                    t_h[e] = 0.0
                    s_h[e] = 0.0
                    opp_h[e] = 0.0

            # Compute bootstrapped returns to pre-warm Critic alongside Actor distillation
            with torch.no_grad():
                sp_n, vc_n, cv_n, cm_n, sm_n, em_n = env.get_red_obs()
                _, _, _, _, _, cctx_n, _ = student.forward_actor(
                    torch.from_numpy(sp_n.reshape(E * 3, OBS_CH, W, H)).to(device),
                    torch.from_numpy(vc_n.reshape(E * 3, OBS_VEC)).to(device),
                    torch.from_numpy(cm_n.reshape(E * 3, N_CELLS)).to(device),
                    torch.from_numpy(sm_n.reshape(E * 3, 6)).to(device),
                    torch.from_numpy(em_n.reshape(E * 3, 3)).to(device),
                    h_in=torch.from_numpy(s_h.reshape(E * 3, gdim)).to(device),
                )
                next_v = student.forward_value(
                    torch.from_numpy(np.repeat(cv_n, 3, axis=0)).to(device),
                    cctx_n,
                ).cpu().numpy().reshape(E, 3)

            ret_buf = np.zeros_like(rew_buf)
            g = np.zeros((E, 3), dtype=np.float32)
            for step_i in reversed(range(T)):
                nonterm = (1.0 - done_buf[step_i])[:, None]
                boot = next_v if step_i == T - 1 else ret_buf[step_i + 1]
                ret_buf[step_i] = rew_buf[step_i] + 0.985 * nonterm * boot

            b_sp = np.concatenate(sp_list, axis=0)
            b_vc = np.concatenate(vc_list, axis=0)
            b_cv = np.concatenate(cv_list, axis=0)
            b_cm = np.concatenate(cm_list, axis=0)
            b_sm = np.concatenate(sm_list, axis=0)
            b_em = np.concatenate(em_list, axis=0)
            b_sh = np.concatenate(sh_list, axis=0)
            b_ex = np.concatenate(ex_list, axis=0)
            b_ret = ret_buf.reshape(T * E * 3)
            b_ts = np.concatenate(t_sec_list, axis=0)
            b_tf = np.concatenate(t_fine_list, axis=0)
            b_tst = np.concatenate(t_st_list, axis=0)
            b_tin = np.concatenate(t_in_list, axis=0)
            b_tec = np.concatenate(t_ec_list, axis=0)

            student.train()
            sec_kls, fine_kls, head_kls, v_losses = [], [], [], []
            for _ in range(2):
                for ek in range(K):
                    idx_ek = np.flatnonzero(b_ex == ek)
                    rng.shuffle(idx_ek)
                    for s0 in range(0, len(idx_ek), 512):
                        mb = idx_ek[s0 : s0 + 512]
                        if len(mb) < 32:
                            continue
                        sp_t = torch.from_numpy(b_sp[mb]).to(device, non_blocking=True)
                        vc_t = torch.from_numpy(b_vc[mb]).to(device, non_blocking=True)
                        cv_t = torch.from_numpy(b_cv[mb]).to(device, non_blocking=True)
                        cm_t = torch.from_numpy(b_cm[mb]).to(device, non_blocking=True)
                        sm_t = torch.from_numpy(b_sm[mb]).to(device, non_blocking=True)
                        em_t = torch.from_numpy(b_em[mb]).to(device, non_blocking=True)
                        sh_t = torch.from_numpy(b_sh[mb]).to(device, non_blocking=True)
                        ret_t = torch.from_numpy(b_ret[mb]).to(device, non_blocking=True)
                        ts_t = torch.from_numpy(b_ts[mb]).to(device, non_blocking=True)
                        tf_t = torch.from_numpy(b_tf[mb]).to(device, non_blocking=True)
                        tst_t = torch.from_numpy(b_tst[mb]).to(device, non_blocking=True)
                        tin_t = torch.from_numpy(b_tin[mb]).to(device, non_blocking=True)
                        tec_t = torch.from_numpy(b_tec[mb]).to(device, non_blocking=True)

                        sec_mask = (torch.matmul((cm_t > 0.5).float(), student.sec_gather.float().t()) > 0.5).float()
                        with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                            s_sec, s_fine, s_st, s_in, s_ec, cctx, _ = student.forward_actor(
                                sp_t, vc_t, cm_t, sm_t, em_t, h_in=sh_t, forced_expert=ek if K > 1 else None
                            )
                            v_pred = student.forward_value(cv_t, cctx)
                            l_sec = _masked_kl(s_sec, ts_t, sec_mask)
                            l_fine = _masked_kl(s_fine, tf_t, cm_t)
                            l_st = _masked_kl(s_st, tst_t, sm_t)
                            l_in = _masked_kl(s_in, tin_t, torch.ones_like(s_in))
                            l_ec = _masked_kl(s_ec, tec_t, em_t)
                            l_val = F.smooth_l1_loss(v_pred.float(), ret_t.float())
                            loss = l_sec + 0.55 * l_fine + 0.35 * l_st + 0.25 * l_in + 0.35 * l_ec + 0.15 * l_val

                        optimizer.zero_grad(set_to_none=True)
                        loss.backward()
                        torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
                        optimizer.step()
                        sec_kls.append(float(l_sec.item()))
                        fine_kls.append(float(l_fine.item()))
                        head_kls.append(float((l_st + l_in + l_ec).item()))
                        v_losses.append(float(l_val.item()))

            if upd == 1 or upd % 5 == 0 or upd == args.updates:
                dt_s = time.perf_counter() - t0
                print(
                    f"[Distill {upd:2d}/{args.updates}] t={dt_s:5.1f}s | kl_sec={np.mean(sec_kls):.4f} "
                    f"| kl_fine={np.mean(fine_kls):.4f} | kl_heads={np.mean(head_kls):.4f} | v_loss={np.mean(v_losses):.3f}",
                    flush=True,
                )

    out_p = save_dir / "best.pt"
    torch.save(
        {
            "arch": student.arch,
            "model_state_dict": student.state_dict(),
            "teachers": [str(p) for p in teacher_paths],
        },
        out_p,
    )
    env.close()
    print(f"[DONE] Saved ONNX-distilled PyTorch checkpoint -> {out_p}", flush=True)


if __name__ == "__main__":
    main()
