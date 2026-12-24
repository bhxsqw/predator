"""Zero-copy ctypes wrapper for C++ OpenMP Vectorized 3v3 Spatial RMUC 2027 Engine (v10)."""

from __future__ import annotations

import ctypes
import os
from pathlib import Path
from typing import Optional, Tuple

import numpy as np

W = 28
H = 15
N_CELLS = W * H  # 420
OBS_CH = 24
OBS_VEC = 108
CRITIC_VEC = 120
EP_STATS_DIM = 18

ROOT = Path(__file__).resolve().parents[3]
DEFAULT_SO = ROOT / "native_v10" / ("rmuc_spatial_v10.dll" if os.name == "nt" else "librmuc_spatial_v10.so")
DEFAULT_BIN = ROOT / "data" / "rmuc2027_spatial_grid.bin"

_LIB: Optional[ctypes.CDLL] = None
_MAP_LOADED = False


def _get_lib(so_path: Path = DEFAULT_SO, bin_path: Path = DEFAULT_BIN) -> ctypes.CDLL:
    global _LIB, _MAP_LOADED
    if _LIB is None:
        if os.name == "nt":
            for cand_dir in (r"C:\mingw64\bin", str(Path(so_path).resolve().parent)):
                if os.path.isdir(cand_dir):
                    try:
                        os.add_dll_directory(cand_dir)
                    except OSError:
                        pass
        lib = ctypes.CDLL(str(so_path))
        lib.rmuc_v10_load_map.argtypes = [ctypes.c_char_p]
        lib.rmuc_v10_load_map.restype = ctypes.c_int

        lib.rmuc_v10_create.argtypes = [ctypes.c_int, ctypes.c_uint64]
        lib.rmuc_v10_create.restype = ctypes.c_void_p

        lib.rmuc_v10_destroy.argtypes = [ctypes.c_void_p]
        lib.rmuc_v10_destroy.restype = None

        c_i32_p = ctypes.POINTER(ctypes.c_int32)
        c_f32_p = ctypes.POINTER(ctypes.c_float)
        c_u8_p = ctypes.POINTER(ctypes.c_uint8)

        lib.rmuc_v10_reset_all.argtypes = [ctypes.c_void_p, c_i32_p, c_i32_p]
        lib.rmuc_v10_reset_all.restype = None

        lib.rmuc_v10_get_obs.argtypes = [
            ctypes.c_void_p, ctypes.c_int,
            c_f32_p, c_f32_p, c_f32_p, c_f32_p, c_f32_p, c_f32_p,
        ]
        lib.rmuc_v10_get_obs.restype = None

        lib.rmuc_v10_step_all.argtypes = [
            ctypes.c_void_p,
            c_i32_p, c_i32_p, c_i32_p, c_i32_p, c_i32_p,
            c_f32_p, c_u8_p, c_f32_p, c_f32_p,
        ]
        lib.rmuc_v10_step_all.restype = None

        lib.rmuc_v10_get_robot_states.argtypes = [ctypes.c_void_p, ctypes.c_int, c_f32_p]
        lib.rmuc_v10_get_robot_states.restype = None

        lib.rmuc_v10_set_pure_win.argtypes = [ctypes.c_void_p, ctypes.c_int]
        lib.rmuc_v10_set_pure_win.restype = None

        lib.rmuc_v10_set_eval_aim.argtypes = [ctypes.c_void_p, ctypes.c_float, ctypes.c_float]
        lib.rmuc_v10_set_eval_aim.restype = None

        lib.rmuc_v10_set_eval_mechs.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
        lib.rmuc_v10_set_eval_mechs.restype = None

        lib.rmuc_v10_set_curriculum.argtypes = [ctypes.c_void_p, ctypes.c_float, ctypes.c_int]
        lib.rmuc_v10_set_curriculum.restype = None

        lib.rmuc_v10_set_pos_stance_ctrl.argtypes = [ctypes.c_void_p, ctypes.c_int]
        lib.rmuc_v10_set_pos_stance_ctrl.restype = None

        lib.rmuc_v10_get_scripted_acts.argtypes = [ctypes.c_void_p, ctypes.c_int, c_i32_p, c_i32_p]
        lib.rmuc_v10_get_scripted_acts.restype = None

        lib.rmuc_v10_force_robot_cell_hp.argtypes = [
            ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int,
            ctypes.c_float, ctypes.c_float, ctypes.c_float,
        ]
        lib.rmuc_v10_force_robot_cell_hp.restype = None
        _LIB = lib

    if not _MAP_LOADED:
        ok = _LIB.rmuc_v10_load_map(str(bin_path).encode("utf-8"))
        if ok != 1:
            raise RuntimeError(f"Failed to load spatial map binary: {bin_path}")
        _MAP_LOADED = True
    return _LIB


