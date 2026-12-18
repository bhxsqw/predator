"""Full-Res 28x15 Perception + Per-Robot 64D GRU Memory + Two-Stage 1m Fine-Cell Pointer Actor-Critic (v11.0)."""

from __future__ import annotations

from typing import Dict, Optional, Tuple

import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.distributions import Categorical

from sentry_sim.spatial_v10.env import H, N_CELLS, W
from sentry_sim.spatial_v10.sector_map import N_SECTORS, build_sector_tables

V11_FINE_TAC_CHANNELS: Tuple[int, ...] = (2, 9, 10, 12, 19, 20, 21)
LEGACY_FINE_TAC_CHANNELS: Tuple[int, ...] = (2, 9, 10, 12)


def _ortho_init(module: nn.Module, gain: float = 1.0) -> None:
    if isinstance(module, (nn.Conv2d, nn.Linear)):
        nn.init.orthogonal_(module.weight, gain=gain)
        if module.bias is not None:
            nn.init.zeros_(module.bias)


def arch_from_ckpt(ckpt_arch: Dict[str, object]) -> Dict[str, object]:
    """Normalize saved checkpoint `arch` dict with full backward compatibility for legacy v10/v11/v12 checkpoints."""
    arch: Dict[str, object] = {k: v for k, v in ckpt_arch.items() if k != "num_sectors"}
    if "use_fine_cell" not in arch:
        arch["use_fine_cell"] = False
    if "use_gru" not in arch:
        arch["use_gru"] = False
    if "num_experts" not in arch:
        arch["num_experts"] = 1
    if "use_stance_ctx" not in arch:
        arch["use_stance_ctx"] = False
    if "per_expert_bias" not in arch:
        arch["per_expert_bias"] = False
    return arch


class DilatedResBlock(nn.Module):
    def __init__(self, channels: int, dilation: int = 1) -> None:
        super().__init__()
        self.c1 = nn.Conv2d(channels, channels, kernel_size=3, padding=dilation, dilation=dilation)
        self.gn1 = nn.GroupNorm(4, channels)
        self.c2 = nn.Conv2d(channels, channels, kernel_size=3, padding=1)
        self.gn2 = nn.GroupNorm(4, channels)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        h = F.silu(self.gn1(self.c1(x)))
        h = self.gn2(self.c2(h))
        return F.silu(x + h)


