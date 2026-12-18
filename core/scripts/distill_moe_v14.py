"""Multi-Teacher Specialization Warm-Start for PredatorMoE-6 (v14.0).

Distills K distinct emergent playstyle teachers into Experts 0..K-1 of a single
SpatialSquadActorCritic(obs_ch=24, obs_vec=108, critic_vec=120, num_experts=K,
per_expert_bias=True, use_stance_ctx=True), and verifies post-distill expert JSD.
"""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path
from typing import List

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT / "src") not in sys.path:
    sys.path.insert(0, str(ROOT / "src"))

from sentry_sim.spatial_v10.env import CRITIC_VEC, H, N_CELLS, OBS_CH, OBS_VEC, SpatialVecEnvV10, W
from sentry_sim.spatial_v10.network import SpatialSquadActorCritic
from sentry_sim.spatial_v10.trainer import _act_squad_sequential, load_spatial_actor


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


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--teachers", type=str, required=True)
    ap.add_argument("--updates", type=int, default=55)
    ap.add_argument("--num-envs", type=int, default=60)
    ap.add_argument("--rollout-steps", type=int, default=32)
    ap.add_argument("--lr", type=float, default=6.0e-4)
    ap.add_argument("--seed", type=int, default=14200)
    ap.add_argument("--device", type=str, default="cuda")
    ap.add_argument("--per-expert-bias", action="store_true")
    ap.add_argument("--save-dir", type=str, default="checkpoints/v14_moe6_init")
    args = ap.parse_args()

    device = torch.device(args.device if (args.device != "cuda" or torch.cuda.is_available()) else "cpu")
    torch.manual_seed(args.seed)
    rng = np.random.default_rng(args.seed)

    teacher_paths = [s.strip() for s in args.teachers.split(",") if s.strip()]
    K = len(teacher_paths)
    assert K >= 2, "Need at least 2 teacher checkpoints for PredatorMoE distillation"

    teachers: List[SpatialSquadActorCritic] = []
    for p in teacher_paths:
        tm, _ = load_spatial_actor(p, device)
        tm.eval()
        teachers.append(tm)

    student = SpatialSquadActorCritic(
        obs_ch=OBS_CH,
        obs_vec=OBS_VEC,
        critic_vec=CRITIC_VEC,
        num_experts=K,
        use_stance_ctx=True,
        per_expert_bias=args.per_expert_bias,
    ).to(device)

    ck0 = torch.load(teacher_paths[0], map_location=device, weights_only=False)
    sd0 = ck0["model_state_dict"]
    cur_sd = student.state_dict()
    patched = {}
    for k_name, v in sd0.items():
        if k_name not in cur_sd:
            continue
        if v.shape == cur_sd[k_name].shape:
            patched[k_name] = v
        elif v.ndim == 2 and v.shape[0] == cur_sd[k_name].shape[0] and v.shape[1] < cur_sd[k_name].shape[1]:
            w_new = torch.zeros_like(cur_sd[k_name])
            w_new[:, : v.shape[1]] = v
            patched[k_name] = w_new
    student.load_state_dict(patched, strict=False)
    print(
        f"[PredatorMoE-v14 Distill] K={K} experts | per_expert_bias={student.per_expert_bias} "
        f"| Params={sum(p.numel() for p in student.parameters()):,} | Seeded={len(patched)} | Device={device}",
        flush=True,
    )

    optimizer = torch.optim.Adam(student.parameters(), lr=args.lr, eps=1e-5)
    env = SpatialVecEnvV10(num_envs=args.num_envs, seed=args.seed)
    env.set_curriculum(0.25, -1)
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

    for upd in range(1, args.updates + 1):
        frac = 1.0 - (upd - 1) / max(1, args.updates)
        for pg in optimizer.param_groups:
            pg["lr"] = max(1.0e-4, args.lr * frac)

        sp_list, vc_list, cm_list, sm_list, em_list, sh_list, ex_list = [], [], [], [], [], [], []
        t_sec_list, t_fine_list, t_st_list, t_in_list, t_ec_list = [], [], [], [], []

        student.eval()
        for _ in range(T):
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

            with torch.no_grad():
                for ek in range(K):
                    e_ids = np.flatnonzero(env_expert == ek)
                    if len(e_ids) == 0:
                        continue
                    tm = teachers[ek]
                    ra_k, _, _, _, th_new = _act_squad_sequential(
                        tm, sp[e_ids], vc[e_ids], cm[e_ids], sm[e_ids], em[e_ids],
                        device, h_state=t_h[e_ids], deterministic=False, temperature=0.55,
                    )
                    red_acts[e_ids] = ra_k
                    N_k = len(e_ids) * 3
                    sl_s, fl_s, st_s, in_s, ec_s, _, _ = tm.forward_actor(
                        torch.from_numpy(sp[e_ids].reshape(N_k, OBS_CH, W, H)).to(device),
                        torch.from_numpy(vc[e_ids].reshape(N_k, OBS_VEC)).to(device),
                        torch.from_numpy(cm[e_ids].reshape(N_k, N_CELLS)).to(device),
                        torch.from_numpy(sm[e_ids].reshape(N_k, 6)).to(device),
                        torch.from_numpy(em[e_ids].reshape(N_k, 3)).to(device),
                        h_in=torch.from_numpy(t_h[e_ids].reshape(N_k, gdim)).to(device),
                    )
                    t_sec_step[e_ids] = sl_s.cpu().numpy().reshape(len(e_ids), 3, 98)
                    t_fine_step[e_ids] = fl_s.cpu().numpy().reshape(len(e_ids), 3, N_CELLS)
                    t_st_step[e_ids] = st_s.cpu().numpy().reshape(len(e_ids), 3, 6)
                    t_in_step[e_ids] = in_s.cpu().numpy().reshape(len(e_ids), 3, 3)
                    t_ec_step[e_ids] = ec_s.cpu().numpy().reshape(len(e_ids), 3, 3)
                    t_h[e_ids] = th_new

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
                    ba_k, _, _, _, oh_new = _act_squad_sequential(
                        teachers[ek], bsp[b_ids], bvc[b_ids], bcm[b_ids], bsm[b_ids], bem[b_ids],
                        device, h_state=opp_h[b_ids], deterministic=False, temperature=0.70,
                    )
                    blue_acts[b_ids] = ba_k
                    opp_h[b_ids] = oh_new

            sp_list.append(sp.reshape(E * 3, OBS_CH, W, H).copy())
            vc_list.append(vc.reshape(E * 3, OBS_VEC).copy())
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
            _, dones, _, _ = env.step(red_acts, blue_acts, use_blue_rl, modes, next_bstyles)
            for e in np.flatnonzero(dones):
                t_h[e] = 0.0
                s_h[e] = 0.0
                opp_h[e] = 0.0

        b_sp = np.concatenate(sp_list, axis=0)
        b_vc = np.concatenate(vc_list, axis=0)
        b_cm = np.concatenate(cm_list, axis=0)
        b_sm = np.concatenate(sm_list, axis=0)
        b_em = np.concatenate(em_list, axis=0)
        b_sh = np.concatenate(sh_list, axis=0)
        b_ex = np.concatenate(ex_list, axis=0)
        b_ts = np.concatenate(t_sec_list, axis=0)
        b_tf = np.concatenate(t_fine_list, axis=0)
        b_tst = np.concatenate(t_st_list, axis=0)
        b_tin = np.concatenate(t_in_list, axis=0)
        b_tec = np.concatenate(t_ec_list, axis=0)

        student.train()
        sec_kls, fine_kls, head_kls = [], [], []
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
                    cm_t = torch.from_numpy(b_cm[mb]).to(device, non_blocking=True)
                    sm_t = torch.from_numpy(b_sm[mb]).to(device, non_blocking=True)
                    em_t = torch.from_numpy(b_em[mb]).to(device, non_blocking=True)
                    sh_t = torch.from_numpy(b_sh[mb]).to(device, non_blocking=True)
                    ts_t = torch.from_numpy(b_ts[mb]).to(device, non_blocking=True)
                    tf_t = torch.from_numpy(b_tf[mb]).to(device, non_blocking=True)
                    tst_t = torch.from_numpy(b_tst[mb]).to(device, non_blocking=True)
                    tin_t = torch.from_numpy(b_tin[mb]).to(device, non_blocking=True)
                    tec_t = torch.from_numpy(b_tec[mb]).to(device, non_blocking=True)

                    sec_mask = (torch.matmul((cm_t > 0.5).float(), student.sec_gather.float().t()) > 0.5).float()
                    with torch.amp.autocast("cuda", dtype=torch.bfloat16, enabled=(device.type == "cuda")):
                        s_sec, s_fine, s_st, s_in, s_ec, _, _ = student.forward_actor(
                            sp_t, vc_t, cm_t, sm_t, em_t, h_in=sh_t, forced_expert=ek
                        )
                        l_sec = _masked_kl(s_sec, ts_t, sec_mask)
                        l_fine = _masked_kl(s_fine, tf_t, cm_t)
                        l_st = _masked_kl(s_st, tst_t, sm_t)
                        l_in = _masked_kl(s_in, tin_t, torch.ones_like(s_in))
                        l_ec = _masked_kl(s_ec, tec_t, em_t)
                        loss = l_sec + 0.50 * l_fine + 0.35 * l_st + 0.25 * l_in + 0.35 * l_ec

                    optimizer.zero_grad(set_to_none=True)
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(student.parameters(), 1.0)
                    optimizer.step()
                    sec_kls.append(float(l_sec.item()))
                    fine_kls.append(float(l_fine.item()))
                    head_kls.append(float((l_st + l_in + l_ec).item()))

        if upd == 1 or upd % 5 == 0 or upd == args.updates:
            dt_s = time.perf_counter() - t0
            print(
                f"[Distill {upd:2d}/{args.updates}] t={dt_s:5.1f}s | kl_sec={np.mean(sec_kls):.4f} "
                f"| kl_fine={np.mean(fine_kls):.4f} | kl_heads={np.mean(head_kls):.4f}",
                flush=True,
            )

    # Verify pairwise expert JSD on a held-out observation batch
    student.eval()
    with torch.no_grad():
        sp_e, vc_e, _, cm_e, sm_e, em_e = env.get_red_obs()
        sp_et = torch.from_numpy(sp_e.reshape(E * 3, OBS_CH, W, H)).to(device)
        vc_et = torch.from_numpy(vc_e.reshape(E * 3, OBS_VEC)).to(device)
        cm_et = torch.from_numpy(cm_e.reshape(E * 3, N_CELLS)).to(device)
        sm_et = torch.from_numpy(sm_e.reshape(E * 3, 6)).to(device)
        em_et = torch.from_numpy(em_e.reshape(E * 3, 3)).to(device)
        student.forward_actor(sp_et, vc_et, cm_et, sm_et, em_et)
        esec = student._last_expert_sec_logits
        ep = F.softmax(esec.float(), dim=-1)
        ep_log = torch.log(torch.clamp(ep, min=1e-8))
        jsds = []
        for i_e in range(K):
            for j_e in range(i_e + 1, K):
                pm = 0.5 * (ep[:, i_e] + ep[:, j_e])
                pm_log = torch.log(torch.clamp(pm, min=1e-8))
                kl_i = (ep[:, i_e] * (ep_log[:, i_e] - pm_log)).sum(dim=-1)
                kl_j = (ep[:, j_e] * (ep_log[:, j_e] - pm_log)).sum(dim=-1)
                jsds.append(float((0.5 * (kl_i + kl_j)).mean().item()))
        print(f"[Distill Verify] Pairwise Expert JSD mean={np.mean(jsds):.3f}, min={np.min(jsds):.3f}", flush=True)

    out_p = save_dir / "best.pt"
    torch.save(
        {
            "arch": student.arch,
            "model_state_dict": student.state_dict(),
            "teachers": teacher_paths,
        },
        out_p,
    )
    print(f"[DONE] Saved PredatorMoE-v14 warm-start -> {out_p}", flush=True)


if __name__ == "__main__":
    main()