class SpatialVecEnvV10:
    """High-throughput OpenMP C++ Vectorized 3v3 Spatial RMUC 2027 Environment."""

    def __init__(self, num_envs: int = 64, seed: int = 2027) -> None:
        self.num_envs = int(num_envs)
        self.lib = _get_lib()
        self.ptr = self.lib.rmuc_v10_create(self.num_envs, int(seed))
        self._closed = False

        # Pre-allocated contiguous zero-copy buffers for Red (team 0) and Blue (team 1)
        E = self.num_envs
        self.red_spatial = np.zeros((E, 3, OBS_CH, W, H), dtype=np.float32)
        self.red_vec = np.zeros((E, 3, OBS_VEC), dtype=np.float32)
        self.red_critic = np.zeros((E, CRITIC_VEC), dtype=np.float32)
        self.red_cmask = np.zeros((E, 3, N_CELLS), dtype=np.float32)
        self.red_smask = np.zeros((E, 3, 6), dtype=np.float32)
        self.red_emask = np.zeros((E, 3, 3), dtype=np.float32)

        self.blue_spatial = np.zeros((E, 3, OBS_CH, W, H), dtype=np.float32)
        self.blue_vec = np.zeros((E, 3, OBS_VEC), dtype=np.float32)
        self.blue_cmask = np.zeros((E, 3, N_CELLS), dtype=np.float32)
        self.blue_smask = np.zeros((E, 3, 6), dtype=np.float32)
        self.blue_emask = np.zeros((E, 3, 3), dtype=np.float32)

        self.rewards = np.zeros((E, 3), dtype=np.float32)
        self.dones = np.zeros((E,), dtype=np.uint8)
        self.ep_stats = np.zeros((E, EP_STATS_DIM), dtype=np.float32)
        self.ep_visit = np.zeros((E, N_CELLS), dtype=np.float32)

    def close(self) -> None:
        if not self._closed and self.ptr:
            self.lib.rmuc_v10_destroy(self.ptr)
            self.ptr = None
            self._closed = True

    def __del__(self) -> None:
        self.close()

    def reset(self, modes: np.ndarray, blue_styles: np.ndarray) -> None:
        m = np.ascontiguousarray(modes, dtype=np.int32)
        bs = np.ascontiguousarray(blue_styles, dtype=np.int32)
        self.lib.rmuc_v10_reset_all(
            self.ptr,
            m.ctypes.data_as(ctypes.POINTER(ctypes.c_int32)),
            bs.ctypes.data_as(ctypes.POINTER(ctypes.c_int32)),
        )

    def get_red_obs(self) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        f32p = ctypes.POINTER(ctypes.c_float)
        self.lib.rmuc_v10_get_obs(
            self.ptr, 0,
            self.red_spatial.ctypes.data_as(f32p),
            self.red_vec.ctypes.data_as(f32p),
            self.red_critic.ctypes.data_as(f32p),
            self.red_cmask.ctypes.data_as(f32p),
            self.red_smask.ctypes.data_as(f32p),
            self.red_emask.ctypes.data_as(f32p),
        )
        return self.red_spatial, self.red_vec, self.red_critic, self.red_cmask, self.red_smask, self.red_emask

    def get_blue_obs(self) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        f32p = ctypes.POINTER(ctypes.c_float)
        self.lib.rmuc_v10_get_obs(
            self.ptr, 1,
            self.blue_spatial.ctypes.data_as(f32p),
            self.blue_vec.ctypes.data_as(f32p),
            ctypes.POINTER(ctypes.c_float)(),
            self.blue_cmask.ctypes.data_as(f32p),
            self.blue_smask.ctypes.data_as(f32p),
            self.blue_emask.ctypes.data_as(f32p),
        )
        return self.blue_spatial, self.blue_vec, self.blue_cmask, self.blue_smask, self.blue_emask

    def step(
        self,
        red_acts: np.ndarray,
        blue_acts: Optional[np.ndarray],
        use_blue_rl: np.ndarray,
        next_modes: np.ndarray,
        next_bstyles: np.ndarray,
    ) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        i32p = ctypes.POINTER(ctypes.c_int32)
        f32p = ctypes.POINTER(ctypes.c_float)
        u8p = ctypes.POINTER(ctypes.c_uint8)
        ra = np.ascontiguousarray(red_acts, dtype=np.int32)
        ubr = np.ascontiguousarray(use_blue_rl, dtype=np.int32)
        nm = np.ascontiguousarray(next_modes, dtype=np.int32)
        nbs = np.ascontiguousarray(next_bstyles, dtype=np.int32)
        if blue_acts is not None:
            ba = np.ascontiguousarray(blue_acts, dtype=np.int32)
            ba_ptr = ba.ctypes.data_as(i32p)
        else:
            ba_ptr = ctypes.POINTER(ctypes.c_int32)()

        self.lib.rmuc_v10_step_all(
            self.ptr,
            ra.ctypes.data_as(i32p),
            ba_ptr,
            ubr.ctypes.data_as(i32p),
            nm.ctypes.data_as(i32p),
            nbs.ctypes.data_as(i32p),
            self.rewards.ctypes.data_as(f32p),
            self.dones.ctypes.data_as(u8p),
            self.ep_stats.ctypes.data_as(f32p),
            self.ep_visit.ctypes.data_as(f32p),
        )
        return self.rewards, self.dones, self.ep_stats, self.ep_visit

    def set_pure_win(self, enabled: bool = True) -> None:
        self.lib.rmuc_v10_set_pure_win(self.ptr, 1 if enabled else 0)

    def set_eval_aim(self, red_aim: float = -1.0, blue_aim: float = -1.0) -> None:
        self.lib.rmuc_v10_set_eval_aim(self.ptr, float(red_aim), float(blue_aim))

    def set_eval_mechs(self, radar_vuln_mode: int = -1, dart_mode: int = -1) -> None:
        self.lib.rmuc_v10_set_eval_mechs(self.ptr, int(radar_vuln_mode), int(dart_mode))

    def set_curriculum(self, endgame_prob: float = 0.0, scenario_override: int = -1) -> None:
        self.lib.rmuc_v10_set_curriculum(self.ptr, float(endgame_prob), int(scenario_override))

    def set_pos_stance_ctrl(self, enabled: bool = True) -> None:
        self.lib.rmuc_v10_set_pos_stance_ctrl(self.ptr, 1 if enabled else 0)

    def get_scripted_acts(self, for_team: int, styles: np.ndarray) -> np.ndarray:
        st = np.ascontiguousarray(styles, dtype=np.int32)
        out = np.zeros((self.num_envs, 3, 4), dtype=np.int32)
        self.lib.rmuc_v10_get_scripted_acts(
            self.ptr,
            int(for_team),
            st.ctypes.data_as(ctypes.POINTER(ctypes.c_int32)),
            out.ctypes.data_as(ctypes.POINTER(ctypes.c_int32)),
        )
        return out

    def get_robot_states(self, env_idx: int = 0) -> np.ndarray:
        out = np.zeros((6, 8), dtype=np.float32)
        self.lib.rmuc_v10_get_robot_states(self.ptr, int(env_idx), out.ctypes.data_as(ctypes.POINTER(ctypes.c_float)))
        return out

    def force_robot(self, env_idx: int, r_idx: int, cell: int, hp: float, turret_yaw: float = 0.0, hold_s: float = 0.0) -> None:
        self.lib.rmuc_v10_force_robot_cell_hp(
            self.ptr, int(env_idx), int(r_idx), int(cell), float(hp), float(turret_yaw), float(hold_s)
        )