class SpatialSquadActorCritic(nn.Module):
    """v11.0 28x15 Full-Res CNN + Per-Robot 64D GRU Memory + Two-Stage (98-Sector -> 1m Fine-Cell) Pointer + CTDE Critic.

    Also preserves 100% state-dict backward compatibility with legacy v10 checkpoints
    (`obs_ch=19, obs_vec=48, critic_vec=84, use_fine_cell=False, use_gru=False`).
    """

    def __init__(
        self,
        obs_ch: int = 24,
        obs_vec: int = 108,
        critic_vec: int = 120,
        base_ch: int = 40,
        key_dim: int = 48,
        hid: int = 96,
        gru_dim: int = 64,
        use_fine_cell: bool = True,
        use_gru: bool = True,
        num_experts: int = 1,
        use_stance_ctx: bool = True,
        per_expert_bias: bool = False,
    ) -> None:
        super().__init__()
        self.obs_ch = int(obs_ch)
        self.obs_vec = int(obs_vec)
        self.critic_vec = int(critic_vec)
        self.base_ch = int(base_ch)
        self.key_dim = int(key_dim)
        self.hid = int(hid)
        self.gru_dim = int(gru_dim)
        self.fine_key_dim = 48
        self.use_fine_cell = bool(use_fine_cell)
        self.use_gru = bool(use_gru)
        self.num_experts = max(1, int(num_experts))
        self.use_stance_ctx = bool(use_stance_ctx)
        self.per_expert_bias = bool(per_expert_bias) and (self.num_experts > 1)
        self._last_router_weights: Optional[torch.Tensor] = None
        self._last_expert_sec_logits: Optional[torch.Tensor] = None
        self._last_st_logp: Optional[torch.Tensor] = None
        self._last_st_ent: Optional[torch.Tensor] = None
        self._last_st_val: Optional[torch.Tensor] = None

        self.arch: Dict[str, object] = {
            "obs_ch": self.obs_ch,
            "obs_vec": self.obs_vec,
            "critic_vec": self.critic_vec,
            "base_ch": self.base_ch,
            "key_dim": self.key_dim,
            "hid": self.hid,
            "gru_dim": self.gru_dim,
            "use_fine_cell": self.use_fine_cell,
            "use_gru": self.use_gru,
            "num_experts": self.num_experts,
            "use_stance_ctx": self.use_stance_ctx,
            "per_expert_bias": self.per_expert_bias,
            "num_sectors": N_SECTORS,
        }

        xs = torch.linspace(-1.0, 1.0, W).view(1, 1, W, 1).expand(1, 1, W, H)
        ys = torch.linspace(-1.0, 1.0, H).view(1, 1, 1, H).expand(1, 1, W, H)
        self.register_buffer("coord_grid", torch.cat([xs, ys], dim=1), persistent=False)

        # Exact symmetric [98, 420] sector membership matrix (embedded cleanly in ONNX!)
        sec_tables = build_sector_tables()
        sec_gather = torch.from_numpy(sec_tables["gather"])  # [98, 420] float32
        self.register_buffer("sec_gather", sec_gather, persistent=False)
        cell_to_sector = torch.from_numpy(sec_tables["cell_to_sector"]).long()  # [420]
        self.register_buffer("cell_to_sector", cell_to_sector, persistent=False)

        # Normalized cell/sector centers for zero-latency Move->Stance joint conditioning
        c_idx = torch.arange(N_CELLS, dtype=torch.float32)
        cell_cx = ((c_idx // H) + 0.5) / float(W)
        cell_cy = ((c_idx % H) + 0.5) / float(H)
        self.register_buffer("cell_cx", cell_cx, persistent=False)
        self.register_buffer("cell_cy", cell_cy, persistent=False)
        sec_cnt = torch.clamp(sec_gather.sum(dim=-1), min=1.0)
        self.register_buffer("sec_cx", torch.matmul(sec_gather, cell_cx) / sec_cnt, persistent=False)
        self.register_buffer("sec_cy", torch.matmul(sec_gather, cell_cy) / sec_cnt, persistent=False)

        # Full-resolution 28x15 multi-scale spatial encoder
        self.stem = nn.Sequential(
            nn.Conv2d(self.obs_ch + 2, self.base_ch, kernel_size=3, padding=1),
            nn.GroupNorm(4, self.base_ch),
            nn.SiLU(),
        )
        self.rb1 = DilatedResBlock(self.base_ch, dilation=1)
        self.rb2 = DilatedResBlock(self.base_ch, dilation=2)
        self.rb3 = DilatedResBlock(self.base_ch, dilation=4)

        # Stage A: Unnormalized Key projection over fine cells -> masked-mean aggregated onto 98 spatial sectors
        self.key_proj = nn.Conv2d(self.base_ch + self.obs_ch, self.key_dim, kernel_size=1)
        bias_out_ch = self.num_experts if self.per_expert_bias else 1
        self.spatial_bias_head = nn.Conv2d(self.base_ch + self.obs_ch, bias_out_ch, kernel_size=1)

        ego_out_dim = self.hid if self.use_gru else 96
        self.ego_enc = nn.Sequential(
            nn.Linear(self.obs_vec, 128),
            nn.LayerNorm(128),
            nn.SiLU(),
            nn.Linear(128, ego_out_dim),
            nn.LayerNorm(ego_out_dim),
            nn.SiLU(),
        )

        # Per-robot 64D GRU tactical memory (v11) vs stateless fusion (legacy v10)
        if self.use_gru:
            self.g_in_proj = nn.Sequential(
                nn.Linear(self.hid + self.base_ch * 2, self.hid),
                nn.LayerNorm(self.hid),
                nn.SiLU(),
            )
            self.gru_in_proj = nn.Sequential(
                nn.Linear(self.hid, self.gru_dim),
                nn.LayerNorm(self.gru_dim),
                nn.SiLU(),
            )
            self.gru = nn.GRUCell(self.gru_dim, self.gru_dim)
            self.g_fuse = nn.Sequential(
                nn.Linear(self.hid + self.gru_dim, self.hid),
                nn.LayerNorm(self.hid),
                nn.SiLU(),
            )
            head_ctx_dim = self.hid
            critic_in_dim = self.critic_vec + self.base_ch * 2 + self.hid
        else:
            head_ctx_dim = self.base_ch * 2 + 96
            critic_in_dim = self.critic_vec + self.base_ch * 2

        # Stage A macro-sector query (single head or v13.0 PredatorMoE K-expert soft-routed tactical heads!)
        if self.num_experts > 1:
            self.moe_router = nn.Sequential(
                nn.Linear(head_ctx_dim, 64),
                nn.LayerNorm(64),
                nn.SiLU(),
                nn.Linear(64, self.num_experts),
            )
            self.query_proj = nn.Sequential(
                nn.Linear(head_ctx_dim, self.hid),
                nn.SiLU(),
                nn.Linear(self.hid, self.num_experts * self.key_dim),
            )
        else:
            self.moe_router = None
            self.query_proj = nn.Sequential(
                nn.Linear(head_ctx_dim, self.hid if self.use_gru else 96),
                nn.SiLU(),
                nn.Linear(self.hid if self.use_gru else 96, self.key_dim),
            )
        self.logit_scale = nn.Parameter(torch.tensor(1.0 / (self.key_dim ** 0.5), dtype=torch.float32))

        # Stage B: Within-sector 1m fine-cell pointer (CNN feature map + raw skip from key tactical channels)
        self.fine_tac_channels: Tuple[int, ...] = (
            V11_FINE_TAC_CHANNELS if self.obs_ch >= 22 else LEGACY_FINE_TAC_CHANNELS
        )
        if self.use_fine_cell:
            fine_in_ch = self.base_ch + len(self.fine_tac_channels)
            self.fine_key_proj = nn.Conv2d(fine_in_ch, self.fine_key_dim, kernel_size=1)
            self.fine_bias_head = nn.Conv2d(fine_in_ch, 1, kernel_size=1)
            self.fine_query_proj = nn.Sequential(
                nn.Linear(head_ctx_dim, self.hid),
                nn.SiLU(),
                nn.Linear(self.hid, self.num_experts * self.fine_key_dim),
            )

        self.head_mlp = nn.Sequential(
            nn.Linear(head_ctx_dim, 128),
            nn.LayerNorm(128),
            nn.SiLU(),
        )
        if self.use_stance_ctx:
            self.stance_mlp = nn.Sequential(
                nn.Linear(128 + 16, 64),
                nn.LayerNorm(64),
                nn.SiLU(),
            )
            self.stance_head = nn.Linear(64, self.num_experts * 6)
            self.stance_v_head = nn.Linear(64, 1)
        else:
            self.stance_mlp = None
            self.stance_head = nn.Linear(128, self.num_experts * 6)
            self.stance_v_head = nn.Linear(128, 1)
        self.intent_head = nn.Linear(128, self.num_experts * 3)
        self.econ_head = nn.Linear(128, self.num_experts * 3)

        self.critic = nn.Sequential(
            nn.Linear(critic_in_dim, 256),
            nn.LayerNorm(256),
            nn.SiLU(),
            nn.Linear(256, 128),
            nn.LayerNorm(128),
            nn.SiLU(),
            nn.Linear(128, 1),
        )

        self.apply(lambda m: _ortho_init(m, gain=2.0 ** 0.5))
        _ortho_init(self.key_proj, gain=0.6)
        _ortho_init(self.query_proj[-1], gain=0.6)
        _ortho_init(self.spatial_bias_head, gain=0.1)
        if self.use_fine_cell:
            _ortho_init(self.fine_key_proj, gain=0.6)
            _ortho_init(self.fine_query_proj[-1], gain=0.6)
            _ortho_init(self.fine_bias_head, gain=0.1)
        if self.use_gru:
            for name, param in self.gru.named_parameters():
                if "weight_ih" in name or "weight_hh" in name:
                    nn.init.orthogonal_(param, gain=1.0)
                elif "bias" in name:
                    nn.init.zeros_(param)
        _ortho_init(self.stance_head, gain=0.05)
        _ortho_init(self.intent_head, gain=0.05)
        _ortho_init(self.econ_head, gain=0.05)
        if self.moe_router is not None:
            _ortho_init(self.moe_router[-1], gain=0.05)
        _ortho_init(self.critic[-1], gain=1.0)

    def mask_fine_logits_for_sector(
        self,
        fine_logits: torch.Tensor,  # [B, 420]
        sec_idx: torch.Tensor,      # [B] int64 in 0..97
        cell_mask: torch.Tensor,    # [B, 420] float32
    ) -> torch.Tensor:
        """Strictly mask 420 fine-cell logits to cells belonging to `sec_idx` AND legal in `cell_mask`."""
        in_sec = self.sec_gather[sec_idx.long()] > 0.5  # [B, 420]
        cm_ok = cell_mask > 0.5
        legal = in_sec & cm_ok
        # Defensive fallback if sector somehow has 0 legal cells
        has_any = legal.any(dim=-1, keepdim=True)
        legal = torch.where(has_any, legal, cm_ok)
        has_any2 = legal.any(dim=-1, keepdim=True)
        if not bool(has_any2.all()):
            fb = torch.zeros_like(legal)
            fb[:, 0] = True
            legal = torch.where(has_any2, legal, fb)
        neg_inf = torch.tensor(-1e9, dtype=torch.float32, device=fine_logits.device)
        return torch.where(legal, fine_logits.float(), neg_inf)

    def forward_actor(
        self,
        spatial: torch.Tensor,
        vec: torch.Tensor,
        cell_mask: torch.Tensor,
        stance_mask: torch.Tensor,
        econ_mask: torch.Tensor,
        h_in: Optional[torch.Tensor] = None,
        forced_expert: Optional[int] = None,
    ) -> Tuple[
        torch.Tensor,  # sec_logits    [B, 98]
        torch.Tensor,  # fine_logits   [B, 420]
        torch.Tensor,  # stance_logits [B, 6]
        torch.Tensor,  # intent_logits [B, 3]
        torch.Tensor,  # econ_logits   [B, 3]
        torch.Tensor,  # critic_ctx    [B, base_ch*2 + hid] (v11) or [B, base_ch*2] (v10)
        torch.Tensor,  # h_out         [B, gru_dim]
    ]:
        B = spatial.shape[0]
        if spatial.shape[1] > self.obs_ch:
            spatial = spatial[:, : self.obs_ch]
        if vec.shape[-1] > self.obs_vec:
            vec = vec[:, : self.obs_vec]
        coords = self.coord_grid.expand(B, -1, -1, -1).to(dtype=spatial.dtype)
        h = self.stem(torch.cat([spatial, coords], dim=1))
        h = self.rb1(h)
        h = self.rb2(h)
        h = self.rb3(h)

        h_cat = torch.cat([h, spatial], dim=1)
        pooled = torch.cat([h.mean(dim=(2, 3)), h.amax(dim=(2, 3))], dim=1)
        ego = self.ego_enc(vec)

        if self.use_gru:
            g_in = self.g_in_proj(torch.cat([ego, pooled], dim=1))  # [B, hid]
            gru_in = self.gru_in_proj(g_in)                         # [B, gru_dim]
            if h_in is None:
                h_prev = torch.zeros(B, self.gru_dim, dtype=torch.float32, device=spatial.device)
            else:
                h_prev = h_in.float()
            with torch.amp.autocast(device_type=spatial.device.type, enabled=False):
                h_out = self.gru(gru_in.float(), h_prev)            # [B, gru_dim] FP32
            g = self.g_fuse(torch.cat([g_in.float(), h_out], dim=1).to(dtype=g_in.dtype))  # [B, hid]
            head_ctx = g
            critic_ctx = torch.cat([pooled.float(), g.float()], dim=1)
        else:
            h_out = torch.zeros(B, self.gru_dim, dtype=torch.float32, device=spatial.device)
            head_ctx = torch.cat([ego, pooled], dim=1)
            critic_ctx = pooled.float()

        # v13.0 PredatorMoE: Learned end-to-end GRU-driven soft tactical formation router
        if self.num_experts > 1 and self.moe_router is not None:
            if forced_expert is not None:
                router_w = torch.zeros(B, self.num_experts, dtype=torch.float32, device=spatial.device)
                router_w[:, int(forced_expert)] = 1.0
            else:
                router_w = F.softmax(self.moe_router(head_ctx).float(), dim=-1)  # [B, K]
            self._last_router_weights = router_w
        else:
            router_w = None
            self._last_router_weights = None

        # Stage A: Fine cell features -> masked average onto 98 (14x7) symmetric spatial sectors in exact FP32!
        cm_f = (cell_mask > 0.5).float()                                # [B, 420]
        G = self.sec_gather.float()                                     # [98, 420]
        sec_counts = torch.matmul(cm_f, G.t())                          # [B, 98]
        sec_mask = sec_counts > 0.5                                     # [B, 98]
        inv_cnt = 1.0 / torch.clamp(sec_counts, min=1.0)                # [B, 98]

        sec_fine_keys = self.key_proj(h_cat).float().reshape(B, -1, N_CELLS) * cm_f.unsqueeze(1)  # [B, D, 420]
        sec_keys = torch.matmul(sec_fine_keys, G.t()) * inv_cnt.unsqueeze(1)                      # [B, D, 98]
        q_raw = self.query_proj(head_ctx).float()
        scale = torch.clamp(self.logit_scale.float(), 0.08, 2.0)
        neg_inf = torch.tensor(-1e9, dtype=torch.float32, device=sec_keys.device)

        if router_w is not None:
            q_all = q_raw.view(B, self.num_experts, self.key_dim)                                 # [B, K, D]
            if self.per_expert_bias:
                sec_fine_bias = self.spatial_bias_head(h_cat).float().reshape(B, self.num_experts, N_CELLS) * cm_f.unsqueeze(1)
                sec_bias_all = torch.matmul(sec_fine_bias, G.t()) * inv_cnt.unsqueeze(1)          # [B, K, 98]
            else:
                sec_fine_bias = self.spatial_bias_head(h_cat).float().reshape(B, N_CELLS) * cm_f
                sec_bias_all = (torch.matmul(sec_fine_bias, G.t()) * inv_cnt).unsqueeze(1)        # [B, 1, 98]
            raw_sec_all = torch.matmul(q_all, sec_keys) * scale + sec_bias_all                    # [B, K, 98]
            self._last_expert_sec_logits = torch.where(sec_mask.unsqueeze(1), raw_sec_all, neg_inf)
            raw_sec = (raw_sec_all * router_w.unsqueeze(-1)).sum(dim=1)                           # [B, 98]
        else:
            self._last_expert_sec_logits = None
            sec_fine_bias = self.spatial_bias_head(h_cat).float().reshape(B, N_CELLS) * cm_f      # [B, 420]
            sec_bias = torch.matmul(sec_fine_bias, G.t()) * inv_cnt                               # [B, 98]
            raw_sec = torch.bmm(q_raw.unsqueeze(1), sec_keys).squeeze(1) * scale + sec_bias

        sec_logits = torch.where(sec_mask, raw_sec, neg_inf)

        # Stage B: Within-sector 1m fine-cell logits over all 420 cells (masked by cell_mask > 0.5)
        if self.use_fine_cell:
            tac_raw = torch.cat([spatial[:, c : c + 1, :, :] for c in self.fine_tac_channels], dim=1)
            fine_in = torch.cat([h, tac_raw], dim=1)
            f_keys = self.fine_key_proj(fine_in).float().reshape(B, self.fine_key_dim, N_CELLS)  # [B, 48, 420]
            f_bias = self.fine_bias_head(fine_in).float().reshape(B, N_CELLS)                    # [B, 420]
            fq_raw = self.fine_query_proj(head_ctx).float()
            if router_w is not None:
                f_q = (fq_raw.view(B, self.num_experts, self.fine_key_dim) * router_w.unsqueeze(-1)).sum(dim=1)
            else:
                f_q = fq_raw
            raw_fine = torch.bmm(f_q.unsqueeze(1), f_keys).squeeze(1) * (1.0 / (self.fine_key_dim ** 0.5)) + f_bias
            fine_logits = torch.where(cell_mask > 0.5, raw_fine, neg_inf)
        else:
            fine_logits = torch.where(
                cell_mask > 0.5,
                torch.zeros(B, N_CELLS, dtype=torch.float32, device=raw_sec.device),
                neg_inf,
            )

        hm = self.head_mlp(head_ctx)
        if self.use_stance_ctx and self.stance_mlp is not None:
            sec_p = F.softmax(sec_logits, dim=-1)
            tgt_x = (sec_p * self.sec_cx).sum(dim=-1)
            tgt_y = (sec_p * self.sec_cy).sum(dim=-1)
            self_p = spatial[:, 3].reshape(B, N_CELLS).float()
            self_sum = torch.clamp(self_p.sum(dim=-1), min=1e-5)
            cur_x = (self_p * self.cell_cx).sum(dim=-1) / self_sum
            cur_y = (self_p * self.cell_cy).sum(dim=-1) / self_sum
            dx_m = (tgt_x - cur_x) * float(W)
            dy_m = (tgt_y - cur_y) * float(H)
            dist_f = torch.clamp(torch.sqrt(dx_m * dx_m + dy_m * dy_m + 1e-4) / 12.0, 0.0, 1.0)
            retreat_f = torch.clamp(-dx_m / 12.0, -1.0, 1.0)
            dy_f = torch.clamp(dy_m / 12.0, -1.0, 1.0)
            going_home = torch.clamp((0.28 - tgt_x) / 0.28, 0.0, 1.0)
            vf = vec.float()
            z0 = torch.zeros_like(dist_f)
            v88 = vf[:, 88] if self.obs_vec > 89 else z0
            v89 = vf[:, 89] if self.obs_vec > 89 else z0
            v107 = vf[:, 107] if self.obs_vec > 107 else z0
            stance_ctx = torch.stack(
                [
                    dist_f, retreat_f, dy_f, going_home,
                    vf[:, 0], vf[:, 1], vf[:, 2], vf[:, 7],
                    vf[:, 17], vf[:, 18], vf[:, 19],
                    vf[:, 48], vf[:, 49], v88, v89, v107,
                ],
                dim=1,
            )
            st_feat = self.stance_mlp(torch.cat([hm.float(), stance_ctx], dim=1))
            self._last_st_val = self.stance_v_head(st_feat.detach()).squeeze(-1).float()
            st_raw = self.stance_head(st_feat).float()
        else:
            self._last_st_val = self.stance_v_head(hm.detach().float()).squeeze(-1).float()
            st_raw = self.stance_head(hm).float()
        in_raw = self.intent_head(hm).float()
        ec_raw = self.econ_head(hm).float()
        if router_w is not None:
            st_raw = (st_raw.view(B, self.num_experts, 6) * router_w.unsqueeze(-1)).sum(dim=1)
            in_raw = (in_raw.view(B, self.num_experts, 3) * router_w.unsqueeze(-1)).sum(dim=1)
            ec_raw = (ec_raw.view(B, self.num_experts, 3) * router_w.unsqueeze(-1)).sum(dim=1)
        stance_logits = torch.where(stance_mask > 0.5, st_raw, neg_inf)
        intent_logits = in_raw
        econ_logits = torch.where(econ_mask > 0.5, ec_raw, neg_inf)
        return sec_logits, fine_logits, stance_logits, intent_logits, econ_logits, critic_ctx, h_out

    def forward_value(self, critic_vec: torch.Tensor, critic_ctx: torch.Tensor) -> torch.Tensor:
        if critic_vec.shape[-1] > self.critic_vec:
            critic_vec = critic_vec[:, : self.critic_vec]
        return self.critic(torch.cat([critic_vec.float(), critic_ctx.float()], dim=1)).squeeze(-1).float()

    @torch.no_grad()
    def act(
        self,
        spatial: torch.Tensor,
        vec: torch.Tensor,
        cell_mask: torch.Tensor,
        stance_mask: torch.Tensor,
        econ_mask: torch.Tensor,
        critic_vec: Optional[torch.Tensor] = None,
        h_in: Optional[torch.Tensor] = None,
        deterministic: bool = False,
        temperature: float = 1.0,
    ) -> Tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
        """Sample/argmax policy actions.
        Returns:
          pol_acts [B, 5] int32: [sec, fine_cell, stance, intent, econ] (fine_cell=-1 if use_fine_cell=False)
          logp     [B]    float32
          val      [B]    float32
          h_out    [B, gru_dim] float32
        """
        sl_sec, fl_all, sl, il, el, critic_ctx, h_out = self.forward_actor(
            spatial, vec, cell_mask, stance_mask, econ_mask, h_in=h_in
        )
        if deterministic:
            a_sec = sl_sec.argmax(dim=-1)
            if self.use_fine_cell:
                masked_fine = self.mask_fine_logits_for_sector(fl_all, a_sec, cell_mask)
                a_fine = masked_fine.argmax(dim=-1)
            else:
                a_fine = torch.full_like(a_sec, -1)
            a_st = sl.argmax(dim=-1)
            a_in = il.argmax(dim=-1)
            a_ec = el.argmax(dim=-1)
            logp = torch.zeros_like(a_sec, dtype=torch.float32)
            self._last_st_logp = torch.zeros_like(a_sec, dtype=torch.float32)
        else:
            t_inv = 1.0 / max(0.05, float(temperature))
            dc = Categorical(logits=sl_sec * t_inv)
            ds = Categorical(logits=sl)
            di = Categorical(logits=il)
            de = Categorical(logits=el)
            a_sec = dc.sample()
            a_st = ds.sample()
            a_in = di.sample()
            a_ec = de.sample()
            self._last_st_logp = ds.log_prob(a_st)
            if self.use_fine_cell:
                masked_fine = self.mask_fine_logits_for_sector(fl_all, a_sec, cell_mask)
                df = Categorical(logits=masked_fine * t_inv)
                a_fine = df.sample()
                logp = dc.log_prob(a_sec) + df.log_prob(a_fine) + di.log_prob(a_in) + de.log_prob(a_ec)
            else:
                a_fine = torch.full_like(a_sec, -1)
                logp = dc.log_prob(a_sec) + di.log_prob(a_in) + de.log_prob(a_ec)

        acts = torch.stack([a_sec, a_fine, a_st, a_in, a_ec], dim=-1).to(torch.int32)
        val = (
            self.forward_value(critic_vec, critic_ctx)
            if critic_vec is not None
            else torch.zeros(spatial.shape[0], dtype=torch.float32, device=spatial.device)
        )
        return acts, logp, val, h_out

    def evaluate_actions(
        self,
        spatial: torch.Tensor,
        vec: torch.Tensor,
        critic_vec: torch.Tensor,
        cell_mask: torch.Tensor,
        stance_mask: torch.Tensor,
        econ_mask: torch.Tensor,
        actions: torch.Tensor,
        h_in: Optional[torch.Tensor] = None,
    ) -> Tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
        sl_sec, fl_all, sl, il, el, critic_ctx, _ = self.forward_actor(
            spatial, vec, cell_mask, stance_mask, econ_mask, h_in=h_in
        )
        dc = Categorical(logits=sl_sec)
        ds = Categorical(logits=sl)
        di = Categorical(logits=il)
        de = Categorical(logits=el)

        has_multi_stance = (stance_mask.sum(dim=-1) > 1.5).float()
        has_multi_econ = (econ_mask.sum(dim=-1) > 1.5).float()
        # Normalize rare-choice head entropy by active choice frequency so econ (~3-5% of steps) explores cleanly then anneals sharply!
        econ_freq = torch.clamp(has_multi_econ.mean(), min=0.025)
        econ_ent_scale = torch.clamp(0.10 / econ_freq, min=0.20, max=3.5)
        stance_freq = torch.clamp(has_multi_stance.mean(), min=0.05)
        stance_ent_scale = torch.clamp(0.55 / stance_freq, min=0.55, max=3.2)

        if self.use_fine_cell:
            a_sec, a_fine, a_st, a_in, a_ec = (
                actions[:, 0],
                actions[:, 1],
                actions[:, 2],
                actions[:, 3],
                actions[:, 4],
            )
            masked_fine = self.mask_fine_logits_for_sector(fl_all, a_sec, cell_mask)
            df = Categorical(logits=masked_fine)
            logp = dc.log_prob(a_sec) + df.log_prob(a_fine) + di.log_prob(a_in) + de.log_prob(a_ec)
            ent = (
                dc.entropy()
                + 0.35 * df.entropy()
                + 0.30 * di.entropy()
                + econ_ent_scale * de.entropy() * has_multi_econ
            )
        else:
            if actions.shape[-1] == 5:
                a_sec, a_st, a_in, a_ec = actions[:, 0], actions[:, 2], actions[:, 3], actions[:, 4]
            else:
                a_sec, a_st, a_in, a_ec = actions[:, 0], actions[:, 1], actions[:, 2], actions[:, 3]
            logp = dc.log_prob(a_sec) + di.log_prob(a_in) + de.log_prob(a_ec)
            ent = (
                dc.entropy()
                + 0.30 * di.entropy()
                + econ_ent_scale * de.entropy() * has_multi_econ
            )
        self._last_st_logp = ds.log_prob(a_st)
        self._last_st_ent = ds.entropy()

        val = self.forward_value(critic_vec, critic_ctx)
        return logp, ent, val


class SpatialDeployActor(nn.Module):
    """Actor-only ONNX export wrapper.

    - v11 (`use_gru=True`):
        Inputs : (spatial, vec, cell_mask, stance_mask, econ_mask, h_in)
        Outputs: (sector_logits, fine_logits, stance_logits, intent_logits, econ_logits, h_out)
    - Legacy v10 (`use_gru=False`):
        Inputs : (spatial, vec, cell_mask, stance_mask, econ_mask)
        Outputs: (sector_logits, stance_logits, intent_logits, econ_logits)
    """

    def __init__(self, ac: SpatialSquadActorCritic) -> None:
        super().__init__()
        self.ac = ac

    def forward(
        self,
        spatial: torch.Tensor,
        vec: torch.Tensor,
        cell_mask: torch.Tensor,
        stance_mask: torch.Tensor,
        econ_mask: torch.Tensor,
        h_in: Optional[torch.Tensor] = None,
    ):
        sec_l, fine_l, st_l, in_l, ec_l, _, h_out = self.ac.forward_actor(
            spatial, vec, cell_mask, stance_mask, econ_mask, h_in=h_in
        )
        if self.ac.use_gru:
            return sec_l, fine_l, st_l, in_l, ec_l, h_out
        return sec_l, st_l, in_l, ec_l
