// Ultra-fast OpenMP Vectorized 3v3 Spatial RMUC 2027 Engine (v11.1)
// Exact 28x15 (1.0m) walkable grid + symmetric Godot 3D-raycast LOS + single-turret yaw/pre-aim +
// 20Hz burst + official slow Burst-Priority cooling + Virtual Heavy Tech Core Lv.1-4 +
// Infantry Lv.1-10 (Power + Burst Priority) + Wheel-Leg 1.20s spin-down trap + 4-wheel move-and-spin!

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#ifdef _WIN32
#include <filesystem>
#endif
#include <vector>

#ifdef _OPENMP
#include <omp.h>
#endif

namespace rmuc_v10 {

constexpr int W = 28;
constexpr int H = 15;
constexpr int N = W * H; // 420
constexpr int NUM_ROBOTS = 6; // 0..2 Red [sentry, leg_1, tunnel_1], 3..5 Blue [sentry, leg_1, tunnel_1]
constexpr int OBS_CH = 24; // v11.2: +ch22 infantry_voice_callout (Leg<->Tun ONLY), +ch23 own_half_radar & info_wave!
constexpr int OBS_VEC = 108; // v13.1: +vc[96..103] Comeback/0x020B/IW + vc[104..107] Sentry stance_cd & transit/retreat/near-vis context!
constexpr int CRITIC_VEC = 120; // v13.0: +critic[104..119] full CTDE Radar-Vuln & Dart ground truth
constexpr int EP_STATS_DIM = 18; // v11.4: +[16] dmg_dealt_r, +[17] dmg_taken_r for Fight-vs-Macro Scorecard
constexpr double kPi = 3.14159265358979323846;

// Official RMUC 2027 V1.0.0 Tables (Sec 5.5.1/5.5.2 Power+Burst Infantry & Virtual Heavy Tech Core)
constexpr float kXpThresh[10] = {0.0f, 550.0f, 1100.0f, 1650.0f, 2200.0f, 2750.0f, 3300.0f, 3850.0f, 4400.0f, 5000.0f};
constexpr int   kLevelCapByTc[5] = {5, 5, 7, 10, 10};
constexpr float kInfPowerHp[10] = {150.0f, 175.0f, 200.0f, 225.0f, 250.0f, 275.0f, 300.0f, 325.0f, 350.0f, 400.0f};
constexpr float kInfPowerW[10] = {60.0f, 65.0f, 70.0f, 75.0f, 80.0f, 85.0f, 90.0f, 95.0f, 100.0f, 100.0f};
constexpr float kInfBurstCool[10] = {5.0f, 7.0f, 9.0f, 11.0f, 12.0f, 13.0f, 14.0f, 16.0f, 18.0f, 20.0f};
constexpr float kInfBurstHeatLim[10] = {170.0f, 180.0f, 190.0f, 200.0f, 210.0f, 220.0f, 230.0f, 240.0f, 250.0f, 260.0f};
constexpr float kTcUnlock[4] = {0.0f, 60.0f, 120.0f, 180.0f};
constexpr float kTcBaseTime[4] = {14.0f, 22.0f, 32.0f, 42.0f};
constexpr float kTcBaseFail[4] = {0.08f, 0.16f, 0.28f, 0.42f};
constexpr float kTcIncStep[4] = {40.0f, 20.0f, 20.0f, 40.0f};
constexpr float kTcDefBonus[5] = {0.0f, 0.0f, 0.0f, 0.25f, 0.50f};

// Zone bitflags matching build_spatial_grid_tables.py
constexpr uint16_t Z_RED_SUP     = 1u << 0;
constexpr uint16_t Z_BLUE_SUP    = 1u << 1;
constexpr uint16_t Z_RED_BASE    = 1u << 2;
constexpr uint16_t Z_BLUE_BASE   = 1u << 3;
constexpr uint16_t Z_RED_FORT    = 1u << 4;
constexpr uint16_t Z_BLUE_FORT   = 1u << 5;
constexpr uint16_t Z_RED_OUT     = 1u << 6;
constexpr uint16_t Z_BLUE_OUT    = 1u << 7;
constexpr uint16_t Z_RED_CBUFF   = 1u << 8;
constexpr uint16_t Z_BLUE_CBUFF  = 1u << 9;
constexpr uint16_t Z_RED_VANT    = 1u << 10;
constexpr uint16_t Z_BLUE_VANT   = 1u << 11;
constexpr uint16_t Z_HIGHLAND    = 1u << 12;
constexpr uint16_t Z_PORTAL      = 1u << 13;

inline int mirror_cell(int c) { return (N - 1) - c; }

inline float wrap_angle(float a) {
  while (a > static_cast<float>(kPi)) a -= static_cast<float>(2.0 * kPi);
  while (a < -static_cast<float>(kPi)) a += static_cast<float>(2.0 * kPi);
  return a;
}

struct XorShift64 {
  uint64_t s = 88172645463325252ULL;
  void seed(uint64_t v) { s = v ? v : 0x9E3779B97F4A7C15ULL; }
  uint64_t next_u64() {
    uint64_t x = s;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    s = x;
    return x;
  }
  float uniform(float lo = 0.0f, float hi = 1.0f) {
    float u = static_cast<float>((next_u64() >> 11) * (1.0 / 9007199254740992.0));
    return lo + (hi - lo) * u;
  }
  int randint(int lo, int hi_excl) {
    if (hi_excl <= lo) return lo;
    return lo + static_cast<int>(next_u64() % static_cast<uint64_t>(hi_excl - lo));
  }
};

struct SpatialMapData {
  bool loaded = false;
  float snapped[N][3];
  uint8_t walk_tun[N];
  uint8_t walk_leg[N];
  uint16_t zone_bits[N];
  float cover_density[N];
  uint8_t los[N * N];
  float dist_tun[N * N];
  int16_t next_tun[N * N];
  uint8_t flag_tun[N * N];
  float dist_leg[N * N];
  int16_t next_leg[N * N];
  uint8_t flag_leg[N * N];
  uint8_t los_red_out[N];
  uint8_t los_blue_out[N];
  uint8_t los_red_base[N];
  uint8_t los_blue_base[N];

  // Cached lists of legal cells for fast random spawns & scripted fallback
  std::vector<int> red_tun_cells, red_leg_cells;
  std::vector<int> mid_tun_cells, mid_leg_cells;
  std::vector<int> zone_cells[12]; // indexed by bit 0..11

  bool load(const char* path) {
#ifdef _WIN32
    std::ifstream f(std::filesystem::u8path(path), std::ios::binary);
#else
    std::ifstream f(path, std::ios::binary);
#endif
    if (!f) return false;
    char magic[4];
    int32_t w = 0, h = 0, n = 0;
    f.read(magic, 4);
    f.read(reinterpret_cast<char*>(&w), 4);
    f.read(reinterpret_cast<char*>(&h), 4);
    f.read(reinterpret_cast<char*>(&n), 4);
    if (!f || std::memcmp(magic, "RM10", 4) != 0 || w != W || h != H || n != N) return false;

    f.read(reinterpret_cast<char*>(snapped), sizeof(snapped));
    f.read(reinterpret_cast<char*>(walk_tun), sizeof(walk_tun));
    f.read(reinterpret_cast<char*>(walk_leg), sizeof(walk_leg));
    f.read(reinterpret_cast<char*>(zone_bits), sizeof(zone_bits));
    f.read(reinterpret_cast<char*>(cover_density), sizeof(cover_density));
    f.read(reinterpret_cast<char*>(los), sizeof(los));
    f.read(reinterpret_cast<char*>(dist_tun), sizeof(dist_tun));
    f.read(reinterpret_cast<char*>(next_tun), sizeof(next_tun));
    f.read(reinterpret_cast<char*>(flag_tun), sizeof(flag_tun));
    f.read(reinterpret_cast<char*>(dist_leg), sizeof(dist_leg));
    f.read(reinterpret_cast<char*>(next_leg), sizeof(next_leg));
    f.read(reinterpret_cast<char*>(flag_leg), sizeof(flag_leg));
    f.read(reinterpret_cast<char*>(los_red_out), sizeof(los_red_out));
    f.read(reinterpret_cast<char*>(los_blue_out), sizeof(los_blue_out));
    f.read(reinterpret_cast<char*>(los_red_base), sizeof(los_red_base));
    f.read(reinterpret_cast<char*>(los_blue_base), sizeof(los_blue_base));
    if (!f) return false;

    red_tun_cells.clear();
    red_leg_cells.clear();
    mid_tun_cells.clear();
    mid_leg_cells.clear();
    for (int b = 0; b < 12; ++b) zone_cells[b].clear();
    for (int i = 0; i < N; ++i) {
      if (walk_tun[i] && !(zone_bits[i] & Z_BLUE_SUP)) red_tun_cells.push_back(i);
      if (walk_leg[i] && !(zone_bits[i] & Z_BLUE_SUP)) red_leg_cells.push_back(i);
      float x = snapped[i][0];
      if (x >= 7.0f && x <= 21.0f) {
        if (walk_tun[i]) mid_tun_cells.push_back(i);
        if (walk_leg[i]) mid_leg_cells.push_back(i);
      }
      for (int b = 0; b < 12; ++b) {
        if ((zone_bits[i] & (1u << b)) && walk_tun[i]) zone_cells[b].push_back(i);
      }
    }
    loaded = true;
    return true;
  }

  inline bool has_los(int a, int b) const {
    return los[a * N + b] != 0;
  }
  inline float path_dist(int a, int b, bool is_leg) const {
    return is_leg ? dist_leg[a * N + b] : dist_tun[a * N + b];
  }
  inline int next_hop(int a, int b, bool is_leg) const {
    return is_leg ? static_cast<int>(next_leg[a * N + b]) : static_cast<int>(next_tun[a * N + b]);
  }
  inline uint8_t hop_flag(int a, int b, bool is_leg) const {
    return is_leg ? flag_leg[a * N + b] : flag_tun[a * N + b];
  }
};

static SpatialMapData g_map;

struct Robot {
  int team = 0;       // 0=red, 1=blue
  int slot = 0;       // 0=sentry, 1=leg_1, 2=tunnel_1
  bool is_leg = false;
  bool can_crawl = true;
  bool can_move_spin = true;

  int cell = 0;
  int target_cell = 0;
  float x = 0.0f, y = 0.0f, z = 0.0f;
  float turret_yaw = 0.0f;
  float aim_settle = 0.55f; // ramps 0.55 -> 1.0 when locked on target
  int locked_enemy = -1;

  float hp = 150.0f, max_hp = 150.0f;
  float base_speed = 2.85f;
  float base_speed_lv1 = 2.85f;
  float dps_robot = 48.0f, dps_struct = 28.0f;
  float ammo = 0.0f, ammo_max = 250.0f, ammo_per_s = 2.8f;
  float heat = 0.0f, heat_limit = 200.0f, cooling = 5.0f;
  int level = 1;
  float xp = 0.0f;
  float free_ammo_bank = 0.0f;
  int free_ammo_grants = 0;

  bool alive = true;
  bool weakened = false;
  float weakened_invuln_elapsed = 0.0f;
  float respawn_timer = 0.0f;
  float death_time_s = -999.0f;
  float invuln_timer = 0.0f;
  float buyback_boost = 0.0f;
  float buyback_gun_lock = 0.0f; // Official RMUC 2027 Table 5-7: 3s buyback invuln cannot shoot
  int buyback_count = 0;
  float remote_heal_cd = 0.0f;
  int remote_heal_uses = 0;

  int stance = 0; // 0:mobile, 1:attack, 2:defense, 3:enh_mobile, 4:enh_attack, 5:enh_defense
  float stance_cd = 0.0f;
  float enh_budget[3] = {15.0f, 15.0f, 15.0f};
  float normal_stance_used[3] = {0.0f, 0.0f, 0.0f}; // Official Table 5-28: 180s cumulative decay
  int fire_intent = 0; // 0:combat, 1:siege, 2:interact

  float tunnel_cool_timer = 0.0f;
  float cross_def_timer = 0.0f;
  bool cross_combo = false;
  uint16_t active_zones = 0;
  float zone_grace[12] = {};
  float breach_s = 0.0f, breach_pause = 0.0f;
  float mark = 0.0f, mark_delta = 0.0f;
  unsigned crossing_types = 0, first_rewards = 0;
  float road_ready = 0.0f, card_time = -100.0f, hop_start = -1.0f;
  int card_origin = -1;
  bool is_moving = false;
  float hold_time_s = 0.0f;
  float time_since_combat = 99.0f;
  int steps_since_target_change = 0;

  // v11.0: Real spin-top physics, Wheel-Leg 1.20s spin-down lockout, kinematics & incoming burst
  bool is_spinning = false;
  float spin_down_timer = 0.0f;       // Wheel-Leg 1.20s static transition lockout
  float spindown_recent_timer = 0.0f; // 0.80s post-spindown tracking window for ep_spindown_deaths_r
  float prev_x = 0.0f, prev_y = 0.0f;
  float vx = 0.0f, vy = 0.0f;
  float recent_dmg_2s = 0.0f;         // Decays exp(-dt / 2.0f), incremented on real incoming HP damage

  // Per-robot own optical memory (ZERO radar / ZERO teammate visual sharing!)
  float mem_x[3] = {0, 0, 0};
  float mem_y[3] = {0, 0, 0};
  float mem_vx[3] = {0, 0, 0};
  float mem_vy[3] = {0, 0, 0};
  int mem_cell[3] = {-1, -1, -1};
  float mem_age[3] = {99.0f, 99.0f, 99.0f};
  float mem_hp[3] = {1.0f, 1.0f, 1.0f};
  bool mem_spinning[3] = {false, false, false};
  bool mem_spindown[3] = {false, false, false};
  bool vis_now[3] = {false, false, false};

  // Cumulative episode stats
  int kills = 0, deaths = 0;
  float dmg_dealt_robots = 0.0f, dmg_taken_robots = 0.0f;
  float dmg_dealt_struct = 0.0f;
  int outposts_destroyed = 0;
  int fortress_breaches = 0;
  int low_hp_retreats_healed = 0;
  bool was_low_hp = false;
};

struct TeamState {
  float gold = 800.0f;
  float ammo_17mm_bought = 0.0f; // Official RMUC 2027: 1,000-rd team-wide 17mm gold buy cap
  float control = 0.0f;
  float outpost_hp = 1000.0f;
  float base_hp = 10000.0f;
  float base_min_hp = 10000.0f;
  bool base_armor_open = false;
  float fortress_breach_prog = 0.0f;
  int defending_slot = -1, central_team = -1;
  bool out_temp = false, base_temp = false;
  int post_owner = -1; // -1 denotes the original side until the first rebuild.
  float attack_damage = 0.0f;
  float post_disabled = 0.0f, base_disabled = 0.0f;
  int base_dart_hits = 0;
  float fortress_reserve_used = 0.0f;

  // Territories owned by team (0=red, 1=blue):
  // out_owner[t]: who controls team t's outpost territory
  // base_owner[t]: who controls team t's base territory
  int out_owner = 0;
  float out_cap_prog = 0.0f;
  int base_owner = 0;
  float base_cap_prog = 0.0f;

  float aim_skill = 1.0f;          // Replaces narrow dps_scale (wide asymmetric aim randomization!)
  float speed_scale = 1.0f;
  float range_floor = 0.52f;
  bool radar_on = false;           // v11.2: Own-Half Visual Radar Station online (ego_x <= 15.0m)!
  float radar_coverage = 0.0f;     // 0.0 offline, 0.55 weak, 0.80 medium, 0.95 strong
  float radar_noise_std = 0.65f;   // meters position noise on own-half visual radar
  int radar_own_half_cell[3] = {-1, -1, -1};
  float radar_own_half_age[3] = {99.0f, 99.0f, 99.0f};
  float info_wave_decode_prob = 0.0f; // Sec 5.7.4 Info Wave ('解析波'): 0.0 none, 0.45 intermittent, 0.92 stable
  float info_wave_last_t = -99.0f;    // Fresh if (t - info_wave_last_t) <= 4.5s
  float info_wave_sample_accum = 0.0f;
  float incoming_dps_ema = 0.0f;   // 100% legal own-team incoming damage rate while exposed (EMA tau=12s)
  float danger_map[N] = {0};       // 100% legal own-team incoming-damage spatial heatmap (decays exp(-dt/15s))

  // v11.1: Off-field Virtual Heavy / Engineer Tech Core Exchange (correlated Strong vs Weak tiers!)
  int tech_core_level = 0;         // 0..4
  int tech_core_cap_level = 2;     // 0..4 max capability of this team's virtual Heavy
  float tech_core_time_mult = 1.0f;// <1.0 fast strong Heavy, >1.0 slow weak Heavy
  float tech_core_fail_scale = 1.0f;
  float tech_core_attempt_jitter = 1.0f; // Re-sampled every attempt for realistic speed fluctuation
  float tech_core_progress_s = 0.0f;
  float tech_core_cooldown_s = 8.0f;
  float tech_core_income_per_10s = 0.0f;
  float tech_core_income_timer_s = 0.0f;

  // v13.0: Official Radar Double Vulnerability ('双倍易伤') & Dart System ('飞镖系统')
  bool radar_vuln_enabled = false;
  float radar_mark_prog = 0.0f;
  int radar_dbl_charges = 0;
  int radar_dbl_total_earned = 0;
  float radar_dbl_active_s = 0.0f;

  bool dart_enabled = false;
  bool dart_direct_base = false;   // v15.5: 20% randomized teams target Base directly even while Outpost stands!
  float dart_accuracy = 0.0f;
  int dart_ammo_rem = 0;
  int dart_cur_win = -1;
  float dart_win_start[2] = {65.0f, 255.0f};
  float dart_win_dur = 30.0f;
  int dart_salvo_fired = 0;
  float dart_fire_cd = 0.0f;
  float recent_dart_hit_s = 0.0f;

  // v15.5: Official RMUC 2027 Small/Large Energy Mechanism (Rune) Domain Randomization (0%..90% team skill!)
  float rune_skill = 0.0f;
  float rune_buff_s = 0.0f;
  int rune_buff_type = 0;          // 0=none, 1=small (+25% def), 2=large (2x atk, 2x cool, +25% def)
  float rune_attack = 1.0f, rune_cooling = 1.0f, rune_defense = 0.25f, bonus_xp = 0.0f;
  int rune_last_win = -1;
  float rune_try_delay = 10.0f;
  // v15.6: Dual-Pitch Tunnel Wheel-Leg Domain Randomization (jumps slopes/steps AND crawls <260mm tunnels!)
  bool has_dual_pitch_leg = false;
};

struct MatchEnv {
  XorShift64 rng;
  int mode = 0;         // 0=skirmish (35s), 1=full_match (420s)
  int skirmish_sub = 0; // 0=3v3 equal, 1=3v2/2v3, 2=low-hp retreat/reengage
  float t = 0.0f;
  float duration_s = 35.0f;
  int last_min_grant = 0;
  bool done = false;
  int winner = -1; // -1=draw, 0=red, 1=blue

  Robot rob[NUM_ROBOTS];
  TeamState team[2];

  // Blue scripted fallback style (-1 = external RL policy controls Blue!)
  int blue_script_style = 0;
  bool pure_win_reward = false; // true => 100% pure official terminal +-1 win/loss, ZERO dense shaping!
  // Eval aim override (pinned in reset() when active; negative value disables override)
  bool eval_aim_override_active = false;
  float eval_red_aim = 1.0f;
  float eval_blue_aim = 1.0f;
  // v13.0 eval overrides: -1 = domain-randomized, 0 = force OFF, 1 = force ON (strong)
  int eval_radar_vuln_mode = -1;
  int eval_dart_mode = -1;
  // v13.1 endgame curriculum: 0.0 = off (standard eval), >0 = prob of Comeback/Snowball midgame start
  float endgame_curriculum_prob = 0.0f;
  int eval_scenario_override = -1; // -1 = normal/random, 1/13 = L3 Hard Comeback, 11 = L1 Light, 12 = L2 Med, 2 = Snowball
  bool use_pos_stance_ctrl = true; // v14.3: Position-Aware Legal Sentry 6-Stance Controller (default ON)

  // Step diagnostics for quantitative auditing
  float step_crossfire_shots_r = 0.0f;
  float step_multi_shots_r = 0.0f;
  float step_bodyblock_shots_r = 0.0f;
  float step_preaim_shots_r = 0.0f;
  float step_spread_sum_r = 0.0f;
  int step_spread_cnt = 0;

  // Episode diagnostics (accumulated over episode)
  float ep_crossfire_shots_r = 0.0f;
  float ep_multi_shots_r = 0.0f;
  float ep_bodyblock_shots_r = 0.0f;
  float ep_spread_sum_r = 0.0f;
  int ep_spread_cnt = 0;
  int ep_low_hp_heals_r = 0;
  int ep_kills_r = 0, ep_kills_b = 0;
  int ep_pursuit_kills_r = 0;
  int ep_spindown_deaths_r = 0;
  int ep_buybacks_r = 0;
  int ep_remote_heals_r = 0;
  int ep_outpost_kills_r = 0;
  float ep_visitation_r[N]; // normalized spatial visitation for Red squad (novelty/diversity!)

  void apply_infantry_level_stats(Robot& r, bool grant_hp_delta) {
    if (r.slot == 0) return;
    int idx = std::clamp(r.level - 1, 0, 9);
    float new_max_hp = kInfPowerHp[idx];
    if (grant_hp_delta && new_max_hp > r.max_hp && r.alive) {
      r.hp = std::min(new_max_hp, r.hp + (new_max_hp - r.max_hp));
    }
    r.max_hp = new_max_hp;
    float pw = kInfPowerW[idx];
    // Power Priority (60W -> 100W): agile at Lv.1, blazing fast at Lv.9-10!
    float p_frac = std::clamp((pw - 60.0f) / 40.0f, 0.0f, 1.0f);
    r.base_speed = r.base_speed_lv1 * (1.0f + 0.24f * p_frac);
    // Burst Priority (Table 5-18): generous burst heat pool + real slow cooling (5 -> 20 /s)!
    r.cooling = kInfBurstCool[idx];
    r.heat_limit = kInfBurstHeatLim[idx];
  }

  void sync_infantry_level(Robot& r, bool grant_hp_delta = true) {
    if (r.slot == 0) return;
    int tc_lvl = std::clamp(team[r.team].tech_core_level, 0, 4);
    int cap = kLevelCapByTc[tc_lvl];
    int old_lvl = r.level;
    while (r.level < cap && r.level < 10 && r.xp >= kXpThresh[r.level]) {
      r.level += 1;
    }
    if (r.level != old_lvl) {
      apply_infantry_level_stats(r, grant_hp_delta);
    }
  }

  void grant_infantry_xp(Robot& r, float raw_xp) {
    if (r.slot == 0 || raw_xp <= 0.0f) return;
    auto& ts = team[r.team];
    const int cap = kLevelCapByTc[std::clamp(ts.tech_core_level, 0, 4)];
    if (r.level >= cap) return;
    const float ceiling = kXpThresh[cap - 1];
    const float extra = std::min({raw_xp, ts.bonus_xp, std::max(0.0f, ceiling - r.xp - raw_xp)});
    ts.bonus_xp -= extra;
    r.xp = std::min(ceiling, r.xp + raw_xp + extra);
    sync_infantry_level(r, true);
  }

  void award_crossing(Robot& r, unsigned kind) {
    // 1: crawl, 2: vault, 4: highland, 8: road, 16: vantage.
    if (r.weakened || !r.alive || (kind == 8 && t < r.road_ready)) return;
    unsigned reward = kind == 2 ? 1 : kind;
    if (!(r.first_rewards & reward)) {
      r.first_rewards |= reward;
      grant_infantry_xp(r, 300.0f);
    }
    if (kind == 16) return;
    if (kind == 8) r.road_ready = t + 15;
    if (kind == 1) r.tunnel_cool_timer = 120;
    else r.cross_def_timer = std::max(r.cross_def_timer, kind == 8 ? 5.0f : 30.0f);
    r.crossing_types |= kind;
    if (r.tunnel_cool_timer > 0) r.crossing_types |= 1;
    r.cross_combo = r.cross_def_timer > 0 && (r.crossing_types & (r.crossing_types - 1));
  }

  void cross_hop(Robot& r, int next, bool leg) {
    // The 28 x 15 training graph compresses the two outer portals to single
    // edges. The highway portal has a distinct middle cell. A flagged leg
    // edge on its own can be an ordinary step, not a tunnel.
    const int src = r.cell;
    const float start = r.hop_start < 0 ? t : r.hop_start;
    r.hop_start = -1;
    if (r.weakened || !r.alive) { r.card_origin = -1; return; }
    for (int flip = 0; flip < 2; ++flip) {
      const int a = flip ? mirror_cell(src) : src;
      const int b = flip ? mirror_cell(next) : next;
      const int ax = a/H, ay = a%H, bx = b/H, by = b%H;
      const bool portal_end = a == 136 || a == 138;
      if (portal_end && b == 137) { r.card_origin = src; r.card_time = start; return; }
      if (a == 137 && (b == 136 || b == 138)) {
        if (r.card_origin >= 0 && r.card_origin != next && t - r.card_time <= 3.0001f)
          award_crossing(r, leg ? 2 : 1);
        r.card_origin = -1;
        return;
      }
      if (((a == 195 && b == 210) || (a == 210 && b == 195) ||
           (a == 211 && b == 226) || (a == 226 && b == 211) ||
           (leg && ((a == 136 && b == 138) || (a == 138 && b == 136)))) && t-start <= 3.0001f) {
        award_crossing(r, leg ? 2 : 1); r.card_origin = -1; return;
      }
      if (ax == 8 && ay == 2 && bx == 8 && by == 1 && t-start <= 3.0001f) {
        award_crossing(r, 8); r.card_origin = -1; return;
      }
      if (ax == 8 && ay >= 6 && ay <= 8 && bx >= 9 && bx <= 11 && by >= 6 && by <= 8) {
        r.card_origin = src; r.card_time = start;
      }
      if (r.card_origin >= 0 && bx >= 9 && bx <= 11 && by >= 6 && by <= 8) {
        int origin = flip ? mirror_cell(r.card_origin) : r.card_origin;
        if (origin/H != 8) continue;
        if (bx == 9) return;
        if (t-r.card_time <= 5.0001f) award_crossing(r, 4);
        r.card_origin = -1;
        return;
      }
    }
    r.card_origin = -1;
  }

  void init_virtual_heavy(TeamState& ts) {
    // Correlated Strong vs Weak team Virtual Heavy tiers:
    // Strong teams exchange BOTH faster & higher cap & lower fail rate; weak teams slow + low cap + higher fail!
    float u = rng.uniform();
    if (u < 0.10f) {
      // Tier 0: No Heavy / offline
      ts.tech_core_cap_level = 0;
      ts.tech_core_time_mult = 1.60f;
      ts.tech_core_fail_scale = 1.50f;
    } else if (u < 0.35f) {
      // Tier 1: Weak team (slow, Lv.1-2 cap, higher fail rate)
      ts.tech_core_cap_level = (rng.uniform() < 0.60f) ? 1 : 2;
      ts.tech_core_time_mult = rng.uniform(1.25f, 1.65f);
      ts.tech_core_fail_scale = rng.uniform(1.15f, 1.50f);
    } else if (u < 0.70f) {
      // Tier 2: Normal mid-tier team (Lv.2-3 cap)
      ts.tech_core_cap_level = (rng.uniform() < 0.50f) ? 2 : 3;
      ts.tech_core_time_mult = rng.uniform(0.95f, 1.25f);
      ts.tech_core_fail_scale = rng.uniform(0.85f, 1.15f);
    } else {
      // Tier 3: Strong pro team (fast, Lv.3-4 cap, reliable!)
      ts.tech_core_cap_level = (rng.uniform() < 0.45f) ? 3 : 4;
      ts.tech_core_time_mult = rng.uniform(0.58f, 0.85f);
      ts.tech_core_fail_scale = rng.uniform(0.45f, 0.75f);
    }
    ts.tech_core_level = 0;
    ts.tech_core_progress_s = 0.0f;
    ts.tech_core_cooldown_s = rng.uniform(6.0f, 12.0f); // Initial roll-out & assembly travel
    ts.tech_core_attempt_jitter = rng.uniform(0.85f, 1.18f);
    ts.tech_core_income_per_10s = 0.0f;
    ts.tech_core_income_timer_s = 0.0f;
  }

  void init_robot(int idx, int t_id, int slot_id, int spawn_cell, bool skirmish_ammo) {
    Robot& r = rob[idx];
    r = Robot{};
    r.team = t_id;
    r.slot = slot_id;
    if (slot_id == 0) {
      r.is_leg = false; r.can_crawl = true; r.can_move_spin = true;
      r.level = 10; r.xp = 0.0f;
      r.max_hp = 400.0f; r.base_speed = 2.65f; r.base_speed_lv1 = 2.65f;
      r.dps_robot = 58.0f; r.dps_struct = 36.0f;
      r.ammo_max = 500.0f; r.ammo_per_s = 3.4f;
      r.heat_limit = 260.0f; r.cooling = 30.0f;
      r.ammo = skirmish_ammo ? 260.0f : 300.0f;
    } else if (slot_id == 1) {
      // Unified Power Priority + Burst Priority Wheel-Leg Infantry (Lv.1 start: 150HP, 60W, 200 heat, 5/s cooling!)
      // v15.6: Dual-Pitch Tunnel Wheel-Leg variant can BOTH jump slopes/steps AND crawl <260mm tunnels!
      r.is_leg = true; r.can_crawl = team[t_id].has_dual_pitch_leg; r.can_move_spin = false;
      r.level = 1; r.xp = 0.0f;
      r.base_speed_lv1 = 2.95f;
      r.ammo_max = 250.0f; r.ammo_per_s = 2.8f;
      apply_infantry_level_stats(r, false);
      r.ammo = skirmish_ammo ? 180.0f : 0.0f;
    } else {
      // Unified Power Priority + Burst Priority Tunnel Infantry (Lv.1 start: 150HP, 60W, 200 heat, 5/s cooling!)
      r.is_leg = false; r.can_crawl = true; r.can_move_spin = true;
      r.level = 1; r.xp = 0.0f;
      r.base_speed_lv1 = 2.70f;
      r.ammo_max = 250.0f; r.ammo_per_s = 2.9f;
      apply_infantry_level_stats(r, false);
      r.ammo = skirmish_ammo ? 180.0f : 0.0f;
    }
    r.hp = r.max_hp;
    r.cell = spawn_cell;
    r.target_cell = spawn_cell;
    r.x = g_map.snapped[spawn_cell][0];
    r.y = g_map.snapped[spawn_cell][1];
    r.z = g_map.snapped[spawn_cell][2];
    r.prev_x = r.x;
    r.prev_y = r.y;
    r.vx = 0.0f;
    r.vy = 0.0f;
    r.turret_yaw = (t_id == 0) ? 0.0f : static_cast<float>(kPi);
  }

  inline int nearest_walkable_cell(float wx, float wy, bool is_leg) const {
    int ix0 = std::clamp(static_cast<int>(std::floor(wx)), 0, W - 1);
    int iy0 = std::clamp(static_cast<int>(std::floor(wy)), 0, H - 1);
    int c0 = ix0 * H + iy0;
    if (is_leg ? (g_map.walk_leg[c0] != 0) : (g_map.walk_tun[c0] != 0)) return c0;
    int best_c = -1;
    float best_d2 = 1e9f;
    for (int dx = -2; dx <= 2; ++dx) {
      int ix = ix0 + dx;
      if (ix < 0 || ix >= W) continue;
      for (int dy = -2; dy <= 2; ++dy) {
        int iy = iy0 + dy;
        if (iy < 0 || iy >= H) continue;
        int c = ix * H + iy;
        if (is_leg ? !g_map.walk_leg[c] : !g_map.walk_tun[c]) continue;
        float ddx = g_map.snapped[c][0] - wx;
        float ddy = g_map.snapped[c][1] - wy;
        float d2 = ddx * ddx + ddy * ddy;
        if (d2 < best_d2) { best_d2 = d2; best_c = c; }
      }
    }
    return best_c;
  }

  int pick_spawn_in_box(int x0, int x1, int y0, int y1, bool is_leg, int avoid1 = -1, int avoid2 = -1) {
    int cands[128];
    int nc = 0;
    for (int ix = x0; ix <= x1 && ix < W; ++ix) {
      if (ix < 0) continue;
      for (int iy = y0; iy <= y1 && iy < H; ++iy) {
        if (iy < 0) continue;
        int c = ix * H + iy;
        if (is_leg ? !g_map.walk_leg[c] : !g_map.walk_tun[c]) continue;
        if (c == avoid1 || c == avoid2) continue;
        if (nc < 128) cands[nc++] = c;
      }
    }
    if (nc == 0) return is_leg ? (4 * H + 7) : (4 * H + 7);
    return cands[rng.randint(0, nc)];
  }

  void reset(int new_mode, uint64_t seed_val, int script_style = 0) {
    rng.seed(seed_val);
    mode = new_mode;
    blue_script_style = script_style;
    t = 0.0f;
    last_min_grant = 0;
    done = false;
    winner = -1;

    ep_crossfire_shots_r = ep_multi_shots_r = ep_bodyblock_shots_r = 0.0f;
    ep_spread_sum_r = 0.0f; ep_spread_cnt = 0;
    ep_low_hp_heals_r = 0; ep_kills_r = ep_kills_b = 0;
    ep_pursuit_kills_r = 0; ep_spindown_deaths_r = 0;
    ep_buybacks_r = 0; ep_remote_heals_r = 0; ep_outpost_kills_r = 0;
    std::memset(ep_visitation_r, 0, sizeof(ep_visitation_r));

    for (int ti = 0; ti < 2; ++ti) {
      team[ti] = TeamState{};
      team[ti].out_owner = ti;
      team[ti].base_owner = ti;
      if (eval_aim_override_active) {
        team[ti].aim_skill = (ti == 0) ? eval_red_aim : eval_blue_aim;
      } else {
        float u = rng.uniform();
        if (u < 0.25f) team[ti].aim_skill = rng.uniform(0.42f, 0.70f);       // Weak team
        else if (u < 0.65f) team[ti].aim_skill = rng.uniform(0.85f, 1.25f);  // Normal/strong team
        else team[ti].aim_skill = rng.uniform(1.30f, 1.75f);                 // Cracked 20Hz Pro team
      }
      team[ti].speed_scale = rng.uniform(0.92f, 1.10f);
      team[ti].range_floor = rng.uniform(0.45f, 0.65f);
      // v11.2: Official RMUC 2027 Own-Half Visual Radar + Sec 5.7.4 Info Wave ('解析波') domain randomization!
      float ur = rng.uniform();
      if (ur < 0.15f) {
        team[ti].radar_on = false; team[ti].radar_coverage = 0.0f; team[ti].radar_noise_std = 1.5f;
      } else if (ur < 0.40f) {
        team[ti].radar_on = true; team[ti].radar_coverage = 0.55f; team[ti].radar_noise_std = 1.10f;
      } else if (ur < 0.75f) {
        team[ti].radar_on = true; team[ti].radar_coverage = 0.80f; team[ti].radar_noise_std = 0.65f;
      } else {
        team[ti].radar_on = true; team[ti].radar_coverage = 0.95f; team[ti].radar_noise_std = 0.30f;
      }
      if (!team[ti].radar_on) {
        team[ti].info_wave_decode_prob = 0.0f;
      } else {
        float uiw = rng.uniform();
        if (uiw < 0.40f) team[ti].info_wave_decode_prob = 0.0f;       // None
        else if (uiw < 0.72f) team[ti].info_wave_decode_prob = 0.45f; // Intermittent
        else team[ti].info_wave_decode_prob = 0.92f;                  // Stable Pro Info Wave
      }
      team[ti].info_wave_last_t = -99.0f;
      team[ti].info_wave_sample_accum = 0.0f;
      for (int ek = 0; ek < 3; ++ek) {
        team[ti].radar_own_half_cell[ek] = -1;
        team[ti].radar_own_half_age[ek] = 99.0f;
      }
      team[ti].radar_vuln_enabled = team[ti].radar_on && eval_radar_vuln_mode != 0 &&
          (eval_radar_vuln_mode == 1 || rng.uniform() >= 0.22f);
      // v13.0/v15.5: Dart System ('飞镖系统') & Small/Large Rune ('能量机关') domain randomization (full match mode == 1)
      team[ti].dart_win_start[0] = rng.uniform(55.0f, 85.0f);
      team[ti].dart_win_start[1] = rng.uniform(247.0f, 285.0f);
      team[ti].dart_win_dur = 30.0f;
      team[ti].dart_direct_base = (rng.uniform() < 0.20f);
      team[ti].has_dual_pitch_leg = (rng.uniform() < 0.45f);
      team[ti].rune_buff_s = 0.0f;
      team[ti].rune_buff_type = 0;
      team[ti].rune_last_win = -1;
      team[ti].rune_try_delay = rng.uniform(7.0f, 18.0f);
      if (mode == 1) {
        float ur = rng.uniform();
        if (ur < 0.25f) team[ti].rune_skill = 0.0f;                   // Team never activates runes
        else if (ur < 0.62f) team[ti].rune_skill = rng.uniform(0.30f, 0.58f); // Intermittent rune team
        else team[ti].rune_skill = rng.uniform(0.68f, 0.92f);         // Pro fast-rune team
      } else {
        team[ti].rune_skill = 0.0f;
      }
      if (mode == 0 || eval_dart_mode == 0) {
        team[ti].dart_enabled = false;
        team[ti].dart_ammo_rem = 0;
        team[ti].dart_accuracy = 0.0f;
      } else if (eval_dart_mode == 1) {
        team[ti].dart_enabled = true;
        team[ti].dart_ammo_rem = 4;
        team[ti].dart_accuracy = 0.85f;
      } else {
        float ud = rng.uniform();
        if (ud < 0.30f) {
          team[ti].dart_enabled = false;
          team[ti].dart_ammo_rem = 0;
          team[ti].dart_accuracy = 0.0f;
        } else if (ud < 0.65f) {
          team[ti].dart_enabled = true;
          team[ti].dart_ammo_rem = 4;
          team[ti].dart_accuracy = rng.uniform(0.30f, 0.62f);
        } else {
          team[ti].dart_enabled = true;
          team[ti].dart_ammo_rem = 4;
          team[ti].dart_accuracy = rng.uniform(0.72f, 0.96f);
        }
      }
      init_virtual_heavy(team[ti]);
    }

    if (mode == 0) {
      // === SKIRMISH MODE (40s focused FPS teamfight & man-advantage snowball execution!) ===
      duration_s = 40.0f;
      skirmish_sub = rng.randint(0, 4);
      // Spawn Red and Blue across varied realistic battlegrounds (central highland, flanks, mid-lane)
      int theater = rng.randint(0, 4);
      int rx0, rx1, ry0, ry1;
      if (theater == 0) {        // Central Highland & South Ramp clash
        rx0 = 8; rx1 = 12; ry0 = 2; ry1 = 9;
      } else if (theater == 1) { // Midfield / North Flank clash
        rx0 = 7; rx1 = 12; ry0 = 6; ry1 = 13;
      } else if (theater == 2) { // Forward Outpost / Highway clash
        rx0 = 9; rx1 = 13; ry0 = 1; ry1 = 7;
      } else {                   // Full-arena staggered approach
        rx0 = 4; rx1 = 9; ry0 = 3; ry1 = 11;
      }
      int r0 = pick_spawn_in_box(rx0, rx1, ry0, ry1, false);
      int r1 = pick_spawn_in_box(rx0, rx1, ry0, ry1, true, r0);
      int r2 = pick_spawn_in_box(rx0, rx1, ry0, ry1, false, r0, r1);
      int b0 = mirror_cell(r0);
      int b1 = mirror_cell(r1);
      int b2 = mirror_cell(r2);
      // Add slight asymmetry to Blue spawn so skirmishes aren't purely mirrored!
      int bx0 = 27 - rx1, bx1 = 27 - rx0, by0 = 14 - ry1, by1 = 14 - ry0;
      if (rng.uniform() < 0.7f) {
        b0 = pick_spawn_in_box(bx0, bx1, by0, by1, false);
        b1 = pick_spawn_in_box(bx0, bx1, by0, by1, true, b0);
        b2 = pick_spawn_in_box(bx0, bx1, by0, by1, false, b0, b1);
      }

      init_robot(0, 0, 0, r0, true);
      init_robot(1, 0, 1, r1, true);
      init_robot(2, 0, 2, r2, true);
      init_robot(3, 1, 0, b0, true);
      init_robot(4, 1, 1, b1, true);
      init_robot(5, 1, 2, b2, true);
      // Randomize symmetric Skirmish Infantry level (Lv.1..6) so Skirmish trains across early/mid power curves!
      int sk_lvl = rng.randint(1, 7);
      for (int i = 0; i < NUM_ROBOTS; ++i) {
        if (rob[i].slot > 0) {
          rob[i].level = sk_lvl;
          rob[i].xp = kXpThresh[sk_lvl - 1];
          apply_infantry_level_stats(rob[i], false);
          rob[i].hp = rob[i].max_hp;
        }
      }

      // Sub-mode 1: 3v2 or 2v3 powerplay; Sub-mode 2: 3v1 or 1v3 ruthless wipe drill; Sub-mode 3: Low-HP survival!
      if (skirmish_sub == 1) {
        int dead_idx = (rng.uniform() < 0.55f) ? rng.randint(3, 6) : rng.randint(0, 3);
        rob[dead_idx].alive = false;
        rob[dead_idx].hp = 0.0f;
        rob[dead_idx].death_time_s = 0.0f;
        rob[dead_idx].respawn_timer = 999.0f;
      } else if (skirmish_sub == 2) {
        int loser_side = (rng.uniform() < 0.60f) ? 1 : 0;
        int surv = rng.randint(0, 3);
        for (int k = 0; k < 3; ++k) {
          if (k == surv) continue;
          int di = loser_side * 3 + k;
          rob[di].alive = false;
          rob[di].hp = 0.0f;
          rob[di].death_time_s = 0.0f;
          rob[di].respawn_timer = 999.0f;
        }
      } else if (skirmish_sub == 3) {
        // Sub-mode 3: Low-HP survival / retreat-to-heal-and-reengage drill!
        for (int s = 1; s <= 2; ++s) {
          if (rng.uniform() < 0.65f) {
            rob[s].hp = rob[s].max_hp * rng.uniform(0.24f, 0.45f);
            rob[s].was_low_hp = true;
          }
          if (rng.uniform() < 0.65f) {
            rob[3 + s].hp = rob[3 + s].max_hp * rng.uniform(0.24f, 0.45f);
            rob[3 + s].was_low_hp = true;
          }
        }
      }
      // Give initial coarse memory of opposing theater so skirmishes engage briskly!
      for (int i = 0; i < NUM_ROBOTS; ++i) {
        int opp_base = (rob[i].team == 0) ? 3 : 0;
        for (int k = 0; k < 3; ++k) {
          const Robot& e = rob[opp_base + k];
          if (e.alive) {
            rob[i].mem_x[k] = e.x; rob[i].mem_y[k] = e.y;
            rob[i].mem_cell[k] = e.cell;
            rob[i].mem_age[k] = 2.5f;
            rob[i].mem_hp[k] = e.hp / e.max_hp;
          }
        }
      }
    } else {
      // === FULL RMUC 2027 MATCH MODE (420s official rules!) ===
      duration_s = 420.0f;
      skirmish_sub = 0;
      int r_sen = 2 * H + 1;   // near R_SUPPLY (2.5, 1.5)
      int r_leg = 4 * H + 8;   // near R_BASE north (4.5, 8.5)
      int r_tun = 4 * H + 6;   // near R_BASE south (4.5, 6.5)
      init_robot(0, 0, 0, r_sen, false);
      init_robot(1, 0, 1, r_leg, false);
      init_robot(2, 0, 2, r_tun, false);
      init_robot(3, 1, 0, mirror_cell(r_sen), false);
      init_robot(4, 1, 1, mirror_cell(r_leg), false);
      init_robot(5, 1, 2, mirror_cell(r_tun), false);

      // 20% midgame tempo snapshot curriculum (advantage snowball or comeback!)
      if (rng.uniform() < 0.20f) {
        t = rng.uniform(75.0f, 220.0f);
        last_min_grant = static_cast<int>(t / 60.0f);
        // Set realistic Tech Core levels & cumulative /10s income for midgame elapsed time
        for (int ti = 0; ti < 2; ++ti) {
          int max_unl = 0;
          for (int lv = 0; lv < 4; ++lv) {
            if (t >= kTcUnlock[lv] + 18.0f) max_unl = lv + 1;
          }
          int cap_now = std::min(team[ti].tech_core_cap_level, max_unl);
          team[ti].tech_core_level = (cap_now > 0) ? rng.randint(std::max(0, cap_now - 1), cap_now + 1) : 0;
          float inc = 0.0f;
          for (int lv = 0; lv < team[ti].tech_core_level; ++lv) inc += kTcIncStep[lv];
          team[ti].tech_core_income_per_10s = inc;
          team[ti].tech_core_cooldown_s = rng.uniform(0.0f, 15.0f);
        }
        bool red_adv = (rng.uniform() < 0.5f);
        int adv = red_adv ? 0 : 1;
        int dis = 1 - adv;
        team[adv].control = rng.uniform(45.0f, 140.0f);
        team[dis].control = rng.uniform(0.0f, 35.0f);
        team[dis].outpost_hp = (rng.uniform() < 0.7f) ? 0.0f : rng.uniform(200.0f, 650.0f);
        if (team[dis].outpost_hp <= 0.0f) team[dis].out_owner = adv;
        // Pre-buy ammo & assign realistic midgame Infantry levels for snapshot
        for (int i = 0; i < NUM_ROBOTS; ++i) {
          if (rob[i].slot > 0) {
            rob[i].ammo = rng.uniform(80.0f, 180.0f);
            int lcap = kLevelCapByTc[std::clamp(team[rob[i].team].tech_core_level, 0, 4)];
            int est_lvl = std::clamp(1 + static_cast<int>(t / 45.0f) + rng.randint(0, 2), 1, lcap);
            rob[i].level = est_lvl;
            rob[i].xp = kXpThresh[est_lvl - 1] + rng.uniform(0.0f, 400.0f);
            apply_infantry_level_stats(rob[i], false);
            rob[i].hp = rob[i].max_hp;
          }
          int spawn_c = pick_spawn_in_box(
              (rob[i].team == 0) ? 5 : 15, (rob[i].team == 0) ? 13 : 22,
              2, 12, rob[i].is_leg);
          rob[i].cell = rob[i].target_cell = spawn_c;
          rob[i].x = g_map.snapped[spawn_c][0];
          rob[i].y = g_map.snapped[spawn_c][1];
          rob[i].z = g_map.snapped[spawn_c][2];
        }
        // Put 1 disadvantaged car in respawn or weakened to create real 3v2 tempo!
        int k_idx = dis * 3 + rng.randint(1, 3);
        if (rng.uniform() < 0.55f) {
          rob[k_idx].alive = false;
          rob[k_idx].hp = 0.0f;
          rob[k_idx].death_time_s = std::max(0.0f, t - rng.uniform(1.0f, 8.0f));
          rob[k_idx].respawn_timer = rng.uniform(8.0f, 18.0f);
        } else {
          rob[k_idx].weakened = true;
          rob[k_idx].hp = rob[k_idx].max_hp * 0.10f;
          rob[k_idx].invuln_timer = 22.0f;
        }
      }

      // v14.3 L1->L2->L3 Comeback Ladder & Snowball-Closeout Curriculum (0% during standard evals unless forced!)
      bool run_v131_curr = (eval_scenario_override > 0) ||
                           (endgame_curriculum_prob > 0.0f && rng.uniform() < endgame_curriculum_prob);
      if (run_v131_curr) {
        int scen = eval_scenario_override;
        if (scen <= 0) {
          float ur = rng.uniform();
          if (ur < 0.35f) scen = 11;       // L1 Light Comeback
          else if (ur < 0.70f) scen = 12;  // L2 Medium Comeback
          else if (ur < 0.85f) scen = 1;   // L3 Hard Comeback
          else scen = 2;                   // Snowball Closeout
        }
        auto setup_midgame_tech = [&](float elapsed_t) {
          for (int ti = 0; ti < 2; ++ti) {
            int max_unl = 0;
            for (int lv = 0; lv < 4; ++lv) {
              if (elapsed_t >= kTcUnlock[lv] + 18.0f) max_unl = lv + 1;
            }
            int cap_now = std::min(std::max(1, team[ti].tech_core_cap_level), max_unl);
            team[ti].tech_core_level = std::clamp(rng.randint(std::max(1, cap_now - 1), cap_now + 1), 1, 3);
            float inc = 0.0f;
            for (int lv = 0; lv < team[ti].tech_core_level; ++lv) inc += kTcIncStep[lv];
            team[ti].tech_core_income_per_10s = inc;
            team[ti].tech_core_cooldown_s = rng.uniform(0.0f, 15.0f);
            team[ti].gold = rng.uniform(350.0f, 750.0f);
          }
          for (int i = 0; i < NUM_ROBOTS; ++i) {
            rob[i].alive = true;
            rob[i].weakened = false;
            rob[i].invuln_timer = 0.0f;
            if (rob[i].slot > 0) {
              rob[i].ammo = rng.uniform(110.0f, 180.0f);
              int lcap = kLevelCapByTc[std::clamp(team[rob[i].team].tech_core_level, 0, 4)];
              int est_lvl = std::clamp(rng.randint(3, 8), 3, std::max(3, lcap));
              rob[i].level = est_lvl;
              rob[i].xp = kXpThresh[est_lvl - 1] + rng.uniform(0.0f, 350.0f);
              apply_infantry_level_stats(rob[i], false);
              rob[i].hp = rob[i].max_hp;
            } else {
              rob[i].hp = rob[i].max_hp;
              rob[i].ammo = rng.uniform(180.0f, 260.0f);
              rob[i].free_ammo_bank = rng.uniform(80.0f, 200.0f);
            }
          }
        };
        auto place_r = [&](int idx, int x0, int x1, int y0, int y1) {
          int c = pick_spawn_in_box(x0, x1, y0, y1, rob[idx].is_leg);
          rob[idx].cell = rob[idx].target_cell = c;
          rob[idx].x = g_map.snapped[c][0];
          rob[idx].y = g_map.snapped[c][1];
          rob[idx].z = g_map.snapped[c][2];
        };

        if (scen == 11) {
          // L1 Light Comeback (-45..-85 ctrl deficit at t=165..225s, Blue Outpost weakened 250..500 HP)
          t = rng.uniform(165.0f, 225.0f);
          last_min_grant = static_cast<int>(t / 60.0f);
          setup_midgame_tech(t);
          team[1].control = rng.uniform(150.0f, 280.0f);
          team[0].control = std::max(0.0f, team[1].control - rng.uniform(45.0f, 85.0f));
          if (rng.uniform() < 0.30f) {
            team[0].outpost_hp = 0.0f;
            team[0].out_owner = 1;
          } else {
            team[0].outpost_hp = rng.uniform(250.0f, 600.0f);
            team[0].out_owner = 0;
          }
          team[1].outpost_hp = rng.uniform(250.0f, 500.0f);
          team[1].out_owner = 1;
          for (int k = 0; k < 3; ++k) {
            place_r(k, 7, 13, 2, 12);
            place_r(3 + k, 14, 21, 2, 12);
          }
        } else if (scen == 12) {
          // L2 Medium Comeback (-85..-145 ctrl deficit at t=175..245s, Blue Outpost 300..650 HP)
          t = rng.uniform(175.0f, 245.0f);
          last_min_grant = static_cast<int>(t / 60.0f);
          setup_midgame_tech(t);
          team[1].control = rng.uniform(170.0f, 320.0f);
          team[0].control = std::max(0.0f, team[1].control - rng.uniform(85.0f, 145.0f));
          if (rng.uniform() < 0.45f) {
            team[0].outpost_hp = 0.0f;
            team[0].out_owner = 1;
          } else {
            team[0].outpost_hp = rng.uniform(200.0f, 550.0f);
            team[0].out_owner = 0;
          }
          team[1].outpost_hp = rng.uniform(300.0f, 650.0f);
          team[1].out_owner = 1;
          for (int k = 0; k < 3; ++k) {
            place_r(k, 6, 12, 2, 12);
            place_r(3 + k, 14, 22, 2, 12);
          }
        } else if (scen == 1 || scen == 13) {
          // L3 Hard Comeback (-115..-250 ctrl deficit at t=175..275s)
          t = rng.uniform(175.0f, 275.0f);
          last_min_grant = static_cast<int>(t / 60.0f);
          setup_midgame_tech(t);
          team[1].control = rng.uniform(190.0f, 380.0f);
          team[0].control = std::max(0.0f, team[1].control - rng.uniform(115.0f, 250.0f));
          if (rng.uniform() < 0.55f) {
            team[0].outpost_hp = 0.0f;
            team[0].out_owner = 1;
          } else {
            team[0].outpost_hp = rng.uniform(200.0f, 500.0f);
            team[0].out_owner = 0;
          }
          team[1].outpost_hp = rng.uniform(250.0f, 850.0f);
          team[1].out_owner = 1;
          for (int k = 0; k < 3; ++k) {
            place_r(k, 5, 12, 2, 12);
            place_r(3 + k, 14, 22, 2, 12);
          }
        } else {
          // Scenario 2: Snowball / Advantage Closeout (Blue Outpost down, 1-2 Blue dead or healing in Supply, Red Sentry back!)
          t = rng.uniform(120.0f, 260.0f);
          last_min_grant = static_cast<int>(t / 60.0f);
          setup_midgame_tech(t);
          team[0].control = rng.uniform(140.0f, 300.0f);
          team[1].control = std::max(0.0f, team[0].control - rng.uniform(30.0f, 120.0f));
          team[1].outpost_hp = 0.0f;
          team[1].out_owner = 0;
          team[0].outpost_hp = rng.uniform(450.0f, 950.0f);
          team[0].out_owner = 0;
          place_r(0, 8, 11, 2, 12);   // Red Sentry starts back in Red half
          place_r(1, 16, 21, 3, 11);  // Red Leg pushed forward
          place_r(2, 16, 21, 3, 11);  // Red Tunnel pushed forward
          for (int k = 0; k < 3; ++k) place_r(3 + k, 19, 25, 2, 12);
          int n_down = (rng.uniform() < 0.55f) ? 2 : 1;
          for (int d_i = 0; d_i < n_down; ++d_i) {
            int bi = 3 + ((d_i == 0) ? rng.randint(1, 3) : 0);
            if (rng.uniform() < 0.65f) {
              rob[bi].alive = false;
              rob[bi].hp = 0.0f;
              rob[bi].death_time_s = std::max(0.0f, t - 2.0f);
              rob[bi].respawn_timer = rng.uniform(16.0f, 28.0f);
            } else {
              int sup_c = nearest_walkable_cell(25.5f, 13.5f, rob[bi].is_leg);
              if (sup_c >= 0) {
                rob[bi].cell = rob[bi].target_cell = sup_c;
                rob[bi].x = g_map.snapped[sup_c][0];
                rob[bi].y = g_map.snapped[sup_c][1];
                rob[bi].z = g_map.snapped[sup_c][2];
              }
              rob[bi].hp = rob[bi].max_hp * 0.35f;
            }
          }
        }
      }
    }
    update_perception(0.0f);
  }

  inline float buyback_cost_for(const Robot& r) const {
    // Official RMUC 2027 Table 5-7: ceil(elapsed / 60) * 80 + level * 20 (Sentry = Lv.1, Infantry = actual level)
    int mins = std::max(1, static_cast<int>(std::ceil(std::max(1.0f, t) / 60.0f)));
    int lv = (r.slot == 0) ? 1 : std::clamp(r.level, 1, 10);
    return static_cast<float>(mins * 80 + lv * 20);
  }

  int post_owner(int site) const {
    return team[site].post_owner < 0 ? site : team[site].post_owner;
  }

  bool full_post(int site, int owner) const {
    const auto& s = team[site];
    return !s.out_temp && s.out_owner == owner && s.outpost_hp > 0 && post_owner(site) == owner;
  }

  uint16_t zones(const Robot& r) const {
    return r.active_zones | g_map.zone_bits[r.cell];
  }

  bool friendly_post(int side, uint16_t z) const {
    return ((z & Z_RED_OUT) && full_post(0, side) && team[0].post_disabled <= 0) ||
           ((z & Z_BLUE_OUT) && full_post(1, side) && team[1].post_disabled <= 0);
  }

  void sample_zones(float dt) {
    for (auto& r : rob) {
      const uint16_t raw = r.alive ? g_map.zone_bits[r.cell] : 0;
      r.active_zones = 0;
      for (int i = 0; i < 12; ++i) {
        const int bit = 1 << i;
        float& grace = r.zone_grace[i];
        grace = !r.alive ? 0.0f : ((raw & bit) ? 2.0f : std::max(0.0f, grace - dt));
        if (grace > 1e-5f) r.active_zones |= bit;
      }
    }
    for (int side = 0; side < 2; ++side) {
      auto& s = team[side];
      const int fort = side ? Z_BLUE_FORT : Z_RED_FORT;
      const int strip = side ? Z_BLUE_CBUFF : Z_RED_CBUFF;
      int first = -1, first_team = -1;
      bool held = false, occupied = false;
      for (const auto& r : rob) {
        if (!r.alive || r.weakened) continue;
        if (r.team == side && s.out_owner != side && (zones(r) & fort)) {
          held |= s.defending_slot == r.slot;
          if (first < 0) first = r.slot;
        }
        if (zones(r) & strip) {
          occupied |= s.central_team == r.team;
          if (first_team < 0) first_team = r.team;
        }
      }
      if (!held) s.defending_slot = first;
      if (!occupied) s.central_team = first_team;
    }
  }

  bool is_at_own_active_fortress(const Robot& r) const {
    return r.alive && !r.weakened && team[r.team].out_owner != r.team &&
           team[r.team].defending_slot == r.slot && (zones(r) & (r.team ? Z_BLUE_FORT : Z_RED_FORT));
  }

  bool is_breaching_enemy_fortress(const Robot& r) const {
    int opp = 1 - r.team;
    return r.alive && !r.weakened && mode == 1 && t >= 180 && !team[opp].base_armor_open &&
           team[opp].out_owner == r.team && (zones(r) & (opp ? Z_BLUE_FORT : Z_RED_FORT));
  }

  bool is_at_legal_ammo_zone(const Robot& r) const {
    if (!r.alive || r.weakened) return false;
    uint16_t z = zones(r);
    return (z & (r.team ? (Z_BLUE_SUP | Z_BLUE_VANT) : (Z_RED_SUP | Z_RED_VANT))) ||
           ((z & (r.team ? Z_BLUE_BASE : Z_RED_BASE)) && team[r.team].base_disabled <= 0) ||
           friendly_post(r.team, z);
  }

  float building_defense(int owner) const {
    const auto& s = team[owner];
    return std::max(kTcDefBonus[std::clamp(s.tech_core_level, 0, 4)], s.rune_buff_s > 0 ? s.rune_defense : 0.0f);
  }

  float effective_speed(const Robot& r) const {
    float s = r.base_speed * team[r.team].speed_scale;
    if (r.slot == 0) {
      if (r.stance == 0) s *= (r.normal_stance_used[0] >= 180.0f) ? 1.12f : 1.24f;
      else if (r.stance == 3) s *= 1.38f;
      else s *= 0.62f;
    }
    if (r.buyback_boost > 0) {
      if (r.slot == 0) {
        const float power = r.stance == 3 ? 200 : r.stance == 0 ? (r.normal_stance_used[0] > 180 ? 120 : 150) : 50;
        s *= std::sqrt(std::min(2.0f, 200.0f / power));
      } else {
        const float power = kInfPowerW[std::clamp(r.level - 1, 0, 9)];
        s *= (1 + 0.006f * (2*power - 60)) / (1 + 0.006f * (power - 60));
      }
    }
    // Align 4-wheel spin-top translation power split with Godot 3D physics
    if (r.can_move_spin && r.is_spinning) s *= 0.58f;
    return s;
  }

  float defense_mult(const Robot& r) const {
    if (r.invuln_timer > 0.0f) return 0.0f;
    const uint16_t z = zones(r);
    float def = building_defense(r.team);
    float vuln = r.mark >= 120 ? 0.20f : (r.mark >= 100 ? 0.15f : 0.0f);
    if (team[1 - r.team].radar_dbl_active_s > 0) vuln *= 2;
    if (r.slot == 0) {
      if (r.stance == 2) def = std::max(def, r.normal_stance_used[2] > 180 ? 0.25f : 0.50f);
      else if (r.stance == 5) def = 0.99f;
      else vuln = std::max(vuln, 0.25f);
    }
    if (r.cross_def_timer > 0) def = std::max(def, r.cross_combo ? 0.50f : 0.25f);
    if (!r.weakened) {
      for (int side = 0; side < 2; ++side)
        if ((z & (side ? Z_BLUE_CBUFF : Z_RED_CBUFF)) && team[side].central_team == r.team)
          def = std::max(def, 0.25f);
      if (is_at_own_active_fortress(r) || (z & (r.team ? Z_BLUE_VANT : Z_RED_VANT)) ||
          ((z & (r.team ? Z_BLUE_BASE : Z_RED_BASE)) && team[r.team].base_disabled <= 0))
        def = std::max(def, 0.5f);
    }
    if (is_breaching_enemy_fortress(r)) vuln = 1.0f;
    return std::max(0.01f, 1.0f - def + vuln);
  }

  inline bool is_info_wave_fresh(int ti) const {
    return team[ti].radar_on && ((t - team[ti].info_wave_last_t) <= 4.5f);
  }

  void update_perception(float dt) {
    // Official RMUC 2027 Own-Half Visual Radar (ego_x <= 15.0m) + Sec 5.7.4 Info Wave ('解析波') updates!
    for (int ti = 0; ti < 2; ++ti) {
      TeamState& ts = team[ti];
      int ebase = (1 - ti) * 3;
      for (int ek = 0; ek < 3; ++ek) {
        ts.radar_own_half_age[ek] = std::min(99.0f, ts.radar_own_half_age[ek] + dt);
        if (!rob[ebase + ek].alive) {
          ts.radar_own_half_cell[ek] = -1;
          ts.radar_own_half_age[ek] = 99.0f;
        }
      }
      if (ts.radar_on) {
        ts.info_wave_sample_accum += dt;
        if (ts.info_wave_sample_accum >= 0.50f) {
          ts.info_wave_sample_accum -= 0.50f;
          for (int ek = 0; ek < 3; ++ek) {
            Robot& e = rob[ebase + ek];
            if (!e.alive) continue;
            float error = 2.0f;
            float e_ego_x = (ti == 0) ? e.x : (28.0f - e.x);
            if (e_ego_x <= 15.0f && rng.uniform() < ts.radar_coverage) {
              float nx = e.x + (rng.uniform() + rng.uniform() + rng.uniform() - 1.5f) * 1.15f * ts.radar_noise_std;
              float ny = e.y + (rng.uniform() + rng.uniform() + rng.uniform() - 1.5f) * 1.15f * ts.radar_noise_std;
              error = std::hypot(nx - e.x, ny - e.y);
              int rc = nearest_walkable_cell(std::clamp(nx, 0.5f, 27.5f), std::clamp(ny, 0.5f, 14.5f), false);
              if (rc >= 0) {
                ts.radar_own_half_cell[ek] = rc;
                ts.radar_own_half_age[ek] = 0.0f;
              }
            }
            if (ts.radar_vuln_enabled) {
              e.mark_delta = error < 1.6f ? std::max(0.0f, e.mark_delta) + (error < 0.8f ? 1.0f : 0.5f)
                                          : std::min(0.0f, e.mark_delta) - 0.8f;
              e.mark = std::clamp(e.mark + e.mark_delta, 0.0f, 150.0f);
            }
          }
          if (ts.info_wave_decode_prob > 0.0f && rng.uniform() < ts.info_wave_decode_prob) {
            ts.info_wave_last_t = t;
          }
        }
      }
    }
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      Robot& r = rob[i];
      int opp_base = (r.team == 0) ? 3 : 0;
      for (int k = 0; k < 3; ++k) {
        r.mem_age[k] = std::min(99.0f, r.mem_age[k] + dt);
        const Robot& e = rob[opp_base + k];
        bool seen = false;
        if (r.alive && e.alive) {
          float d = std::hypot(e.x - r.x, e.y - r.y);
          if (d <= 9.5f && g_map.has_los(r.cell, e.cell)) {
            seen = true;
          }
        }
        r.vis_now[k] = seen;
        if (seen) {
          r.mem_x[k] = e.x;
          r.mem_y[k] = e.y;
          r.mem_vx[k] = e.vx;
          r.mem_vy[k] = e.vy;
          r.mem_cell[k] = e.cell;
          r.mem_age[k] = 0.0f;
          r.mem_hp[k] = e.hp / e.max_hp;
          r.mem_spinning[k] = e.is_spinning;
          r.mem_spindown[k] = (e.spin_down_timer > 0.0f);
        } else if (!e.alive && r.mem_age[k] < 1.5f) {
          // If enemy we were just looking at died, clear immediate ghost
          r.mem_age[k] = 99.0f;
          r.mem_cell[k] = -1;
          r.mem_vx[k] = 0.0f;
          r.mem_vy[k] = 0.0f;
          r.mem_spinning[k] = false;
          r.mem_spindown[k] = false;
        }
      }
    }
  }

  int choose_legal_position_stance(int idx) const {
    const Robot& r = rob[idx];
    const int own_t = r.team;
    const int opp_t = 1 - own_t;
    const bool flip = (own_t == 1);
    const float tx = g_map.snapped[r.target_cell][0];
    const float ty = g_map.snapped[r.target_cell][1];
    const float dist_tgt = std::hypot(tx - r.x, ty - r.y);
    const float ego_x = flip ? (28.0f - r.x) : r.x;
    const float ego_tx = flip ? (28.0f - tx) : tx;
    const float retreating_vec = ego_x - ego_tx;
    const float hp_frac = r.hp / std::max(1.0f, r.max_hp);
    const float heat_frac = r.heat / std::max(1.0f, r.heat_limit);

    const uint16_t opp_fort = (own_t == 0) ? Z_BLUE_FORT : Z_RED_FORT;
    const uint16_t opp_out_z = (own_t == 0) ? Z_BLUE_OUT : Z_RED_OUT;
    const uint16_t key_mask = opp_fort | Z_RED_CBUFF | Z_BLUE_CBUFF | opp_out_z;
    const bool on_key_obj = ((g_map.zone_bits[r.cell] & key_mask) != 0) ||
                            ((g_map.zone_bits[r.target_cell] & key_mask) != 0 && dist_tgt <= 3.5f);

    int allies_near_8m = 0;
    const int own_base = own_t * 3;
    for (int ak = 0; ak < 3; ++ak) {
      const int ai = own_base + ak;
      if (ai == idx) continue;
      if (rob[ai].alive && !rob[ai].weakened) {
        if (std::hypot(rob[ai].x - r.x, rob[ai].y - r.y) <= 8.5f) allies_near_8m += 1;
      }
    }

    int vis_now_cnt = 0;
    bool any_vis_low_hp = false;
    int enemies_7_5m = 0;
    int enemies_8_5m = 0;
    int enemies_11m = 0;
    int los_threats_7_5m = 0;
    int los_threats_8_5m = 0;
    float min_enemy_dist = 99.0f;
    const int opp_base = opp_t * 3;
    const bool iw_ok = is_info_wave_fresh(own_t);
    for (int ek = 0; ek < 3; ++ek) {
      float ex = -1.0f, ey = -1.0f;
      int e_cell = -1;
      bool has_pos = false;
      bool direct_vis = false;
      if (r.vis_now[ek]) {
        ex = r.mem_x[ek]; ey = r.mem_y[ek]; e_cell = r.mem_cell[ek];
        has_pos = true; direct_vis = true;
        vis_now_cnt += 1;
        if (r.mem_hp[ek] < 0.50f) any_vis_low_hp = true;
      } else if (r.mem_age[ek] <= 3.0f && r.mem_cell[ek] >= 0) {
        ex = r.mem_x[ek]; ey = r.mem_y[ek]; e_cell = r.mem_cell[ek]; has_pos = true;
      } else if (team[own_t].radar_on && team[own_t].radar_own_half_age[ek] <= 2.5f && team[own_t].radar_own_half_cell[ek] >= 0) {
        int rc = team[own_t].radar_own_half_cell[ek];
        ex = g_map.snapped[rc][0]; ey = g_map.snapped[rc][1]; e_cell = rc; has_pos = true;
      } else if (iw_ok && rob[opp_base + ek].alive && !rob[opp_base + ek].weakened) {
        ex = rob[opp_base + ek].x; ey = rob[opp_base + ek].y; e_cell = rob[opp_base + ek].cell; has_pos = true;
      }
      if (has_pos) {
        float d = std::hypot(ex - r.x, ey - r.y);
        bool has_line = direct_vis || (e_cell >= 0 && e_cell < N && g_map.has_los(r.cell, e_cell));
        if (d < min_enemy_dist) min_enemy_dist = d;
        if (d <= 5.5f) {
          enemies_7_5m += 1;
          if (has_line) los_threats_7_5m += 1;
        }
        if (d <= 6.5f) {
          enemies_8_5m += 1;
          if (has_line) los_threats_8_5m += 1;
        }
        if (d <= 10.0f) enemies_11m += 1;
      }
    }

    const float opp_ox = flip ? 10.976f : 17.024f;
    const float opp_oy = flip ? 3.600f : 11.400f;
    const bool opp_out_los = flip ? (g_map.los_red_out[r.cell] != 0) : (g_map.los_blue_out[r.cell] != 0);
    const float opp_out_d = std::hypot(opp_ox - r.x, opp_oy - r.y);
    const bool in_siege = (team[opp_t].outpost_hp > 0.0f) && opp_out_los && (opp_out_d >= 1.8f && opp_out_d <= 5.2f);
    const float ctrl_deficit = team[opp_t].control - team[own_t].control;
    const bool taking_fire = (r.recent_dmg_2s >= 16.0f);

    // 1. Low-HP Retreat (shield up if under active LOS fire, else sprint home in enh_mobile / mobile!)
    if (hp_frac < 0.45f && retreating_vec >= 2.0f && dist_tgt >= 2.5f) {
      if (los_threats_7_5m >= 1 || taking_fire) return (r.enh_budget[2] > 0.5f) ? 5 : 2;
      if (enemies_11m >= 1 && r.enh_budget[0] > 0.5f) return 3;
      return 0;
    }
    // 2. Pre-Emptive Safe Transit (save 15s enh_mobile budget for retreats & late-game deficit sprints, NOT opening burn!)
    if (los_threats_8_5m == 0 && !taking_fire && (vis_now_cnt == 0) && dist_tgt >= 2.8f && (!on_key_obj || dist_tgt >= 3.6f)) {
      if (t >= 45.0f && dist_tgt >= 7.5f && ctrl_deficit > 35.0f && r.enh_budget[0] > 0.5f) {
        return 3;
      }
      return 0;
    }
    // 3. Pre-Emptive Clutch / High-Pressure Survival (strictly gated on REAL LOS threats, incoming fire, or Enemy Double-Vuln/Large-Rune!)
    const float opp_threat_s = std::max(team[opp_t].radar_dbl_active_s, (team[opp_t].rune_buff_type == 2) ? team[opp_t].rune_buff_s : 0.0f);
    const float own_burst_s = std::max(team[own_t].radar_dbl_active_s, (team[own_t].rune_buff_type == 2) ? team[own_t].rune_buff_s : 0.0f);
    const bool clutch_pressure = (los_threats_7_5m >= 2) ||
                                 (hp_frac < 0.52f && (los_threats_8_5m >= 1 || taking_fire)) ||
                                 (opp_threat_s > 0.0f && (los_threats_8_5m >= 1 || taking_fire)) ||
                                 (on_key_obj && los_threats_7_5m >= 1 && allies_near_8m == 0 && !in_siege);
    if (clutch_pressure) {
      if (r.enh_budget[2] > 0.5f && (hp_frac < 0.62f || los_threats_7_5m >= 2 ||
          opp_threat_s > 0.0f || taking_fire)) {
        return 5;
      }
      return 2;
    }
    // 4. Physics-Optimal Outpost Siege & 1v1 Advantage Firepower (3x cooling Attack / 0-heat Enh_Attack!)
    if (in_siege && los_threats_7_5m == 0 && !taking_fire) {
      if (r.enh_budget[1] > 0.5f && (heat_frac >= 0.25f || team[opp_t].outpost_hp <= 650.0f || own_burst_s > 0.0f)) return 4;
      return 1;
    }
    if (in_siege && los_threats_7_5m <= 1 && hp_frac >= 0.68f && r.recent_dmg_2s < 22.0f && opp_threat_s <= 0.0f) {
      if (r.enh_budget[1] > 0.5f && heat_frac >= 0.35f) return 4;
      return 1;
    }
    if (vis_now_cnt >= 1 && los_threats_7_5m <= 1 && opp_threat_s <= 0.0f &&
        hp_frac >= 0.56f && (allies_near_8m >= 1 || r.recent_dmg_2s < 32.0f)) {
      if (r.enh_budget[1] > 0.5f && (heat_frac >= 0.42f || own_burst_s > 0.0f || any_vis_low_hp)) {
        return 4;
      }
      if (heat_frac >= 0.48f) return 1;
    }
    // 5. Pre-Emptive Combat / Objective Default
    if (los_threats_8_5m >= 1 || taking_fire || (on_key_obj && enemies_8_5m >= 1)) return 2;
    if (dist_tgt >= 2.2f) return 0;
    return on_key_obj ? 2 : 0;
  }

  void apply_robot_action(int idx, int ego_cell, int stance_cmd, int intent_cmd, int econ_cmd, bool is_scripted = false) {
    Robot& r = rob[idx];
    int world_cell = (r.team == 0) ? ego_cell : mirror_cell(ego_cell);
    world_cell = std::clamp(world_cell, 0, N - 1);
    bool legal_walk = r.is_leg ? (g_map.walk_leg[world_cell] != 0) : (g_map.walk_tun[world_cell] != 0);
    uint16_t enemy_sup = (r.team == 0) ? Z_BLUE_SUP : Z_RED_SUP;
    if (!legal_walk || (g_map.zone_bits[world_cell] & enemy_sup)) {
      world_cell = r.cell;
    }

    // Weakened cure enforcement: Weakened robots must head to OWN_SUPPLY, OWN_BASE, or friendly OUTPOST
    if (r.alive && r.weakened) {
      uint16_t zb = g_map.zone_bits[world_cell];
      bool ok_cure = (r.team == 0)
          ? ((zb & (Z_RED_SUP | Z_RED_BASE)) != 0 || ((zb & Z_RED_OUT) != 0 && team[0].outpost_hp > 0.0f))
          : ((zb & (Z_BLUE_SUP | Z_BLUE_BASE)) != 0 || ((zb & Z_BLUE_OUT) != 0 && team[1].outpost_hp > 0.0f));
      if (!ok_cure) {
        world_cell = (r.team == 0) ? (2 * H + 1) : mirror_cell(2 * H + 1);
      }
    }

    if (world_cell == r.target_cell) {
      r.steps_since_target_change = std::min(30, r.steps_since_target_change + 1);
    } else {
      r.target_cell = world_cell;
      r.steps_since_target_change = 0;
    }

    r.fire_intent = std::clamp(intent_cmd, 0, 2);

    if (r.slot == 0 && r.alive && !r.weakened && r.stance_cd <= 0.0f) {
      int st = (use_pos_stance_ctrl && !is_scripted) ? choose_legal_position_stance(idx) : std::clamp(stance_cmd, 0, 5);
      if (st >= 3 && r.enh_budget[st - 3] <= 0.1f) st -= 3;
      if (st != r.stance) {
        r.stance = st;
        r.stance_cd = 5.0f;
      }
    }

    // Economy actions (full match only)
    if (mode == 1 && econ_cmd > 0) {
      if (econ_cmd == 1 && !r.alive) {
        float cost = buyback_cost_for(r);
        if (team[r.team].gold >= cost) {
          team[r.team].gold -= cost;
          r.alive = true;
          r.weakened = true;
          r.mark_delta = 0;
          r.hp = r.max_hp;
          r.heat = 0.0f;
          r.respawn_timer = 0.0f;
          r.invuln_timer = 3.0f;
          r.buyback_gun_lock = 3.0f;
          r.buyback_boost = 4.0f;
          r.buyback_count += 1;
          if (r.team == 0) ep_buybacks_r += 1;
        }
      } else if (econ_cmd == 2 && r.alive && !r.weakened && r.time_since_combat >= 6.0f && r.remote_heal_cd <= 0.0f && r.hp < r.max_hp) {
        float cost = 50.0f + std::ceil(t / 3.0f);
        if (team[r.team].gold >= cost) {
          team[r.team].gold -= cost;
          r.remote_heal_cd = 6.0f;
          r.remote_heal_uses += 1;
          if (r.team == 0) ep_remote_heals_r += 1;
        }
      }
    }
  }

  // Diverse built-in scripted sparring team for EITHER team (for_team=0 Red or 1 Blue; 4 styles!)
  // Returns ego-indexed [3, 4] actions (cell, stance, intent, econ) in out_acts!
  void compute_scripted_team_actions(int for_team, int style, int32_t* out_acts) const {
    const int st = style % 4;
    const bool flip = (for_team == 1);
    const int base = for_team * 3;
    const int opp = 1 - for_team;
    const uint16_t enemy_sup = flip ? Z_RED_SUP : Z_BLUE_SUP;

    const uint16_t own_sup = flip ? Z_BLUE_SUP : Z_RED_SUP;

    for (int k = 0; k < 3; ++k) {
      const Robot& r = rob[base + k];
      int ego_cell = flip ? mirror_cell(r.cell) : r.cell;
      if (!r.alive) {
        // 4 genuinely diverse opponent economic personalities (NO uniform hardcoded rule!):
        // st=0 Brawler (moderate), st=1 EconTempo (active buyback), st=2 ObjControl (balanced), st=3 Anchor (late-game)
        float bb_cost = buyback_cost_for(r);
        float res_g = (st == 1) ? 140.0f : ((st == 2) ? 180.0f : ((st == 0) ? 240.0f : 300.0f));
        float min_rt = (st == 1) ? 8.0f : ((st == 2) ? 10.0f : 13.0f);
        int max_bb = (st == 1) ? 4 : ((st == 2) ? 3 : 2);
        int econ = (mode == 1 && r.buyback_count < max_bb && r.respawn_timer >= min_rt &&
                    team[for_team].gold >= (bb_cost + res_g)) ? 1 : 0;
        out_acts[k * 4 + 0] = ego_cell;
        out_acts[k * 4 + 1] = 0;
        out_acts[k * 4 + 2] = 0;
        out_acts[k * 4 + 3] = econ;
        continue;
      }
      // Official RMUC 2027: ONLY OWN_SUPPLY (2,1) and alive OWN_OUTPOST heal HP! OWN_BASE does NOT heal!
      // v11.2: Human Infantry (k > 0) know enemy dead/alive kill-feed & share headset voice callouts (NOT Sentry!)
      int own_active_cnt = 0, opp_alive_cnt = 0;
      for (int j = 0; j < 3; ++j) {
        if (rob[base + j].alive && !rob[base + j].weakened) own_active_cnt += 1;
        if (rob[opp * 3 + j].alive) opp_alive_cnt += 1;
      }
      int man_adv = (k > 0) ? (own_active_cnt - opp_alive_cnt) : 0; // Only human Infantry see kill-feed man-advantage!
      bool powerplay = (k > 0 && man_adv >= 1);

      bool at_own_sup = (g_map.zone_bits[r.cell] & own_sup) != 0;
      float self_ego_x = flip ? (28.0f - r.x) : r.x;
      float hp_frac = r.hp / r.max_hp;

      // Diverse opponent remote-heal tendencies (Official RMUC 2027: requires >= 6.0s out-of-combat!)
      int econ_c = 0;
      float rh_cost = 50.0f + std::ceil(t / 3.0f);
      if (mode == 1 && !r.weakened && r.time_since_combat >= 6.0f && r.remote_heal_cd <= 0.0f && hp_frac < 0.52f) {
        bool want_rh = false;
        if (st == 1 && self_ego_x >= 9.0f && team[for_team].gold >= rh_cost + 180.0f) want_rh = true;
        else if (st == 2 && self_ego_x >= 11.0f && hp_frac < 0.48f && team[for_team].gold >= rh_cost + 240.0f) want_rh = true;
        else if (st == 0 && hp_frac < 0.40f && team[for_team].gold >= rh_cost + 320.0f) want_rh = true;
        if (want_rh) {
          econ_c = 2;
          hp_frac = std::min(1.0f, hp_frac + 0.60f);
        }
      }

      float ret_hp = r.is_leg ? (powerplay ? (man_adv >= 2 ? 0.24f : 0.34f) : 0.44f)
                              : (powerplay ? (man_adv >= 2 ? 0.20f : 0.26f) : 0.34f);
      bool burst_ret = (r.is_leg && econ_c == 0 && !powerplay && r.recent_dmg_2s > r.max_hp * 0.35f && hp_frac < 0.65f);
      bool init_base_buy = (mode == 1 && t < 1.0f && r.slot > 0 && is_at_legal_ammo_zone(r) && team[for_team].gold >= 100.0f);
      bool need_heal = r.weakened || (hp_frac < ret_hp) || burst_ret || (at_own_sup && hp_frac < (powerplay ? 0.62f : 0.76f));
      bool need_ammo = (mode == 1 && r.slot > 0 && !init_base_buy && r.ammo < (powerplay ? 12.0f : 28.0f) && team[for_team].gold >= 30.0f);
      // Strict Official Option A: Sentry claims its +100/min free allowable ammo bank at OWN_SUPPLY (NEVER gold!)
      bool sen_claim_ammo = (mode == 1 && r.slot == 0 &&
          ((r.ammo < 60.0f && r.free_ammo_bank >= 80.0f) || (r.ammo < 20.0f && r.free_ammo_bank >= 40.0f)));
      if (need_heal || need_ammo || sen_claim_ammo) {
        // Official RMUC 2027: healthy Infantry can quick-reload at alive OWN_OUTPOST (11,3) just 5m from Highland!
        int ammo_ego = (team[for_team].outpost_hp > 0.0f) ? (11 * H + 3) : (4 * H + 7);
        int home_ego = (!need_heal && !sen_claim_ammo && hp_frac >= 0.68f) ? ammo_ego : (2 * H + 1);
        out_acts[k * 4 + 0] = home_ego;
        out_acts[k * 4 + 1] = 0;
        out_acts[k * 4 + 2] = 0;
        out_acts[k * 4 + 3] = econ_c;
        continue;
      }

      bool opp_out_alive = (mode == 1 && team[opp].outpost_hp > 0.0f);
      bool opp_out_unflipped = (mode == 1 && team[opp].out_owner != for_team);
      bool opp_base_locked = (mode == 1) && (opp_out_alive || opp_out_unflipped);
      bool own_out_lost = (mode == 1 && team[for_team].out_owner != for_team);
      // Style 2 (Objective/Control) & Style 3 (Anchor) punish over-chasing by holding Highland/Outpost instead of diving Base;
      // Style 0 (Brawler) & Style 1 (EconTempo) still contest aggressively across the map -> diverse sparring mix!
      bool style_disciplined = (mode == 1 && (st == 2 || st == 3) && opp_base_locked);

      int best_e = -1;
      float best_d = 1e9f;
      int vuln_e = -1;
      float vuln_d = 1e9f;
      bool from_buddy_callout = false;
      float callout_x = 0.0f, callout_y = 0.0f;
      int callout_cell = -1;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.mem_cell[ek] >= 0 && r.mem_age[ek] < 10.0f) {
          if (k > 0 && !rob[opp * 3 + ek].alive) continue;
          float e_ex = flip ? (28.0f - r.mem_x[ek]) : r.mem_x[ek];
          if (style_disciplined && e_ex > 19.5f) continue;
          float d = std::hypot(r.mem_x[ek] - r.x, r.mem_y[ek] - r.y);
          if (d < best_d) { best_d = d; best_e = ek; }
          bool is_vuln = (r.mem_age[ek] < 3.5f) && (r.mem_hp[ek] < 0.48f || !r.mem_spinning[ek] || r.mem_spindown[ek]);
          if (is_vuln && d < vuln_d) { vuln_d = d; vuln_e = ek; }
        }
      }
      // Human Infantry-to-Infantry Operator Voice Callout (Leg <-> Tunnel ONLY; ZERO sharing to/from Sentry!)
      if (k > 0 && best_e < 0) {
        const Robot& buddy = rob[base + (3 - k)];
        if (buddy.alive) {
          float b_best_d = 1e9f;
          for (int ek = 0; ek < 3; ++ek) {
            if (!rob[opp * 3 + ek].alive) continue;
            if (buddy.mem_cell[ek] >= 0 && buddy.mem_age[ek] < 3.5f) {
              float e_ex = flip ? (28.0f - buddy.mem_x[ek]) : buddy.mem_x[ek];
              if (style_disciplined && e_ex > 19.5f) continue;
              float d = std::hypot(buddy.mem_x[ek] - r.x, buddy.mem_y[ek] - r.y);
              if (d < b_best_d) {
                b_best_d = d;
                from_buddy_callout = true;
                callout_cell = buddy.mem_cell[ek];
                callout_x = buddy.mem_x[ek];
                callout_y = buddy.mem_y[ek];
                best_e = ek;
                best_d = d;
              }
            }
          }
        }
      }
      // Legal Own-Half Visual Radar (ego_x <= 15m) & Sec 5.7.4 Info Wave ('解析波') target acquisition!
      bool iw_fresh_sc = is_info_wave_fresh(for_team);
      if (best_e < 0 && team[for_team].radar_on) {
        float r_best_d = 1e9f;
        for (int ek = 0; ek < 3; ++ek) {
          const Robot& er = rob[opp * 3 + ek];
          if (!er.alive) continue;
          int rc = -1;
          float rx_t = 0.0f, ry_t = 0.0f;
          bool iw_hunt = false;
          if (iw_fresh_sc) {
            rc = er.cell; rx_t = er.x; ry_t = er.y;
            if ((er.hp / er.max_hp) < 0.48f || (er.slot > 0 && er.ammo < 12.0f) || er.weakened) iw_hunt = true;
          } else if (team[for_team].radar_own_half_cell[ek] >= 0 && team[for_team].radar_own_half_age[ek] < 3.0f) {
            rc = team[for_team].radar_own_half_cell[ek];
            rx_t = g_map.snapped[rc][0]; ry_t = g_map.snapped[rc][1];
          }
          if (rc >= 0) {
            float e_ex = flip ? (28.0f - rx_t) : rx_t;
            if (style_disciplined && e_ex > 19.5f) continue;
            float d = std::hypot(rx_t - r.x, ry_t - r.y) - (iw_hunt ? 4.0f : 0.0f);
            if (d < r_best_d) {
              r_best_d = d;
              from_buddy_callout = true;
              callout_cell = rc; callout_x = rx_t; callout_y = ry_t;
              best_e = ek; best_d = std::hypot(rx_t - r.x, ry_t - r.y);
              if (iw_hunt && vuln_e < 0) { vuln_e = ek; vuln_d = best_d; }
            }
          }
        }
      }

      // Style 3 (FocusPack): 3-man coordinated pack that hunts & melts isolated defenders/Sentries!
      if (st == 3 && best_e < 0) {
        // Check if any teammate currently sees a live enemy -> immediately converge 3v1 to melt them!
        for (int ok = 0; ok < 3; ++ok) {
          if (ok == k || !rob[base + ok].alive) continue;
          const Robot& ally = rob[base + ok];
          for (int ek = 0; ek < 3; ++ek) {
            if (!rob[opp * 3 + ek].alive) continue;
            if (ally.mem_cell[ek] >= 0 && ally.mem_age[ek] < 3.0f) {
              from_buddy_callout = true;
              callout_cell = ally.mem_cell[ek];
              callout_x = ally.mem_x[ek];
              callout_y = ally.mem_y[ek];
              best_e = ek;
              best_d = std::hypot(callout_x - r.x, callout_y - r.y);
              break;
            }
          }
          if (best_e >= 0) break;
        }
      }
      // Style 2 (Objective/Control) immediately converts spare tempo into Outpost Siege & +1 ctrl/s;
      // other styles fight more freely -> gives RL genuinely diverse opponents to learn trade-offs against!
      bool obj_priority = (mode == 1 && st == 2 && opp_base_locked && (best_d > 5.0f || r.slot == 0));
      bool pursue_mode = !obj_priority && (powerplay || st == 3 || (vuln_e >= 0 && hp_frac > 0.50f && (r.heat < r.heat_limit * 0.78f)));
      if (vuln_e >= 0 && !from_buddy_callout) { best_e = vuln_e; best_d = vuln_d; }

      int goal_world = r.target_cell;
      int stance_c = 0;
      int intent_c = 0;
      if (best_e >= 0 && !obj_priority) {
        int ec = from_buddy_callout ? callout_cell : r.mem_cell[best_e];
        float ex = from_buddy_callout ? callout_x : r.mem_x[best_e];
        float ey = from_buddy_callout ? callout_y : r.mem_y[best_e];
        if (pursue_mode && !from_buddy_callout) {
          float opp_sup_x = flip ? 2.5f : 25.5f;
          float opp_sup_y = flip ? 1.5f : 13.5f;
          float px = ex + r.mem_vx[best_e] * 2.0f;
          float py = ey + r.mem_vy[best_e] * 2.0f;
          if (r.mem_hp[best_e] < 0.48f && std::hypot(r.mem_vx[best_e], r.mem_vy[best_e]) < 0.4f) {
            float dx_s = opp_sup_x - ex, dy_s = opp_sup_y - ey;
            float ds = std::max(0.1f, std::hypot(dx_s, dy_s));
            px += (dx_s / ds) * 1.4f;
            py += (dy_s / ds) * 1.4f;
          }
          int pred_c = nearest_walkable_cell(std::clamp(px, 0.5f, 27.5f), std::clamp(py, 0.5f, 14.5f), false);
          if (pred_c >= 0) { ec = pred_c; ex = g_map.snapped[pred_c][0]; ey = g_map.snapped[pred_c][1]; }
        }
        float want_ang = 0.0f;
        float want_dist = powerplay ? 2.4f : (pursue_mode ? 2.6f : 3.6f);
        if (powerplay) {
          want_ang = (k == 1) ? 1.15f : -1.15f;
        } else if (st == 0) {
          want_ang = (k - 1) * 0.55f; if (!pursue_mode) want_dist = 3.4f;
        } else if (st == 1) {
          want_ang = (k == 0) ? 0.0f : ((k == 1) ? 1.25f : -1.25f);
          if (!pursue_mode) want_dist = 4.0f;
        } else if (st == 2) {
          want_ang = (k == 1) ? 2.2f : ((k == 2) ? -0.95f : 0.1f);
          if (!pursue_mode) want_dist = (k == 1) ? 2.9f : 4.2f;
        } else {
          // Style 3 (FocusPack): 3-man tight crossfire wrap (0 / -65deg / +65deg at 3.2m) to melt tanky targets!
          want_ang = (k == 0) ? 0.0f : ((k == 1) ? -1.10f : 1.10f);
          want_dist = 3.2f;
        }
        if (!flip) want_ang = wrap_angle(want_ang + static_cast<float>(kPi));
        int best_c = r.cell;
        float best_sc = -1e9f;
        for (int c = 0; c < N; ++c) {
          if (r.is_leg ? !g_map.walk_leg[c] : !g_map.walk_tun[c]) continue;
          if (g_map.zone_bits[c] & enemy_sup) continue;
          float cx = g_map.snapped[c][0], cy = g_map.snapped[c][1];
          if (style_disciplined) {
            float c_ex = flip ? (28.0f - cx) : cx;
            if (c_ex > 20.0f) continue;
          }
          if (!g_map.has_los(c, ec)) continue;
          float d_e = std::hypot(cx - ex, cy - ey);
          if (d_e < 1.5f || d_e > (pursue_mode ? 5.0f : 6.2f)) continue;
          float ang = std::atan2(cy - ey, cx - ex);
          float ang_err = std::fabs(wrap_angle(ang - want_ang));
          float d_self = g_map.path_dist(r.cell, c, r.is_leg);
          float cov_w = powerplay ? 1.2f : (r.is_leg ? 2.6f : 2.0f);
          float sc = -std::fabs(d_e - want_dist) * 1.4f - ang_err * (pursue_mode ? 0.8f : 1.8f) - d_self * (pursue_mode ? 0.42f : 0.25f) + g_map.cover_density[c] * cov_w;
          for (int ok = 0; ok < 3; ++ok) {
            if (ok == k || !rob[base + ok].alive) continue;
            float da = std::hypot(cx - rob[base + ok].x, cy - rob[base + ok].y);
            if (da < 2.5f) sc -= (2.5f - da) * 2.0f;
          }
          if (sc > best_sc) { best_sc = sc; best_c = c; }
        }
        goal_world = best_c;
        if (r.slot == 0) stance_c = (best_d <= 5.8f) ? ((r.enh_budget[1] > 2.0f) ? 4 : 1) : 0;
      } else {
        // 4 diverse sparring objectives (expressed in attacking-Red coords, mirrored cleanly for Red!)
        static const int kGoalsAttackingRed[4][3] = {
            {11 * H + 7, 11 * H + 3, 14 * H + 10}, // style 0: Brawler Highland + Outpost clash
            {11 * H + 7, 11 * H + 9, 12 * H + 4},  // style 1: EconTempo Highland split pincer
            {11 * H + 3, 11 * H + 7, 11 * H + 3},  // style 2: Objective/Control Outpost siege + Buff flip
            {16 * H + 7, 11 * H + 7, 11 * H + 3},  // style 3: Anchor own Highland while Infantry contest Outpost
        };
        int gw = kGoalsAttackingRed[st][k];
        if (mode == 1) {
          if (own_out_lost && st == 3 && k == 0) {
            gw = 16 * H + 11; // Anchor reclaims own Outpost Territory
          } else if (st == 2 && opp_base_locked) {
            gw = (k == 1) ? (11 * H + 7) : (11 * H + 3);
            if (opp_out_alive) intent_c = 1;
          } else if (powerplay) {
            if (opp_out_unflipped) {
              gw = (k == 1) ? (11 * H + 3) : (11 * H + 7);
              if (opp_out_alive) intent_c = 1;
            } else if (t >= 180.0f && !team[opp].base_armor_open) {
              gw = (k == 1) ? (6 * H + 7) : (5 * H + 4);
            } else if (team[opp].base_armor_open && !full_post(opp, opp)) {
              gw = (k == 1) ? (4 * H + 7) : (6 * H + 7);
              intent_c = 1;
            } else {
              gw = (k == 1) ? (9 * H + 5) : (11 * H + 7);
            }
          } else if (team[opp].out_owner == for_team && t >= 180.0f && !team[opp].base_armor_open && k == 0) {
            gw = 6 * H + 7;
          }
        }
        goal_world = flip ? gw : mirror_cell(gw);
        if (mode == 1 && opp_out_alive && (k == 0 || (st == 2 && k == 2)) && (st == 0 || st == 2)) intent_c = 1;
      }
      out_acts[k * 4 + 0] = flip ? mirror_cell(goal_world) : goal_world;
      out_acts[k * 4 + 1] = stance_c;
      out_acts[k * 4 + 2] = intent_c;
      out_acts[k * 4 + 3] = econ_c;
    }
  }

  void apply_scripted_blue_actions() {
    int32_t acts[12];
    compute_scripted_team_actions(1, blue_script_style, acts);
    for (int k = 0; k < 3; ++k) {
      apply_robot_action(3 + k, acts[k * 4 + 0], acts[k * 4 + 1], acts[k * 4 + 2], acts[k * 4 + 3], true);
    }
  }

  void tick_substep(float dt) {
    t = std::min(duration_s, std::round((t + dt) * 1000.0f) / 1000.0f);
    sample_zones(dt);

    // 1. Periodic gold grants (+100/min for min 1..5, +300 at min 6) + Virtual Heavy Tech Core (/10s continuous gold!)
    if (mode == 1) {
      int cur_min = static_cast<int>(t / 60.0f);
      if (cur_min > last_min_grant && cur_min <= 6) {
        last_min_grant = cur_min;
        float grant = (cur_min == 6) ? 300.0f : 100.0f;
        team[0].gold += grant;
        team[1].gold += grant;
      }

      // Off-field Virtual Heavy / Engineer Tech Core Exchange (correlated Strong vs Weak tiers + fluctuating speed & fail!)
      for (int ti = 0; ti < 2; ++ti) {
        TeamState& ts = team[ti];
        // Continuous official /10s Tech Core gold income
        if (ts.tech_core_income_per_10s > 0.0f) {
          ts.tech_core_income_timer_s += dt;
          while (ts.tech_core_income_timer_s >= 10.0f) {
            ts.tech_core_income_timer_s -= 10.0f;
            ts.gold += ts.tech_core_income_per_10s;
          }
        }
        // Exchange state machine for next Tech Core level (0..3 -> Lv.1..4)
        if (ts.tech_core_cooldown_s > 0.0f) {
          ts.tech_core_cooldown_s = std::max(0.0f, ts.tech_core_cooldown_s - dt);
        } else if (ts.tech_core_level < ts.tech_core_cap_level && ts.tech_core_level < 4) {
          int next_idx = ts.tech_core_level;
          if (t >= kTcUnlock[next_idx]) {
            float req_time = kTcBaseTime[next_idx] * ts.tech_core_time_mult * ts.tech_core_attempt_jitter;
            ts.tech_core_progress_s += dt;
            if (ts.tech_core_progress_s >= req_time) {
              ts.tech_core_progress_s = 0.0f;
              float p_fail = std::clamp(kTcBaseFail[next_idx] * ts.tech_core_fail_scale, 0.02f, 0.72f);
              // Re-sample speed jitter for next attempt so exchange speed genuinely fluctuates!
              ts.tech_core_attempt_jitter = rng.uniform(0.85f, 1.18f);
              if (rng.uniform() < p_fail) {
                ts.tech_core_cooldown_s = 10.0f; // retry_cooldown_s
                float p_dmg = std::clamp(0.22f * ts.tech_core_fail_scale, 0.05f, 0.45f);
                if (rng.uniform() < p_dmg) {
                  ts.tech_core_cap_level = ts.tech_core_level; // Mechanism damaged -> cap locked!
                }
              } else {
                ts.tech_core_level += 1;
                ts.tech_core_income_per_10s += kTcIncStep[next_idx];
                ts.tech_core_cooldown_s = 18.0f; // official cooldown between Tech Core tiers
                // Immediately unlock higher Infantry level caps if XP already accumulated!
                for (int k = 1; k < 3; ++k) sync_infantry_level(rob[ti * 3 + k], true);
              }
            }
          }
        }
        // v13.0: Radar Double Vulnerability ('双倍易伤') progression & trigger
        if (ts.radar_dbl_active_s > 0.0f) ts.radar_dbl_active_s = std::max(0.0f, ts.radar_dbl_active_s - dt);
        if (ts.radar_on && ts.radar_vuln_enabled && ts.radar_dbl_total_earned < 2) {
          bool marked = false;
          for (const auto& r : rob) marked |= r.team != ti && r.alive && r.mark >= 100;
          if (marked) ts.radar_mark_prog += dt;
          if (ts.radar_mark_prog >= 60.0f - 0.0005f) {
            ts.radar_mark_prog = 0;
            ++ts.radar_dbl_total_earned;
            ts.radar_dbl_active_s = 30.0f;
          }
        }
        ts.post_disabled = std::max(0.0f, ts.post_disabled - dt);
        ts.base_disabled = std::max(0.0f, ts.base_disabled - dt);
        // v13.0: Dart System ('飞镖系统') hatch windows & outpost/base burst strikes
        if (ts.recent_dart_hit_s > 0.0f) ts.recent_dart_hit_s = std::max(0.0f, ts.recent_dart_hit_s - dt);
        if (ts.dart_enabled && ts.dart_ammo_rem > 0) {
          int active_w = -1;
          for (int w = 0; w < 2; ++w) {
            if (t >= ts.dart_win_start[w] && t <= ts.dart_win_start[w] + ts.dart_win_dur) {
              active_w = w;
              break;
            }
          }
          if (active_w >= 0) {
            if (ts.dart_cur_win != active_w) {
              ts.dart_cur_win = active_w;
              ts.dart_salvo_fired = 0;
              ts.dart_fire_cd = rng.uniform(2.0f, 3.8f);
            }
            if (ts.dart_salvo_fired < 2 && ts.dart_ammo_rem > 0) {
              ts.dart_fire_cd -= dt;
              if (ts.dart_fire_cd <= 0.0f) {
                ts.dart_fire_cd = rng.uniform(2.2f, 3.6f);
                ts.dart_salvo_fired += 1;
                ts.dart_ammo_rem -= 1;
                if (rng.uniform() < ts.dart_accuracy) {
                  int opp_t = 1 - ti;
                  auto& target = team[opp_t];
                  if (target.outpost_hp > 0 && post_owner(opp_t) == opp_t && !ts.dart_direct_base) {
                    ts.attack_damage += target.outpost_hp;
                    target.outpost_hp = 0;
                    target.post_disabled = 30;
                  } else {
                    // Virtual commander uses the fixed base target.
                    ts.attack_damage += std::min(200.0f, target.base_hp);
                    target.base_hp = std::max(0.0f, target.base_hp - 200.0f);
                    target.base_min_hp = std::min(target.base_min_hp, target.base_hp);
                    target.base_disabled = 30;
                    if (++ts.base_dart_hits == 4) target.base_armor_open = true;
                    const int live = rob[ti*3+1].alive + rob[ti*3+2].alive;
                    for (int k = 1; k < 3; ++k)
                      if (rob[ti*3+k].alive) grant_infantry_xp(rob[ti*3+k], 200.0f / live);
                  }
                  ts.recent_dart_hit_s = 12.0f;
                }
              }
            }
          }
        }
        // v15.5: Official Small/Large Energy Mechanism (Rune) domain randomization (0%..92% activation skill)
        if (ts.rune_buff_s > 0.0f) {
          ts.rune_buff_s = std::max(0.0f, ts.rune_buff_s - dt);
          if (ts.rune_buff_s <= 0.0f) { ts.rune_buff_type = 0; ts.bonus_xp = 0; ts.rune_attack = ts.rune_cooling = 1; }
        }
        if (ts.rune_skill > 0.01f) {
          static constexpr float kRuneWin[5][2] = {{0, 90}, {90, 180}, {180, 255}, {255, 330}, {330, 420}};
          int rw = -1;
          for (int wi = 0; wi < 5; ++wi) {
            if (t >= kRuneWin[wi][0] + ts.rune_try_delay && t < kRuneWin[wi][1]) { rw = wi; break; }
          }
          if (rw >= 0 && rw != ts.rune_last_win && ts.rune_buff_s <= 0) {
            ts.rune_last_win = rw;
            ts.rune_try_delay = rng.uniform(7.0f, 18.0f);
            bool has_alive_inf = (rob[ti * 3 + 1].alive && !rob[ti * 3 + 1].weakened) || (rob[ti * 3 + 2].alive && !rob[ti * 3 + 2].weakened);
            if (has_alive_inf && rng.uniform() < ts.rune_skill) {
              ts.rune_buff_type = (rw >= 2) ? 2 : 1;
              ts.rune_defense = 0.25f;
              if (rw < 2) {
                ts.rune_buff_s = 45;
                ts.bonus_xp = 1200;
              } else {
                // No physical plates in the training kernel. Sample the five
                // optional hits, then use tables 5-22 and 5-23.
                static constexpr float durations[] = {30, 35, 40, 45, 50, 60};
                int extra = 0;
                for (int i = 0; i < 5; ++i) extra += rng.uniform() < ts.rune_skill;
                ts.rune_buff_s = durations[extra];
                const float rings = 1 + 9 * ts.rune_skill;
                ts.rune_attack = rings > 9 ? 3 : (rings > 7 ? 2 : 1.5f);
                ts.rune_cooling = rings > 9 ? 5 : (rings > 8 ? 3 : (rings > 3 ? 2 : 1));
                ts.rune_defense = rings > 9 ? 0.50f : 0.25f;
                const int live = rob[ti*3+1].alive + rob[ti*3+2].alive;
                for (int k = 1; k < 3; ++k)
                  if (rob[ti*3+k].alive) grant_infantry_xp(rob[ti*3+k], 750.0f / live);
              }
            }
          }
        }
      }
    }

    // 2. Timers, respawn, heat cooling, legal-zone healing & ammo buying
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      Robot& r = rob[i];
      if (r.invuln_timer > 0.0f) {
        r.invuln_timer = std::max(0.0f, r.invuln_timer - dt);
        r.weakened_invuln_elapsed += dt;
      }
      if (r.buyback_boost > 0.0f) r.buyback_boost = std::max(0.0f, r.buyback_boost - dt);
      if (r.buyback_gun_lock > 0.0f && (r.buyback_gun_lock -= dt) <= 1e-5f) {
        r.buyback_gun_lock = 0;
        r.weakened = false;
      }
      if (r.remote_heal_cd > 0 && (r.remote_heal_cd -= dt) <= 1e-5f) {
        r.remote_heal_cd = 0;
        float lam = 0.5f + team[r.team].base_hp / 20000.0f;
        if (r.alive) r.hp = std::min(r.max_hp, r.hp + std::round(r.max_hp * 0.6f * lam));
      }
      if (r.stance_cd > 0.0f) r.stance_cd = std::max(0.0f, r.stance_cd - dt);
      if (r.tunnel_cool_timer > 0.0f) r.tunnel_cool_timer = std::max(0.0f, r.tunnel_cool_timer - dt);
      if (r.cross_def_timer > 0.0f) {
        r.cross_def_timer = std::max(0.0f, r.cross_def_timer - dt);
        if (r.cross_def_timer <= 0.0f) { r.cross_combo = false; r.crossing_types = 0; }
      }
      r.time_since_combat += dt;

      if (!r.alive) {
        if (mode == 1) {
          uint16_t sup_b = (r.team == 0) ? Z_RED_SUP : Z_BLUE_SUP;
          float accel = ((g_map.zone_bits[r.cell] & sup_b) || team[r.team].base_hp < 4000.0f) ? 4.0f : 1.0f;
          r.respawn_timer = std::max(0.0f, r.respawn_timer - dt * accel);
          if (r.respawn_timer <= 0.0f) {
            // Free in-place respawn: 10% HP Weakened, 30s invuln!
            r.alive = true;
            r.mark_delta = 0;
            r.weakened = true;
            r.hp = std::max(1.0f, std::round(r.max_hp * 0.10f));
            r.heat = 0.0f;
            r.invuln_timer = 30.0f;
            r.weakened_invuln_elapsed = 0.0f;
            r.was_low_hp = false;
          }
        }
        continue;
      }

      // Sentry enhanced stance 15s cap (+5s CD on depletion) & 180s normal-stance decay tracking
      if (r.slot == 0) {
        if (r.stance >= 3) {
          r.normal_stance_used[r.stance - 3] += dt;
          r.enh_budget[r.stance - 3] = std::max(0.0f, r.enh_budget[r.stance - 3] - dt);
          if (r.enh_budget[r.stance - 3] <= 0.0f) {
            r.stance -= 3;
            r.stance_cd = 5.0f;
          }
        } else if (r.stance >= 0 && r.stance < 3) {
          r.normal_stance_used[r.stance] += dt;
        }
      }

      // Sentry +100 free allowable ammo bank per minute
      if (mode == 1 && r.slot == 0) {
        const int exp_g = static_cast<int>(std::min(t, duration_s - 0.001f) / 60.0f);
        if (exp_g > r.free_ammo_grants) {
          r.free_ammo_bank += static_cast<float>(exp_g - r.free_ammo_grants) * 100.0f;
          r.free_ammo_grants = exp_g;
        }
      }

      // Cooling
      float z_cool = 1.0f;
      if (r.tunnel_cool_timer > 0.0f) z_cool = std::max(z_cool, 1.5f);
      if (team[r.team].rune_buff_s > 0.0f && team[r.team].rune_buff_type == 2) z_cool = std::max(z_cool, team[r.team].rune_cooling);
      if (is_at_own_active_fortress(r)) {
        float d_base = std::max(0.0f, 10000.0f - team[r.team].base_min_hp);
        float w_c = std::min(75.0f, std::floor(d_base / 80.0f));
        z_cool = std::max(z_cool, 1.0f + (w_c / std::max(1.0f, r.cooling)));
      }
      float c_mult = z_cool;
      if (r.slot == 0) {
        float atk_c = (r.normal_stance_used[1] >= 180.0f) ? 2.0f : 3.0f;
        float sc = (r.stance == 1) ? atk_c : ((r.stance == 4) ? 100.0f : 1.0f/3.0f);
        c_mult = (sc < 1.0f) ? (z_cool * sc) : std::max(z_cool, sc);
      }
      float rate = r.cooling * c_mult;
      if (r.slot == 0) rate = std::floor(rate + 1e-4f);
      r.heat = r.stance == 4 ? 0 : std::max(0.0f, r.heat - rate * dt);

      uint16_t zb = zones(r);
      bool at_sup = zb & (r.team ? Z_BLUE_SUP : Z_RED_SUP);
      bool at_base = (zb & (r.team ? Z_BLUE_BASE : Z_RED_BASE)) && team[r.team].base_disabled <= 0;
      bool at_post = friendly_post(r.team, zb);
      if (r.weakened && r.buyback_gun_lock <= 0 && (at_sup || at_base || at_post)) {
        r.weakened = false;
        r.invuln_timer = std::min(r.invuln_timer, std::max(0.0f, 10.0f - r.weakened_invuln_elapsed));
      }
      if (r.weakened) continue;
      if (zb & (r.team ? Z_BLUE_VANT : Z_RED_VANT)) award_crossing(r, 16);
      float lam = 0.5f + team[r.team].base_hp / 20000.0f;
      float sup_rate = (t >= 240 && r.time_since_combat >= 6) ? 0.25f : 0.10f;
      if (at_sup || at_post)
        r.hp = std::min(r.max_hp, r.hp + std::round(r.max_hp * sup_rate * lam * (at_sup ? 1 : 0.5f)) * dt);
      if (at_sup && r.slot == 0) {
        r.ammo += r.free_ammo_bank;
        r.free_ammo_bank = 0;
      }

      // Track successful low-HP retreat & recovery!
      if ((r.hp / r.max_hp) < 0.40f) r.was_low_hp = true;
      if (r.was_low_hp && (r.hp / r.max_hp) >= 0.78f) {
        r.was_low_hp = false;
        r.low_hp_retreats_healed += 1;
        if (r.team == 0) ep_low_hp_heals_r += 1;
      }

      // Auto-rearm infantry. Sentries prefer their free supply allowance.
      if (mode == 1 && r.slot > 0 && is_at_legal_ammo_zone(r)) {
        float cap_rem = std::max(0.0f, 1000.0f - team[r.team].ammo_17mm_bought);
        bool rich_gold = (team[r.team].gold >= 380.0f);
        float thresh = (t < 8.0f) ? 110.0f : (rich_gold ? 140.0f : 80.0f);
        if (r.ammo < thresh && cap_rem >= 10.0f) {
          float want = (t < 8.0f || rich_gold) ? 140.0f : 100.0f;
          float buy = 10 * std::floor(std::min({want, team[r.team].gold, cap_rem}) / 10);
          if (buy >= 10.0f) {
            team[r.team].gold -= buy;
            team[r.team].ammo_17mm_bought += buy;
            r.ammo += buy;
          }
        }
      }
    }

    // Decay legal incoming-damage spatial heatmaps (tau=15s) & robot burst timers (tau=2s)
    const float danger_dec = std::exp(-dt / 15.0f);
    const float burst_dec = std::exp(-dt / 2.0f);
    for (int ti = 0; ti < 2; ++ti) {
      for (int c = 0; c < N; ++c) team[ti].danger_map[c] *= danger_dec;
    }

    // 3. Spin-Top State + Wheel-Leg 1.20s Spin-Down Lockout + Spatial Grid Movement!
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      Robot& r = rob[i];
      r.recent_dmg_2s *= burst_dec;
      r.spindown_recent_timer = std::max(0.0f, r.spindown_recent_timer - dt);
      if (!r.alive) {
        r.is_spinning = false;
        r.spin_down_timer = 0.0f;
        r.vx = 0.0f;
        r.vy = 0.0f;
        continue;
      }
      r.prev_x = r.x;
      r.prev_y = r.y;

      bool has_near_vis = false;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.vis_now[ek] && std::hypot(r.mem_x[ek] - r.x, r.mem_y[ek] - r.y) <= 7.5f) {
          has_near_vis = true; break;
        }
      }
      bool in_duel = (r.time_since_combat < 2.2f) || has_near_vis;
      float cur_tx = g_map.snapped[r.cell][0], cur_ty = g_map.snapped[r.cell][1];
      bool want_move = (r.cell != r.target_cell) || (std::hypot(cur_tx - r.x, cur_ty - r.y) > 0.12f);

      float spin_spd_mult = 1.0f;
      if (r.can_move_spin) {
        // 4-wheel vehicles: spin during active robot duels/incoming fire or when stationary holding an objective in defense!
        bool in_robot_duel = has_near_vis || (r.recent_dmg_2s > 0.5f);
        r.is_spinning = (!r.weakened) && (in_robot_duel || (!want_move && r.slot == 0 && (r.stance == 2 || r.stance == 5)));
        r.spin_down_timer = 0.0f;
      } else {
        // 2-wheel-leg infantry: CANNOT move while spinning; exiting spin triggers 1.20s static spin-down lockout!
        if (r.is_spinning && (want_move || r.weakened)) {
          r.is_spinning = false;
          r.spin_down_timer = 1.20f;
          r.spindown_recent_timer = 2.00f;
        }
        if (r.spin_down_timer > 0.0f) {
          r.spin_down_timer = std::max(0.0f, r.spin_down_timer - dt);
          r.spindown_recent_timer = std::max(r.spindown_recent_timer, 0.80f);
          r.is_spinning = false;
          spin_spd_mult = (r.spin_down_timer > 0.35f)
              ? 0.08f
              : (0.08f + 0.47f * (1.0f - r.spin_down_timer / 0.35f));
        } else if (!want_move && in_duel && !r.weakened) {
          r.is_spinning = true;
        } else {
          r.is_spinning = false;
        }
      }

      if (r.cell == r.target_cell) {
        // Snap smoothly to cell center
        float dx = cur_tx - r.x, dy = cur_ty - r.y;
        float dist = std::hypot(dx, dy);
        if (dist < 0.08f) {
          r.x = cur_tx; r.y = cur_ty; r.z = g_map.snapped[r.cell][2];
          r.is_moving = false;
          r.hold_time_s += dt;
        } else {
          float step = std::min(dist, effective_speed(r) * spin_spd_mult * dt);
          r.x += (dx / dist) * step;
          r.y += (dy / dist) * step;
          r.is_moving = (r.spin_down_timer <= 0.0f);
          r.hold_time_s = 0.0f;
        }
      } else {
        // Dual-Pitch Tunnel Wheel-Leg (is_leg && can_crawl) dynamically takes whichever route is shorter: jump/slope OR tunnel crawl!
        bool use_leg_route = r.is_leg;
        if (r.is_leg && r.can_crawl) {
          float d_leg = g_map.path_dist(r.cell, r.target_cell, true);
          float d_tun = g_map.path_dist(r.cell, r.target_cell, false);
          if (d_tun > 0.0f && (d_leg <= 0.0f || d_tun + 0.5f < d_leg)) {
            use_leg_route = false;
          }
        }
        int nh = g_map.next_hop(r.cell, r.target_cell, use_leg_route);
        if (nh < 0 || nh >= N) {
          r.target_cell = r.cell;
          r.is_moving = false;
          r.vx = 0.0f; r.vy = 0.0f;
          continue;
        }
        float tx = g_map.snapped[nh][0], ty = g_map.snapped[nh][1], tz = g_map.snapped[nh][2];
        float dx = tx - r.x, dy = ty - r.y;
        float dist = std::hypot(dx, dy);
        float spd = effective_speed(r) * spin_spd_mult;
        // Crowding slowdown if bumping directly into an ally (<0.90m ahead)
        int ally_base = r.team * 3;
        for (int k = 0; k < 3; ++k) {
          int ai = ally_base + k;
          if (ai == i || !rob[ai].alive) continue;
          if (std::hypot(rob[ai].x - r.x, rob[ai].y - r.y) < 0.90f) {
            spd *= 0.78f;
            break;
          }
        }
        float step = spd * dt;
        r.is_moving = (r.spin_down_timer <= 0.0f);
        r.hold_time_s = 0.0f;
        if (r.hop_start < 0) r.hop_start = t - dt;
        if (step >= dist) {
          cross_hop(r, nh, use_leg_route);
          r.x = tx; r.y = ty; r.z = tz;
          r.cell = nh;
        } else {
          r.x += (dx / dist) * step;
          r.y += (dy / dist) * step;
        }
      }
      r.vx = (r.x - r.prev_x) / dt;
      r.vy = (r.y - r.prev_y) / dt;
      if (r.team == 0) ep_visitation_r[r.cell] += dt;
    }

    // Update perception after movement
    update_perception(dt);

    // 4. Real Symmetric FPS Combat: Single-Turret Yaw + Pre-Aim + Body-Blocking + Crossfire Geometry!
    // Target selection per robot: kind 0=none, 1=robot (tgt=0..5), 2=outpost (tgt=opp_team), 3=base (tgt=opp_team)
    int eng_kind[NUM_ROBOTS] = {0, 0, 0, 0, 0, 0};
    int eng_tgt[NUM_ROBOTS] = {-1, -1, -1, -1, -1, -1};
    float eng_dist[NUM_ROBOTS] = {0};
    float eng_ang[NUM_ROBOTS] = {0}; // angle from target -> shooter (for crossfire spread!)
    int focus_cnt[NUM_ROBOTS] = {0, 0, 0, 0, 0, 0};

    for (int i = 0; i < NUM_ROBOTS; ++i) {
      Robot& r = rob[i];
      if (!r.alive || r.weakened || r.buyback_gun_lock > 0.0f || r.fire_intent == 2) continue;
      float fort_res = 0.0f;
      if (is_at_own_active_fortress(r)) {
        float d_base = std::max(0.0f, 10000.0f - team[r.team].base_min_hp);
        float cap = std::min(500.0f, 100.0f + std::floor(d_base / 15.0f));
        fort_res = std::max(0.0f, cap - team[r.team].fortress_reserve_used);
      }
      if (r.ammo <= 0.5f && fort_res <= 0.5f) continue;

      int opp = 1 - r.team;
      int opp_base = opp * 3;
      // Find best visible enemy robot within realistic 5.0m 17mm auto-aim envelope
      int best_e = -1;
      float best_escore = -1e9f;
      float best_edist = 1e9f;
      for (int k = 0; k < 3; ++k) {
        int ei = opp_base + k;
        const Robot& e = rob[ei];
        if (!e.alive || e.invuln_timer > 0.0f || !r.vis_now[k]) continue;
        float d = std::hypot(e.x - r.x, e.y - r.y);
        if (d > 5.0f) continue;
        // Anti-tank-bait target scoring: never dump ammo into a 99%-shielded enh_defense Sentry when unshielded Infantry/Outpost exist!
        float tank_pen = (e.slot == 0 && e.stance == 5) ? -12.0f : ((e.slot == 0 && e.stance == 2 && e.is_spinning) ? -2.2f : 0.0f);
        float sc = -d + (1.0f - e.hp / e.max_hp) * 4.0f + ((r.locked_enemy == ei) ? 0.6f : 0.0f) + tank_pen;
        if (sc > best_escore) { best_escore = sc; best_e = ei; best_edist = d; }
      }

      // Check structure targets (full match only, realistic 5.0m auto-aim envelope)
      bool can_out = false, can_base = false;
      float d_out = 99.0f, d_base = 99.0f;
      int out_site = opp;
      if (mode == 1) {
        for (int site = 0; site < 2; ++site) {
          if (team[site].outpost_hp <= 0 || post_owner(site) == r.team) continue;
          uint8_t m_out = (site == 0) ? g_map.los_red_out[r.cell] : g_map.los_blue_out[r.cell];
          if (m_out) {
            float ox = (site == 0) ? 10.976f : 17.024f;
            float oy = (site == 0) ? 3.600f : 11.400f;
            float distance = std::hypot(r.x - ox, r.y - oy);
            // Official Outpost rotating armor sits +0.96m high: hugging pillar (<1.8m) exceeds pitch; >5.0m drops auto-aim accuracy!
            if (distance >= 1.8f && distance <= 5.0f && distance < d_out) {
              d_out = distance; can_out = true; out_site = site;
            }
          }
        }
        if (team[opp].base_armor_open && !full_post(opp, opp)) {
          uint8_t m_b = (opp == 0) ? g_map.los_red_base[r.cell] : g_map.los_blue_base[r.cell];
          if (m_b) {
            float bx = (opp == 0) ? 2.411f : 25.589f;
            float by = 7.500f;
            d_base = std::hypot(r.x - bx, r.y - by);
            if (d_base <= 5.2f) can_base = true;
          }
        }
      }

      // v15 Role-aware RMUC 2027 Outpost/Robot/Base arbitration (1:1 with Godot robot_controller.gd!):
      // - Sentry (free ammo + Attack 3x cooling) is the PRIMARY Outpost breaker!
      // - Infantry (gold-bought ammo + slow 5/s cooling) only shoots Outpost as a last resort!
      bool out_finish = can_out && (team[out_site].outpost_hp <= 250.0f);
      bool allow_out_fire = false;
      if (can_out) {
        if (r.slot == 0 || out_finish) {
          allow_out_fire = true;
        } else if (r.fire_intent == 1 && best_e < 0 && r.ammo >= 40.0f) {
          const Robot& own_sen = rob[r.team * 3];
          float ox = (opp == 0) ? 10.976f : 17.024f;
          float oy = (opp == 0) ? 3.600f : 11.400f;
          bool sen_ready = own_sen.alive && !own_sen.weakened && (std::hypot(own_sen.x - ox, own_sen.y - oy) <= 9.0f);
          if (!sen_ready) allow_out_fire = true;
        }
      }
      float close_def_d = (r.slot == 0) ? 4.8f : 5.8f;
      bool best_e_is_tank_bait = (best_e >= 0 && rob[best_e].slot == 0 &&
                                  (rob[best_e].stance == 5 || (rob[best_e].stance == 2 && rob[best_e].is_spinning)) &&
                                  best_edist >= 2.2f && r.hp >= r.max_hp * 0.50f);
      bool best_e_close_threat = (best_e >= 0 && ((best_edist <= 4.5f && !best_e_is_tank_bait) || (rob[best_e].hp / rob[best_e].max_hp < 0.45f)));
      if (r.fire_intent == 1) { // siege
        if (best_e >= 0 && best_edist <= close_def_d && !out_finish && !(r.slot == 0 && allow_out_fire && best_e_is_tank_bait)) {
          eng_kind[i] = 1; eng_tgt[i] = best_e; eng_dist[i] = best_edist;
        } else if (allow_out_fire) {
          eng_kind[i] = 2; eng_tgt[i] = out_site; eng_dist[i] = d_out;
        } else if (can_base) {
          eng_kind[i] = 3; eng_tgt[i] = opp; eng_dist[i] = d_base;
        } else if (best_e >= 0) {
          eng_kind[i] = 1; eng_tgt[i] = best_e; eng_dist[i] = best_edist;
        }
      } else { // combat
        if (r.slot == 0 && allow_out_fire && ((d_out <= 5.8f && r.hp >= r.max_hp * 0.50f && !best_e_close_threat) || best_e < 0 || (best_e_is_tank_bait && rob[best_e].stance == 5))) {
          eng_kind[i] = 2; eng_tgt[i] = out_site; eng_dist[i] = d_out;
        } else if (best_e >= 0) {
          eng_kind[i] = 1; eng_tgt[i] = best_e; eng_dist[i] = best_edist;
        } else if (allow_out_fire) {
          eng_kind[i] = 2; eng_tgt[i] = out_site; eng_dist[i] = d_out;
        } else if (can_base) {
          eng_kind[i] = 3; eng_tgt[i] = opp; eng_dist[i] = d_base;
        }
      }

      if (eng_kind[i] == 1) {
        const Robot& e = rob[eng_tgt[i]];
        eng_ang[i] = std::atan2(r.y - e.y, r.x - e.x);
        focus_cnt[eng_tgt[i]] += 1;
      }
    }

    // Snapshot pre-damage vulnerability for pursuit kill attribution + legal incoming-DPS accumulators
    bool e_was_vuln_pre[NUM_ROBOTS] = {false, false, false, false, false, false};
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      e_was_vuln_pre[i] = rob[i].alive && (
          (rob[i].hp / rob[i].max_hp) < 0.50f ||
          (!rob[i].is_spinning && (rob[i].spin_down_timer > 0.0f || rob[i].is_moving)));
    }
    float team_dmg_in[2] = {0.0f, 0.0f};
    int team_exposed_cnt[2] = {0, 0};
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      if (rob[i].alive && focus_cnt[i] > 0) team_exposed_cnt[rob[i].team] += 1;
    }

    // Turret slew + Pre-Aim + Real 20Hz Fire-Control Gating + Body-Block + Crossfire damage resolution!
    for (int i = 0; i < NUM_ROBOTS; ++i) {
      Robot& r = rob[i];
      if (!r.alive) continue;

      if (eng_kind[i] == 0) {
        r.locked_enemy = -1;
        // Pre-aim turret toward closest remembered enemy (or forward lane) while holding angle!
        int best_m = -1;
        float best_age = 12.0f;
        for (int k = 0; k < 3; ++k) {
          if (r.mem_cell[k] >= 0 && r.mem_age[k] < best_age) {
            best_age = r.mem_age[k]; best_m = k;
          }
        }
        float want_yaw = (best_m >= 0) ? std::atan2(r.mem_y[best_m] - r.y, r.mem_x[best_m] - r.x)
                                       : ((r.team == 0) ? 0.0f : static_cast<float>(kPi));
        float diff = wrap_angle(want_yaw - r.turret_yaw);
        float max_slew = 8.5f * dt;
        r.turret_yaw = wrap_angle(r.turret_yaw + std::clamp(diff, -max_slew, max_slew));
        r.aim_settle = (!r.is_moving && r.hold_time_s >= 1.0f) ? 1.0f : 0.55f;
        continue;
      }

      float tx = 0.0f, ty = 0.0f;
      if (eng_kind[i] == 1) { tx = rob[eng_tgt[i]].x; ty = rob[eng_tgt[i]].y; }
      else if (eng_kind[i] == 2) { tx = (eng_tgt[i] == 0) ? 10.976f : 17.024f; ty = (eng_tgt[i] == 0) ? 3.600f : 11.400f; }
      else { tx = (eng_tgt[i] == 0) ? 2.411f : 25.589f; ty = 7.500f; }

      float aim_yaw = std::atan2(ty - r.y, tx - r.x);
      float yaw_err = wrap_angle(aim_yaw - r.turret_yaw);
      float abs_err = std::fabs(yaw_err);
      float max_slew = 8.5f * dt;
      r.turret_yaw = wrap_angle(r.turret_yaw + std::clamp(yaw_err, -max_slew, max_slew));

      bool pre_aimed = (!r.is_moving && r.hold_time_s >= 1.0f && abs_err < 0.45f);
      if (eng_kind[i] == 1 && r.locked_enemy != eng_tgt[i]) {
        r.locked_enemy = eng_tgt[i];
        r.aim_settle = pre_aimed ? 1.0f : 0.55f;
      }
      if (abs_err > 0.24f) {
        r.aim_settle = std::max(0.55f, r.aim_settle - 0.8f * dt);
        continue;
      }
      r.aim_settle = std::min(1.0f, r.aim_settle + (pre_aimed ? 4.0f : 1.30f) * dt);
      if (r.team == 0 && pre_aimed && eng_kind[i] == 1) step_preaim_shots_r += dt;

      // Pure 20Hz Mechanical Firing + Real Official Slow Cooling (NO artificial spinning rate throttling!)
      // Sustained fire is governed purely by official heat_limit & slow cooling (5->20/s Burst Infantry);
      // Spin vs Static lethality comes purely from real physical armor-plate exposure & hit probability!
      float want_hz = 20.0f;
      float base_hit = 0.80f;
      if (eng_kind[i] == 1) {
        const Robot& tgt_e = rob[eng_tgt[i]];
        if (tgt_e.is_spinning) {
          base_hit = 0.36f; // Spinning 4-plate armor exposure (no artificial fire-rate throttle!)
        } else if (tgt_e.is_moving && tgt_e.spin_down_timer <= 0.0f) {
          base_hit = 0.72f; // Moving non-spinning target (e.g. sprinting Wheel-Leg)
        } else {
          base_hit = 0.94f; // Static or Wheel-Leg 1.20s spin-down: near-100% 20Hz burst melt!
        }
      }
      float heat_cost = 10.0f;
      if (r.slot == 0 && r.stance == 4) {
        heat_cost = 0.0f; // Sentry enh_attack: 0 heat infinite 20Hz burst!
      }

      // Fortress reserve ammo availability
      float fort_rem = 0.0f;
      if (is_at_own_active_fortress(r)) {
        float d_base = std::max(0.0f, 10000.0f - team[r.team].base_min_hp);
        float cap = std::min(500.0f, 100.0f + std::floor(d_base / 15.0f));
        fort_rem = std::max(0.0f, cap - team[r.team].fortress_reserve_used);
      }
      float shots = std::min(want_hz * dt, r.ammo + fort_rem);
      if (heat_cost > 0.0f) {
        float heat_cap_shots = std::max(0.0f, (r.heat_limit - r.heat) / heat_cost);
        shots = std::min(shots, heat_cap_shots);
      }
      shots = std::floor(shots + 1e-5f);
      if (shots < 1) continue;

      r.heat = std::min(r.heat_limit, r.heat + shots * heat_cost);
      float use_f = std::min(shots, fort_rem);
      team[r.team].fortress_reserve_used += use_f;
      r.ammo = std::max(0.0f, r.ammo - (shots - use_f));
      r.time_since_combat = 0.0f;
      if (r.slot > 0) grant_infantry_xp(r, shots * 1.0f); // Official +1 XP/shot!

      // Realistic 4.5-7.0m range dropoff + real 3D point-blank (<1.50m) gun-depression / muzzle-clip blindspot!
      float dist = eng_dist[i];
      float rf = 1.0f;
      if (dist > 4.5f) {
        float frac = std::min(1.0f, (dist - 4.5f) / 2.5f);
        rf = std::max(team[r.team].range_floor, 1.0f - (1.0f - team[r.team].range_floor) * frac);
      } else if (eng_kind[i] == 1 && dist < 1.50f) {
        // Point-blank contact (<1.50m): barrel/pitch blindspot + RMUC anti-ramming penalty zone
        float p_frac = std::clamp((dist - 0.80f) / 0.70f, 0.0f, 1.0f);
        rf = 0.15f + 0.85f * p_frac;
      }

      if (eng_kind[i] == 1) {
        int ei = eng_tgt[i];
        Robot& e = rob[ei];

        // 1) REAL Godot-aligned body-block occlusion (bullets CANNOT magically pass through a teammate's chassis!)
        float bb_mult = 1.0f;
        int ally_base = r.team * 3;
        float vx = e.x - r.x, vy = e.y - r.y;
        float vlen2 = std::max(1e-4f, vx * vx + vy * vy);
        float vlen = std::sqrt(vlen2);
        for (int k = 0; k < 3; ++k) {
          int ai = ally_base + k;
          if (ai == i || !rob[ai].alive) continue;
          float ax = rob[ai].x - r.x, ay = rob[ai].y - r.y;
          float da = std::hypot(ax, ay);
          float proj = (ax * vx + ay * vy) / vlen2;
          float perp = std::fabs(ax * vy - ay * vx) / vlen;
          if (proj > 0.02f && proj < 0.98f && perp < 0.55f) {
            bb_mult = 0.08f; // Ally chassis physically blocks our line of fire!
            break;
          }
          // Same-spot crowding / elbow-to-elbow same firing lane (<1.55m & <30 deg)
          if (eng_kind[ai] == 1 && eng_tgt[ai] == ei) {
            float dth = std::fabs(wrap_angle(eng_ang[i] - eng_ang[ai]));
            if (da < 1.55f && dth < 0.52f) {
              float my_d = std::hypot(r.x - e.x, r.y - e.y);
              float al_d = std::hypot(rob[ai].x - e.x, rob[ai].y - e.y);
              if (my_d > al_d - 0.10f || i > ai) {
                bb_mult = std::min(bb_mult, 0.20f);
              } else {
                bb_mult = std::min(bb_mult, 0.75f);
              }
            }
          }
        }
        if (r.team == 0 && bb_mult < 0.95f) {
          step_bodyblock_shots_r += dt;
          ep_bodyblock_shots_r += dt;
        }

        // 2) Real Single-Turret Orientation & True Multi-Lane Crossfire Geometry!
        float off_turret = std::fabs(wrap_angle(eng_ang[i] - e.turret_yaw));
        float xf_mult = (off_turret < 0.70f) ? 0.84f : (0.84f + 0.46f * std::min(1.0f, (off_turret - 0.70f) / 0.87f));
        if (focus_cnt[ei] >= 2) {
          float max_dth = 0.0f;
          for (int k = 0; k < 3; ++k) {
            int ai = ally_base + k;
            if (ai == i || eng_kind[ai] != 1 || eng_tgt[ai] != ei) continue;
            float dth = std::fabs(wrap_angle(eng_ang[i] - eng_ang[ai]));
            if (dth > max_dth) max_dth = dth;
          }
          if (r.team == 0) {
            step_multi_shots_r += dt;
            ep_multi_shots_r += dt;
          }
          if (max_dth >= 0.785f) { // >= 45 deg true crossfire!
            float s = std::sin(std::min(max_dth, static_cast<float>(kPi * 0.5)));
            xf_mult = std::max(xf_mult, 1.05f + 0.25f * s);
            if (r.team == 0) {
              step_crossfire_shots_r += dt;
              ep_crossfire_shots_r += dt;
            }
          }
        }

        float elev_m = (std::fabs(r.z - e.z) > 0.30f && dist < 3.8f) ? 0.78f : 1.0f;
        float hit_prob = std::clamp(
            base_hit * team[r.team].aim_skill * r.aim_settle * rf * elev_m * bb_mult * xf_mult,
            0.05f, 0.98f);
        const int shooter_level = r.level;
        const float per_hit = std::round(20.0f * team[r.team].rune_attack * defense_mult(e));
        float dmg = std::min(e.hp, shots * per_hit * hit_prob);
        team[r.team].attack_damage += dmg;
        e.hp = std::max(0.0f, e.hp - dmg);
        if (dmg > 0) e.time_since_combat = 0.0f;
        r.dmg_dealt_robots += dmg;
        if (r.slot > 0) grant_infantry_xp(r, dmg * 4.0f); // Official +4 XP/robot dmg!
        e.dmg_taken_robots += dmg;
        e.recent_dmg_2s += dmg;
        team_dmg_in[e.team] += dmg;
        team[e.team].danger_map[e.cell] = std::min(1.0f, team[e.team].danger_map[e.cell] + dmg / 100.0f);

        if (e.hp <= 0.0f && e.alive) {
          e.alive = false;
          e.heat = e.tunnel_cool_timer = e.cross_def_timer = e.remote_heal_cd = 0;
          e.cross_combo = false;
          e.crossing_types = 0;
          e.card_origin = -1;
          e.hop_start = -1;
          e.death_time_s = t;
          e.weakened = false;
          e.was_low_hp = false;
          e.is_spinning = false;
          e.spin_down_timer = 0.0f;
          e.recent_dmg_2s = 0.0f;
          r.kills += 1;
          if (r.slot > 0) {
            int victim_level = e.slot == 0 ? 1 : e.level;
            float lvl_diff = static_cast<float>(std::max(0, victim_level - shooter_level));
            grant_infantry_xp(r, 50.0f * victim_level * (1.0f + 0.2f * lvl_diff)); // Official kill XP!
          }
          e.deaths += 1;
          if (r.team == 0) {
            ep_kills_r += 1;
            if (e_was_vuln_pre[ei]) ep_pursuit_kills_r += 1;
          } else {
            ep_kills_b += 1;
            if (e.is_leg && e.spindown_recent_timer > 0.0f) ep_spindown_deaths_r += 1;
          }
          e.spindown_recent_timer = 0.0f;
          if (mode == 1) {
            float lam_e = std::clamp(1.0f - (10000.0f - team[e.team].base_hp) / 20000.0f, 0.5f, 1.0f);
            float raw_rs = 10.0f + t / 10.0f + 20.0f * static_cast<float>(e.buyback_count);
            e.respawn_timer = std::round(raw_rs / lam_e);
          } else {
            e.respawn_timer = 999.0f; // Skirmish: dead for round!
          }
        }
      } else if (eng_kind[i] == 2) {
        int opp = eng_tgt[i];
        // Official RMUC 2027 Outpost: 3 rotating armor plates at 0.8*pi rad/s + Tech Core Lv.3/4 building defense (1:1 with Godot!)
        float hit_s = std::clamp(0.58f * team[r.team].aim_skill * rf, 0.15f, 0.90f);
        float tc_def_o = building_defense(post_owner(opp));
        if (team[opp].outpost_hp > 0.0f && post_owner(opp) != r.team) {
          float dmg = std::min(team[opp].outpost_hp, shots * 20.0f * team[r.team].rune_attack * (1.0f - tc_def_o) * hit_s);
          team[r.team].attack_damage += dmg;
          team[opp].outpost_hp = std::max(0.0f, team[opp].outpost_hp - dmg);
          r.dmg_dealt_struct += dmg;
          if (r.slot > 0) grant_infantry_xp(r, dmg * 2.0f); // Official +2 XP/outpost dmg!
          if (team[opp].outpost_hp <= 0.0f) {
            r.outposts_destroyed += 1;
            if (r.team == 0) ep_outpost_kills_r += 1;
          }
        }
      } else if (eng_kind[i] == 3) {
        int opp = eng_tgt[i];
        if (team[opp].base_armor_open && !full_post(opp, opp)) {
          float hit_s = std::clamp(0.78f * team[r.team].aim_skill * rf, 0.15f, 0.96f);
          float dmg = std::min(team[opp].base_hp, shots * 20.0f * team[r.team].rune_attack * (1.0f - building_defense(opp)) * hit_s);
          team[r.team].attack_damage += dmg;
          team[opp].base_hp = std::max(0.0f, team[opp].base_hp - dmg);
          if (r.slot > 0) grant_infantry_xp(r, dmg * 0.5f); // Official +0.5 XP/base dmg!
          team[opp].base_min_hp = std::min(team[opp].base_min_hp, team[opp].base_hp);
          r.dmg_dealt_struct += dmg;
        }
      }
    }

    // Update strictly legal own-team incoming DPS EMA (tau=12s while exposed, slow memory decay tau=45s otherwise)
    const float ema_alpha = dt / 12.0f;
    const float ema_idle_dec = std::exp(-dt / 45.0f);
    for (int ti = 0; ti < 2; ++ti) {
      if (team_exposed_cnt[ti] > 0 || team_dmg_in[ti] > 0.01f) {
        float inst_dps = (team_dmg_in[ti] / dt) / static_cast<float>(std::max(1, team_exposed_cnt[ti]));
        team[ti].incoming_dps_ema = (1.0f - ema_alpha) * team[ti].incoming_dps_ema + ema_alpha * inst_dps;
      } else {
        team[ti].incoming_dps_ema *= ema_idle_dec;
      }
    }

    // Table 5-21. A destroyed post initially leaves the defenders in temporary
    // control. The attacking side can also gain temporary control before the kill.
    if (mode == 1) {
      for (int side = 0; side < 2; ++side) {
        TeamState& ts = team[side];
        const int out = side ? Z_BLUE_OUT : Z_RED_OUT, strip = side ? Z_BLUE_CBUFF : Z_RED_CBUFF;
        const int base = side ? Z_BLUE_BASE : Z_RED_BASE, fort = side ? Z_BLUE_FORT : Z_RED_FORT;
        bool post_in[2] = {}, base_in[2] = {};
        ts.fortress_breach_prog = 0;
        for (auto& r : rob) {
          if (r.alive && !r.weakened) {
            const int z = zones(r);
            post_in[r.team] |= (z & out) || ((z & strip) && ts.central_team == r.team);
            const bool eligible = r.team == side ? is_at_own_active_fortress(r)
                : t >= 180 && ts.out_owner == r.team;
            base_in[r.team] |= (z & base) || ((z & fort) && eligible);
          }
          if (r.team == side || ts.base_armor_open) continue;
          if (is_breaching_enemy_fortress(r)) {
            r.breach_pause = 0;
            r.breach_s += dt;
            if (r.breach_s >= 10.0f - 1e-4f) {
              ts.base_armor_open = true;
              r.fortress_breaches += 1;
            }
          } else if (r.breach_s > 0 && (r.breach_pause += dt) > 3.0001f) {
            r.breach_s = 0;
          }
          ts.fortress_breach_prog = ts.base_armor_open ? 0 : std::max(ts.fortress_breach_prog, r.breach_s);
        }
        auto advance = [dt](int& owner, bool& temporary, float& progress, const bool* in) {
          if (in[0] && in[1]) {
            if (temporary) progress = 0;
            return;
          }
          if (temporary) progress = in[owner] ? 0.0f : progress + dt;
          else progress = std::max(0.0f, progress + (in[1 - owner] ? dt : -dt));
          if (progress >= 5.0f - 1e-4f) {
            owner = 1 - owner;
            temporary = !temporary;
            progress = 0;
          }
        };
        if (ts.outpost_hp <= 0 && !ts.out_temp && ts.out_owner == post_owner(side)) {
          ts.out_temp = true;
          ts.out_cap_prog = 0;
        }
        if (ts.outpost_hp <= 0 && ts.out_owner != post_owner(side)) {
          ts.out_temp = false;
          ts.out_cap_prog = 0;
        } else {
          advance(ts.out_owner, ts.out_temp, ts.out_cap_prog, post_in);
        }
        if (ts.outpost_hp <= 0 && !ts.out_temp) {
          ts.outpost_hp = 500;
          ts.post_owner = ts.out_owner;
        }
        advance(ts.base_owner, ts.base_temp, ts.base_cap_prog, base_in);
      }

      // Control degree ticks
      if (team[0].out_owner == 0 && team[1].out_owner == 0) team[0].control += 1.0f * dt;
      else if (team[0].out_owner == 1 && team[1].out_owner == 1) team[1].control += 1.0f * dt;
      if (team[0].base_owner == 0 && team[1].base_owner == 0) team[0].control += 3.0f * dt;
      else if (team[0].base_owner == 1 && team[1].base_owner == 1) team[1].control += 3.0f * dt;
    }

    // 6. Track inter-ally spread metric for Red squad
    int alive_r = 0;
    int ar[3];
    for (int k = 0; k < 3; ++k) if (rob[k].alive) ar[alive_r++] = k;
    if (alive_r >= 2) {
      float sum_d = 0.0f; int cnt_p = 0;
      for (int a = 0; a < alive_r; ++a)
        for (int b = a + 1; b < alive_r; ++b) {
          sum_d += std::hypot(rob[ar[a]].x - rob[ar[b]].x, rob[ar[a]].y - rob[ar[b]].y);
          cnt_p += 1;
        }
      float avg_s = sum_d / static_cast<float>(cnt_p);
      step_spread_sum_r += avg_s;
      step_spread_cnt += 1;
      ep_spread_sum_r += avg_s;
      ep_spread_cnt += 1;
    }

    // 7. Termination check
    if (mode == 0) {
      int r_al = (rob[0].alive ? 1 : 0) + (rob[1].alive ? 1 : 0) + (rob[2].alive ? 1 : 0);
      int b_al = (rob[3].alive ? 1 : 0) + (rob[4].alive ? 1 : 0) + (rob[5].alive ? 1 : 0);
      if (r_al == 0 || b_al == 0 || t >= duration_s - 1e-4f) {
        done = true;
        float r_hp = (rob[0].alive ? rob[0].hp : 0) + (rob[1].alive ? rob[1].hp : 0) + (rob[2].alive ? rob[2].hp : 0);
        float b_hp = (rob[3].alive ? rob[3].hp : 0) + (rob[4].alive ? rob[4].hp : 0) + (rob[5].alive ? rob[5].hp : 0);
        if (r_al > b_al) winner = 0;
        else if (b_al > r_al) winner = 1;
        else if (r_hp > b_hp + 5.0f) winner = 0;
        else if (b_hp > r_hp + 5.0f) winner = 1;
        else winner = -1;
      }
    } else {
      if (team[0].base_hp <= 0.0f) { done = true; winner = 1; }
      else if (team[1].base_hp <= 0.0f) { done = true; winner = 0; }
      else if (t >= duration_s - 1e-4f) {
        done = true;
        float diff = team[0].control - team[1].control;
        if (std::abs(diff) < 1e-4f) diff = team[0].attack_damage - team[1].attack_damage;
        if (std::abs(diff) < 1e-4f) {
          diff = 0;
          for (const auto& r : rob) if (r.alive) diff += r.team == 0 ? r.hp : -r.hp;
        }
        winner = std::abs(diff) < 1e-4f ? -1 : (diff > 0 ? 0 : 1);
      }
    }
  }

  // Write canonical ego-mirrored observations for team `for_team` (0=Red, 1=Blue)
  // spatial_out: [3, 18, 28, 15], vec_out: [3, 48], cell_mask_out: [3, 420], stance_mask_out: [3, 6], econ_mask_out: [3, 3]
  void write_team_obs(
      int for_team,
      float* spatial_out,
      float* vec_out,
      float* cell_mask_out,
      float* stance_mask_out,
      float* econ_mask_out) const {
    const bool flip = (for_team == 1);
    const int base = for_team * 3;
    const int opp = 1 - for_team;

    for (int k = 0; k < 3; ++k) {
      const Robot& r = rob[base + k];
      float* sp = spatial_out + k * (OBS_CH * N);
      float* vc = vec_out + k * OBS_VEC;
      float* cm = cell_mask_out + k * N;
      float* sm = stance_mask_out + k * 6;
      float* em = econ_mask_out + k * 3;
      std::memset(sp, 0, OBS_CH * N * sizeof(float));
      std::memset(vc, 0, OBS_VEC * sizeof(float));
      std::memset(cm, 0, N * sizeof(float));

      auto to_ego = [&](int wc) -> int { return flip ? mirror_cell(wc) : wc; };
      auto to_world = [&](int ec) -> int { return flip ? mirror_cell(ec) : ec; };

      // Stance mask [6]
      if (r.slot == 0) {
        if (!r.alive || r.weakened || r.stance_cd > 0.0f) {
          for (int s = 0; s < 6; ++s) {
            sm[s] = (s == r.stance) ? 1.0f : 0.0f;
          }
        } else {
          for (int s = 0; s < 6; ++s) {
            sm[s] = (s < 3 || r.enh_budget[s - 3] > 0.1f) ? 1.0f : 0.0f;
          }
        }
      } else {
        sm[0] = 1.0f;
        for (int s = 1; s < 6; ++s) sm[s] = 0.0f;
      }

      // Econ mask [3]: hold, buyback (disciplined early-game & ammo-pad economy!), remote_heal
      em[0] = 1.0f;
      bool own_urgent = (team[for_team].outpost_hp > 0.0f && team[for_team].outpost_hp < 500.0f) ||
                        (team[for_team].fortress_breach_prog > 0.5f) || team[for_team].base_armor_open;
      bool early_bb_ok = (t >= 60.0f) || own_urgent;
      float ammo_reserve_pad = (t < 180.0f && !own_urgent && r.respawn_timer < 20.0f) ? 140.0f : 0.0f;
      em[1] = (mode == 1 && !r.alive && early_bb_ok && team[for_team].gold >= buyback_cost_for(r) + ammo_reserve_pad) ? 1.0f : 0.0f;
      em[2] = (mode == 1 && r.alive && !r.weakened && r.time_since_combat >= 6.0f && r.remote_heal_cd <= 0.0f &&
               r.hp < r.max_hp && team[for_team].gold >= (50.0f + std::ceil(t / 3.0f))) ? 1.0f : 0.0f;

      // Collect teammates & known/remembered enemy cells
      int ally_idx[2];
      int na = 0;
      for (int ak = 0; ak < 3; ++ak) if (ak != k) ally_idx[na++] = base + ak;

      int known_e_cells[3];
      int n_known_e = 0;
      int primary_e_cell = -1;
      float primary_e_d = 1e9f;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.mem_cell[ek] >= 0 && r.mem_age[ek] < 8.0f) {
          known_e_cells[n_known_e++] = r.mem_cell[ek];
          float d = std::hypot(r.mem_x[ek] - r.x, r.mem_y[ek] - r.y);
          if (d < primary_e_d) { primary_e_d = d; primary_e_cell = r.mem_cell[ek]; }
        }
      }

      // Precompute ally firing angles to primary_e_cell for pure-geometry Crossfire Opportunity channel!
      float ally_ang[2] = {0.0f, 0.0f};
      bool ally_has_line[2] = {false, false};
      if (primary_e_cell >= 0) {
        float ex = g_map.snapped[primary_e_cell][0], ey = g_map.snapped[primary_e_cell][1];
        for (int a = 0; a < 2; ++a) {
          const Robot& al = rob[ally_idx[a]];
          if (al.alive && !al.weakened) {
            // Use ally's target cell if within 7.5m of enemy, else current cell!
            int ref_c = (std::hypot(g_map.snapped[al.target_cell][0] - ex, g_map.snapped[al.target_cell][1] - ey) <= 7.5f)
                            ? al.target_cell : al.cell;
            float da = std::hypot(g_map.snapped[ref_c][0] - ex, g_map.snapped[ref_c][1] - ey);
            if (da <= 8.0f) {
              ally_ang[a] = std::atan2(g_map.snapped[ref_c][1] - ey, g_map.snapped[ref_c][0] - ex);
              ally_has_line[a] = true;
            }
          }
        }
      }

      uint16_t own_sup_b = flip ? Z_BLUE_SUP : Z_RED_SUP;
      uint16_t enemy_sup_b = flip ? Z_RED_SUP : Z_BLUE_SUP;
      uint16_t own_base_b = flip ? Z_BLUE_BASE : Z_RED_BASE;
      uint16_t own_out_b = flip ? Z_BLUE_OUT : Z_RED_OUT;
      uint16_t opp_out_b = flip ? Z_RED_OUT : Z_BLUE_OUT;
      uint16_t own_cb_b = flip ? Z_BLUE_CBUFF : Z_RED_CBUFF;
      uint16_t opp_cb_b = flip ? Z_RED_CBUFF : Z_BLUE_CBUFF;
      uint16_t own_fort_b = flip ? Z_BLUE_FORT : Z_RED_FORT;
      uint16_t opp_fort_b = flip ? Z_RED_FORT : Z_BLUE_FORT;
      uint16_t own_vant_b = flip ? Z_BLUE_VANT : Z_RED_VANT;
      bool own_fort_act = (team[for_team].out_owner != for_team);
      bool opp_fort_breachable = (
          mode == 1 && t >= 180 && team[opp].out_owner == for_team &&
          (team[opp].base_owner != for_team || (t >= 180.0f && !team[opp].base_armor_open)));

      // Strictly legal own-robot rearm & full-HP Supply exit guards (1:1 with rl_sentry_bridge.py!)
      const uint16_t r_cur_zb = g_map.zone_bits[r.cell];
      const bool on_capturing_obj = (mode == 1) && (
          ((r_cur_zb & (opp_out_b | opp_cb_b)) != 0 && team[opp].out_owner != for_team) ||
          ((r_cur_zb & (own_out_b | own_cb_b)) != 0 && (team[for_team].out_owner != for_team || team[for_team].outpost_hp <= 0.0f)) ||
          ((r_cur_zb & opp_fort_b) != 0 && opp_fort_breachable));
      const bool sen_dry_rearm = (mode == 1 && r.alive && !r.weakened && r.slot == 0 && !on_capturing_obj &&
                                  ((r.ammo <= 8.0f && r.free_ammo_bank >= 40.0f) || (r.ammo <= 20.0f && r.free_ammo_bank >= 80.0f)));
      const bool inf_dry_rearm = (mode == 1 && r.alive && !r.weakened && r.slot > 0 && !on_capturing_obj &&
                                  r.ammo <= 12.0f && team[for_team].gold >= 80.0f && team[for_team].ammo_17mm_bought < 990.0f);
      const float own_sup_wx = flip ? 25.5f : 2.5f;
      const float own_sup_wy = flip ? 13.5f : 1.5f;
      bool enemy_near_sup = false;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.vis_now[ek] && std::hypot(r.mem_x[ek] - own_sup_wx, r.mem_y[ek] - own_sup_wy) <= 8.0f) {
          enemy_near_sup = true; break;
        }
        if (team[for_team].radar_on && team[for_team].radar_own_half_age[ek] < 3.5f && team[for_team].radar_own_half_cell[ek] >= 0) {
          int rc_s = team[for_team].radar_own_half_cell[ek];
          if (std::hypot(g_map.snapped[rc_s][0] - own_sup_wx, g_map.snapped[rc_s][1] - own_sup_wy) <= 8.0f) {
            enemy_near_sup = true; break;
          }
        }
      }
      const bool need_sup_stay = (r.hp < r.max_hp * 0.88f) ||
                                 ((r.slot > 0) ? (r.ammo < 45.0f && team[for_team].gold >= 100.0f && team[for_team].ammo_17mm_bought < 990.0f)
                                               : (r.ammo < 80.0f && r.free_ammo_bank >= 40.0f));
      const bool leave_sup_ready = (mode == 1 && r.alive && !r.weakened && !need_sup_stay && !enemy_near_sup);

      // Fill per-cell spatial channels [18, N] & legal cell action mask [N]
      int legal_cnt = 0;
      for (int ec = 0; ec < N; ++ec) {
        int wc = to_world(ec);
        bool walk = r.is_leg ? (g_map.walk_leg[wc] != 0) : (g_map.walk_tun[wc] != 0);
        uint16_t zb = g_map.zone_bits[wc];
        bool ok_cell = walk && ((zb & enemy_sup_b) == 0);

        if (r.alive && r.weakened) {
          bool ok_cure = ((zb & (own_sup_b | own_base_b)) != 0) || ((zb & own_out_b) != 0 && team[for_team].outpost_hp > 0.0f);
          if (ok_cell && ok_cure) { cm[ec] = 1.0f; ++legal_cnt; }
        } else if (sen_dry_rearm) {
          if (ok_cell && ((zb & own_sup_b) != 0)) { cm[ec] = 1.0f; ++legal_cnt; }
        } else if (inf_dry_rearm) {
          bool ok_ammo_z = ((zb & (own_sup_b | own_base_b | own_vant_b)) != 0) || ((zb & own_out_b) != 0 && team[for_team].outpost_hp > 0.0f);
          if (ok_cell && ok_ammo_z) { cm[ec] = 1.0f; ++legal_cnt; }
        } else if (ok_cell) {
          float ego_cx = flip ? (28.0f - g_map.snapped[wc][0]) : g_map.snapped[wc][0];
          float ego_cy = flip ? (15.0f - g_map.snapped[wc][1]) : g_map.snapped[wc][1];
          bool in_sup_apron = leave_sup_ready && (((zb & own_sup_b) != 0) || (ego_cx < 4.5f && ego_cy < 5.0f));
          // Legal onboard-camera anti-ramming exclusion: never pick a cell <1.60m on top of a currently visible enemy!
          bool ram_overlap = false;
          for (int ek = 0; ek < 3; ++ek) {
            if (r.vis_now[ek] && r.mem_cell[ek] >= 0) {
              float dx_e = g_map.snapped[wc][0] - r.mem_x[ek];
              float dy_e = g_map.snapped[wc][1] - r.mem_y[ek];
              float dz_e = std::fabs(g_map.snapped[wc][2] - g_map.snapped[r.mem_cell[ek]][2]);
              if (dx_e * dx_e + dy_e * dy_e < 1.60f * 1.60f && dz_e < 0.30f) {
                ram_overlap = true;
                break;
              }
            }
          }
          if (!ram_overlap && !in_sup_apron) { cm[ec] = 1.0f; ++legal_cnt; }
        }

        sp[0 * N + ec] = ok_cell ? 1.0f : 0.0f;
        sp[1 * N + ec] = g_map.snapped[wc][2] / 0.80f;
        sp[2 * N + ec] = g_map.cover_density[wc];

        if (ok_cell) {
          // ch 9: enemy_los_count (how many known enemies within 5m effective auto-aim envelope have symmetric LOS to wc)
          int e_cnt = 0;
          float wcx = g_map.snapped[wc][0], wcy = g_map.snapped[wc][1];
          for (int ei = 0; ei < n_known_e; ++ei) {
            int ke = known_e_cells[ei];
            if (g_map.has_los(wc, ke)) {
              float d = std::hypot(wcx - g_map.snapped[ke][0], wcy - g_map.snapped[ke][1]);
              if (d <= 5.0f) ++e_cnt;
            }
          }
          sp[9 * N + ec] = std::min(1.0f, static_cast<float>(e_cnt) / 3.0f);

          // ch 10: crossfire_opportunity (pure symmetric geometry relative to teammates within 5m!)
          if (primary_e_cell >= 0 && g_map.has_los(wc, primary_e_cell)) {
            float ex = g_map.snapped[primary_e_cell][0], ey = g_map.snapped[primary_e_cell][1];
            float d = std::hypot(wcx - ex, wcy - ey);
            if (d >= 1.5f && d <= 5.0f) {
              float my_ang = std::atan2(wcy - ey, wcx - ex);
              float best_xf = 0.0f;
              for (int a = 0; a < 2; ++a) {
                if (!ally_has_line[a]) continue;
                float dth = std::fabs(wrap_angle(my_ang - ally_ang[a]));
                if (dth >= 0.70f && dth <= 2.75f) {
                  best_xf = std::max(best_xf, std::sin(std::min(dth, static_cast<float>(kPi * 0.5))));
                }
              }
              sp[10 * N + ec] = best_xf;
            }
          }

          // ch 11: own_los_now (cells within 5m symmetric LOS of self)
          if (g_map.has_los(r.cell, wc) && std::hypot(wcx - r.x, wcy - r.y) <= 5.0f) {
            sp[11 * N + ec] = 1.0f;
          }

          // ch 17: travel distance gradient from self
          float pd = g_map.path_dist(r.cell, wc, r.is_leg);
          sp[17 * N + ec] = std::max(0.0f, 1.0f - std::min(24.0f, pd) / 24.0f);
        }

        // Zone channels (ch 12..16): ch 12 strictly marks OFFICIAL HP-healing zones only (NO Base/Vantage!)
        float heal_v = 0.0f;
        if (zb & own_sup_b) heal_v = 1.0f;
        else if ((zb & own_out_b) && team[for_team].outpost_hp > 0.0f) heal_v = 0.5f;
        sp[12 * N + ec] = heal_v;
        if (zb & (own_out_b | own_cb_b)) sp[13 * N + ec] = 1.0f;
        if (zb & (opp_out_b | opp_cb_b)) sp[14 * N + ec] = 1.0f;
        if (zb & own_fort_b) sp[15 * N + ec] = own_fort_act ? 1.0f : 0.35f;
        if (zb & opp_fort_b) sp[16 * N + ec] = opp_fort_breachable ? 1.0f : 0.35f;
        // ch 21: strictly legal own-team incoming-damage spatial danger heatmap!
        sp[21 * N + ec] = std::min(1.0f, team[for_team].danger_map[wc]);
      }

      if (legal_cnt == 0) cm[to_ego(r.cell)] = 1.0f;

      // Dynamic robot position & target channels (ch 3..8, ch 18, ch 19..20 v11 pursuit/vulnerability!)
      int self_ec = to_ego(r.cell);
      sp[3 * N + self_ec] = 1.0f;
      sp[18 * N + to_ego(r.target_cell)] = 1.0f;
      const Robot& al0 = rob[ally_idx[0]];
      const Robot& al1 = rob[ally_idx[1]];
      if (al0.alive) {
        sp[4 * N + to_ego(al0.cell)] = al0.hp / al0.max_hp;
        if (r.slot > 0 && al0.slot > 0) sp[6 * N + to_ego(al0.target_cell)] += 0.5f;
      }
      if (al1.alive) {
        sp[5 * N + to_ego(al1.cell)] = al1.hp / al1.max_hp;
        if (r.slot > 0 && al1.slot > 0) sp[6 * N + to_ego(al1.target_cell)] += 0.5f;
      }
      bool any_vis_low_hp = false;
      bool any_vis_nonspin = false;
      bool any_vis_retreating = false;
      float opp_sup_wx = flip ? 2.5f : 25.5f;
      float opp_sup_wy = flip ? 1.5f : 13.5f;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.vis_now[ek] && r.mem_cell[ek] >= 0) {
          int ec_e = to_ego(r.mem_cell[ek]);
          sp[7 * N + ec_e] = 0.5f + 0.5f * (1.0f - r.mem_hp[ek]);
          // ch 19: enemy_vulnerable_map (low HP < 50% OR non-spinning / Wheel-Leg spin-down!)
          float vuln = 0.0f;
          if (r.mem_hp[ek] < 0.50f) { vuln += 0.50f; }
          if (r.mem_hp[ek] < 0.48f) { any_vis_low_hp = true; }
          if (!r.mem_spinning[ek] || r.mem_spindown[ek]) { vuln += 0.50f; any_vis_nonspin = true; }
          if (vuln > 0.01f) {
            vuln = std::min(1.0f, vuln);
            sp[19 * N + ec_e] = std::max(sp[19 * N + ec_e], vuln);
            int ex0 = ec_e / H, ey0 = ec_e % H;
            const int d4[4][2] = {{-1, 0}, {1, 0}, {0, -1}, {0, 1}};
            for (int d = 0; d < 4; ++d) {
              int nx = ex0 + d4[d][0], ny = ey0 + d4[d][1];
              if (nx >= 0 && nx < W && ny >= 0 && ny < H) {
                int nc = nx * H + ny;
                sp[19 * N + nc] = std::max(sp[19 * N + nc], 0.45f * vuln);
              }
            }
          }
        }
        if (r.mem_cell[ek] >= 0 && r.mem_age[ek] < 12.0f) {
          float dec = std::exp(-r.mem_age[ek] / 6.0f);
          sp[8 * N + to_ego(r.mem_cell[ek])] = std::max(sp[8 * N + to_ego(r.mem_cell[ek])], dec);
        }
        // ch 20: enemy_escape_pred_map (pure optical velocity extrapolation 2.5s ahead!)
        if (r.mem_cell[ek] >= 0 && r.mem_age[ek] < 4.0f) {
          float spd_e = std::hypot(r.mem_vx[ek], r.mem_vy[ek]);
          if (spd_e > 0.35f) {
            float px = std::clamp(r.mem_x[ek] + r.mem_vx[ek] * 2.5f, 0.5f, 27.5f);
            float py = std::clamp(r.mem_y[ek] + r.mem_vy[ek] * 2.5f, 0.5f, 14.5f);
            int pred_wc = nearest_walkable_cell(px, py, false);
            if (pred_wc >= 0) {
              int pred_ec = to_ego(pred_wc);
              float pv = 0.90f * std::exp(-r.mem_age[ek] / 3.0f);
              sp[20 * N + pred_ec] = std::max(sp[20 * N + pred_ec], pv);
              int px0 = pred_ec / H, py0 = pred_ec % H;
              for (int dx = -1; dx <= 1; ++dx) {
                int nx = px0 + dx;
                if (nx < 0 || nx >= W) continue;
                for (int dy = -1; dy <= 1; ++dy) {
                  int ny = py0 + dy;
                  if (ny < 0 || ny >= H || (dx == 0 && dy == 0)) continue;
                  sp[20 * N + nx * H + ny] = std::max(sp[20 * N + nx * H + ny], 0.45f * pv);
                }
              }
            }
            // Check if moving away from self or toward enemy Supply
            float away_dot = (r.mem_x[ek] - r.x) * r.mem_vx[ek] + (r.mem_y[ek] - r.y) * r.mem_vy[ek];
            float sup_dot = (opp_sup_wx - r.mem_x[ek]) * r.mem_vx[ek] + (opp_sup_wy - r.mem_y[ek]) * r.mem_vy[ek];
            if (away_dot > 0.25f || sup_dot > 0.35f) any_vis_retreating = true;
          }
        }
      }

      // v11.2 ch 22: Human Infantry-to-Infantry Operator Voice Callout Map (Leg <-> Tunnel ONLY; strictly 0 for Sentry!)
      // Coarse 3x3 zone callout of enemies spotted by the OTHER human Infantry within 3.5s (NO unseen HP leak, NO radar!)
      bool buddy_calling = false;
      float buddy_push_depth = 0.0f;
      if (r.slot > 0) {
        const Robot& buddy = rob[for_team * 3 + (3 - r.slot)];
        if (buddy.alive) {
          float b_ego_x = flip ? (28.0f - buddy.x) : buddy.x;
          buddy_push_depth = std::clamp(b_ego_x / 28.0f, 0.0f, 1.0f);
          if (buddy.time_since_combat < 2.5f) buddy_calling = true;
          for (int ek = 0; ek < 3; ++ek) {
            if (!rob[opp * 3 + ek].alive) continue;
            if (buddy.mem_cell[ek] >= 0 && buddy.mem_age[ek] < 3.5f) {
              if (buddy.vis_now[ek]) buddy_calling = true;
              int call_ec = to_ego(buddy.mem_cell[ek]);
              float dec = std::exp(-buddy.mem_age[ek] / 3.0f);
              bool b_vuln = (!buddy.mem_spinning[ek] || buddy.mem_spindown[ek]);
              float base_v = (b_vuln ? 1.0f : 0.85f) * dec;
              int cx0 = call_ec / H, cy0 = call_ec % H;
              for (int dx = -1; dx <= 1; ++dx) {
                int nx = cx0 + dx;
                if (nx < 0 || nx >= W) continue;
                for (int dy = -1; dy <= 1; ++dy) {
                  int ny = cy0 + dy;
                  if (ny < 0 || ny >= H) continue;
                  float w_v = (dx == 0 && dy == 0) ? base_v : (0.58f * base_v);
                  sp[22 * N + nx * H + ny] = std::max(sp[22 * N + nx * H + ny], w_v);
                }
              }
            }
          }
        }
      }

      // v11.2 ch 23: Official RMUC 2027 Own-Half Visual Radar (ego_x <= 15m) + Sec 5.7.4 Info Wave ('解析波') Map!
      // All 3 robots legally receive Referee 0x0305 radar & Info Wave broadcasts when online/decoded!
      bool iw_fresh = is_info_wave_fresh(for_team);
      int own_half_invaders = 0;
      if (team[for_team].radar_on) {
        for (int ek = 0; ek < 3; ++ek) {
          const Robot& er = rob[opp * 3 + ek];
          if (!er.alive) continue;
          if (iw_fresh) {
            // Full-arena legal Info Wave decode: weakened (30s invuln) OR enemies healing inside Enemy Supply
            // get a dim status blip (0.20) & NEVER paint ch19 prey beacons (prevents useless spawn camping!)
            int iec = to_ego(er.cell);
            float e_hpf = er.hp / er.max_hp;
            bool e_in_opp_sup = (g_map.zone_bits[er.cell] & enemy_sup_b) != 0;
            float iv = (er.weakened || e_in_opp_sup) ? 0.20f : (0.55f + 0.45f * (1.0f - e_hpf));
            sp[23 * N + iec] = std::max(sp[23 * N + iec], iv);
            if (!er.weakened && !e_in_opp_sup && e_hpf < 0.50f) {
              sp[19 * N + iec] = std::max(sp[19 * N + iec], 0.70f); // Highlight damageable Info-Wave low-HP target!
            }
            float e_ego_x = flip ? (28.0f - er.x) : er.x;
            if (!er.weakened && e_ego_x <= 15.0f) own_half_invaders += 1;
          } else if (team[for_team].radar_own_half_cell[ek] >= 0 && team[for_team].radar_own_half_age[ek] < 3.5f) {
            // Own-half visual radar ONLY (ego_x <= 15.0m, noisy, NO enemy HP!)
            int rec = to_ego(team[for_team].radar_own_half_cell[ek]);
            float rv = 0.75f * std::exp(-team[for_team].radar_own_half_age[ek] / 3.0f);
            sp[23 * N + rec] = std::max(sp[23 * N + rec], rv);
            int rx0 = rec / H, ry0 = rec % H;
            const int d4[4][2] = {{-1, 0}, {1, 0}, {0, -1}, {0, 1}};
            for (int d = 0; d < 4; ++d) {
              int nx = rx0 + d4[d][0], ny = ry0 + d4[d][1];
              if (nx >= 0 && nx < W && ny >= 0 && ny < H) {
                sp[23 * N + nx * H + ny] = std::max(sp[23 * N + nx * H + ny], 0.40f * rv);
              }
            }
            own_half_invaders += 1;
          }
        }
      }

      // Global Ego Vector [56] (v10 0..47 + v11 48..55 strictly legal incoming-dmg/spin/heat/prey!)
      int vi = 0;
      vc[vi++] = r.hp / r.max_hp;
      vc[vi++] = r.ammo / r.ammo_max;
      vc[vi++] = r.heat / r.heat_limit;
      vc[vi++] = r.alive ? 1.0f : 0.0f;
      vc[vi++] = r.weakened ? 1.0f : 0.0f;
      // v11.3: When dead (alive==0), expose exact respawn_timer & buyback_count in vc[5..6] for sharp Buyback decisions!
      vc[vi++] = r.alive ? std::min(1.0f, r.invuln_timer / 15.0f) : std::min(1.0f, r.respawn_timer / 45.0f);
      vc[vi++] = r.alive ? std::min(1.0f, r.hold_time_s / 3.0f) : std::min(1.0f, static_cast<float>(r.buyback_count) / 4.0f);
      vc[vi++] = (r.time_since_combat < 2.5f) ? 1.0f : 0.0f;
      vc[vi++] = (r.slot == 0) ? 1.0f : 0.0f;
      vc[vi++] = (r.slot == 1) ? 1.0f : 0.0f;
      vc[vi++] = (r.slot == 2) ? 1.0f : 0.0f;
      for (int s = 0; s < 6; ++s) vc[vi++] = (r.stance == s) ? 1.0f : 0.0f;
      for (int e = 0; e < 3; ++e) vc[vi++] = r.enh_budget[e] / 15.0f;
      // Allies [8]
      vc[vi++] = al0.alive ? (al0.hp / al0.max_hp) : 0.0f;
      vc[vi++] = al0.weakened ? 1.0f : 0.0f;
      vc[vi++] = std::min(1.0f, std::hypot(al0.x - r.x, al0.y - r.y) / 15.0f);
      vc[vi++] = al0.ammo / al0.ammo_max;
      vc[vi++] = al1.alive ? (al1.hp / al1.max_hp) : 0.0f;
      vc[vi++] = al1.weakened ? 1.0f : 0.0f;
      vc[vi++] = std::min(1.0f, std::hypot(al1.x - r.x, al1.y - r.y) / 15.0f);
      vc[vi++] = al1.ammo / al1.ammo_max;
      // Match & Team Economy/Objectives [20]
      vc[vi++] = t / std::max(1.0f, duration_s);
      vc[vi++] = static_cast<float>(mode);
      vc[vi++] = std::clamp((team[for_team].control - team[opp].control) / 150.0f, -1.0f, 1.0f);
      vc[vi++] = std::min(1.0f, team[for_team].gold / 1000.0f);
      vc[vi++] = team[for_team].outpost_hp / 1000.0f;
      vc[vi++] = team[opp].outpost_hp / 1000.0f;
      vc[vi++] = (team[for_team].out_owner == for_team) ? 1.0f : -1.0f;
      vc[vi++] = (team[opp].out_owner == for_team) ? 1.0f : -1.0f;
      vc[vi++] = (team[for_team].base_owner == for_team) ? 1.0f : -1.0f;
      vc[vi++] = (team[opp].base_owner == for_team) ? 1.0f : -1.0f;
      vc[vi++] = team[for_team].base_hp / 10000.0f;
      vc[vi++] = team[opp].base_hp / 10000.0f;
      vc[vi++] = team[for_team].base_armor_open ? 1.0f : 0.0f;
      vc[vi++] = team[opp].base_armor_open ? 1.0f : 0.0f;
      vc[vi++] = team[opp].fortress_breach_prog / 10.0f;
      vc[vi++] = team[for_team].fortress_breach_prog / 10.0f;
      vc[vi++] = static_cast<float>(r.steps_since_target_change) / 20.0f;
      vc[vi++] = (r.cross_def_timer > 0.0f) ? (r.cross_combo ? 1.0f : 0.5f) : 0.0f;
      vc[vi++] = (r.tunnel_cool_timer > 0.0f) ? 1.0f : 0.0f;
      vc[vi++] = team[for_team].radar_on ? 1.0f : 0.0f; // Own-half visual radar online status!
      // v11.0 [48..55]: Strictly legal incoming-damage sensing, spin-down state, heat burst margin, optical prey cues
      vc[vi++] = std::clamp(team[for_team].incoming_dps_ema / 120.0f, 0.0f, 2.0f);
      vc[vi++] = std::clamp(r.recent_dmg_2s / std::max(1.0f, r.max_hp), 0.0f, 1.5f);
      vc[vi++] = r.is_spinning ? 1.0f : ((r.spin_down_timer > 0.0f) ? -1.0f : 0.0f);
      vc[vi++] = std::clamp(r.spin_down_timer / 1.2f, 0.0f, 1.0f);
      vc[vi++] = std::clamp((r.heat_limit - r.heat) / std::max(1.0f, r.heat_limit), 0.0f, 1.0f);
      vc[vi++] = any_vis_low_hp ? 1.0f : 0.0f;
      vc[vi++] = any_vis_nonspin ? 1.0f : 0.0f;
      vc[vi++] = any_vis_retreating ? 1.0f : 0.0f;
      // v11.1 [56..63]: Strictly legal Infantry level/XP (or Sentry free_ammo_bank in vc[57]!), Virtual Heavy Tech Core, Gold safety
      float xp_prog = (r.slot == 0) ? std::clamp(r.free_ammo_bank / 200.0f, 0.0f, 1.0f) : 1.0f;
      if (r.slot > 0 && r.level < 10) {
        float lo = kXpThresh[r.level - 1], hi = kXpThresh[r.level];
        xp_prog = std::clamp((r.xp - lo) / std::max(1.0f, hi - lo), 0.0f, 1.0f);
      }
      float own_avg_lv = 0.5f * static_cast<float>(rob[for_team * 3 + 1].level + rob[for_team * 3 + 2].level);
      float opp_avg_lv = 0.5f * static_cast<float>(rob[opp * 3 + 1].level + rob[opp * 3 + 2].level);
      vc[vi++] = static_cast<float>(r.level) / 10.0f;
      vc[vi++] = xp_prog;
      vc[vi++] = static_cast<float>(team[for_team].tech_core_level) / 4.0f;
      vc[vi++] = team[for_team].tech_core_income_per_10s / 120.0f;
      vc[vi++] = static_cast<float>(team[opp].tech_core_level) / 4.0f;
      vc[vi++] = own_avg_lv / 10.0f;
      vc[vi++] = opp_avg_lv / 10.0f;
      vc[vi++] = std::clamp((team[for_team].gold - 250.0f) / 500.0f, -0.5f, 1.0f);
      // v11.2 [64..71]: Human-Infantry-ONLY kill-feed dead/alive, man-advantage, respawn window & buddy comms (0 for Sentry!)
      if (r.slot > 0) {
        int own_act_c = 0, opp_al_c = 0;
        float max_resp_win = 0.0f;
        for (int j = 0; j < 3; ++j) {
          if (rob[for_team * 3 + j].alive && !rob[for_team * 3 + j].weakened) own_act_c += 1;
          const Robot& er = rob[opp * 3 + j];
          if (er.alive) {
            opp_al_c += 1;
          } else {
            float since_d = std::max(0.0f, t - er.death_time_s);
            float est_dur = (mode == 0) ? 30.0f : std::clamp(10.0f + t / 10.0f, 10.0f, 45.0f);
            float rem_est = std::clamp((est_dur - since_d) / 30.0f, 0.0f, 1.0f);
            max_resp_win = std::max(max_resp_win, rem_est);
          }
        }
        vc[vi++] = rob[opp * 3 + 0].alive ? 1.0f : 0.0f;
        vc[vi++] = rob[opp * 3 + 1].alive ? 1.0f : 0.0f;
        vc[vi++] = rob[opp * 3 + 2].alive ? 1.0f : 0.0f;
        vc[vi++] = static_cast<float>(own_act_c - opp_al_c) / 3.0f;
        vc[vi++] = static_cast<float>(3 - opp_al_c) / 3.0f;
        vc[vi++] = max_resp_win;
        vc[vi++] = buddy_calling ? 1.0f : 0.0f;
        vc[vi++] = buddy_push_depth;
      } else {
        // Autonomous Sentry receives ZERO human-operator kill-feed/voice callouts!
        for (int z = 0; z < 8; ++z) vc[vi++] = 0.0f;
      }
      // v11.2 [72..79]: Official RMUC 2027 Sec 5.7.4 Info Wave ('解析波') & Own-Half Radar Invaders!
      // Strictly permission-gated: when iw_fresh==false, ALL enemy HP/ammo/gold/weakened slots are 0.0!
      vc[vi++] = iw_fresh ? 1.0f : 0.0f;
      if (iw_fresh) {
        int opp_wk_c = 0;
        float opp_ammo_sum = 0.0f;
        for (int j = 0; j < 3; ++j) {
          const Robot& er = rob[opp * 3 + j];
          vc[vi++] = er.alive ? (er.hp / er.max_hp) : 0.0f;
          if (er.alive && er.weakened) opp_wk_c += 1;
          opp_ammo_sum += er.ammo / er.ammo_max;
        }
        vc[vi++] = static_cast<float>(opp_wk_c) / 3.0f;
        vc[vi++] = opp_ammo_sum / 3.0f;
        vc[vi++] = std::min(1.0f, team[opp].gold / 1000.0f);
      } else {
        for (int z = 0; z < 6; ++z) vc[vi++] = 0.0f;
      }
      vc[vi++] = team[for_team].radar_on ? (static_cast<float>(own_half_invaders) / 3.0f) : 0.0f;
      // v13.0 [80..95]: Official Radar Double Vulnerability ('双倍易伤') & Dart System ('飞镖系统')
      auto dart_hatch_signal = [&](int tm_i) -> float {
        const TeamState& dts = team[tm_i];
        if (!dts.dart_enabled || dts.dart_ammo_rem <= 0) return 0.0f;
        for (int w = 0; w < 2; ++w) {
          if (t >= dts.dart_win_start[w] && t <= dts.dart_win_start[w] + dts.dart_win_dur) return 1.0f;
          if (t >= dts.dart_win_start[w] - 15.0f && t < dts.dart_win_start[w]) return 0.5f;
        }
        return 0.0f;
      };
      vc[vi++] = std::clamp(team[for_team].radar_mark_prog, 0.0f, 1.0f);
      vc[vi++] = static_cast<float>(team[for_team].radar_dbl_charges) * 0.5f;
      float own_burst_obs = std::max(team[for_team].radar_dbl_active_s, (team[for_team].rune_buff_type == 2) ? team[for_team].rune_buff_s : 0.0f);
      float opp_threat_obs = std::max(team[opp].radar_dbl_active_s, (team[opp].rune_buff_type == 2) ? team[opp].rune_buff_s : 0.0f);
      vc[vi++] = (own_burst_obs > 0.0f) ? 1.0f : 0.0f;
      vc[vi++] = std::clamp(own_burst_obs / 30.0f, 0.0f, 1.0f);
      vc[vi++] = (opp_threat_obs > 0.0f) ? 1.0f : 0.0f;
      vc[vi++] = std::clamp(opp_threat_obs / 30.0f, 0.0f, 1.0f);
      vc[vi++] = static_cast<float>(team[opp].radar_dbl_charges) * 0.5f;
      vc[vi++] = team[for_team].dart_enabled ? 1.0f : 0.0f;
      vc[vi++] = dart_hatch_signal(for_team);
      vc[vi++] = std::min(1.0f, static_cast<float>(team[for_team].dart_ammo_rem) / 4.0f);
      vc[vi++] = (team[opp].outpost_hp <= 0.0f) ? 1.0f : 0.0f;
      vc[vi++] = dart_hatch_signal(opp);
      vc[vi++] = std::min(1.0f, static_cast<float>(team[opp].dart_ammo_rem) / 4.0f);
      vc[vi++] = std::clamp(team[for_team].recent_dart_hit_s / 12.0f, 0.0f, 1.0f);
      vc[vi++] = std::clamp(team[opp].recent_dart_hit_s / 12.0f, 0.0f, 1.0f);
      vc[vi++] = 0.5f * ((team[for_team].radar_vuln_enabled ? 1.0f : 0.0f) + (team[for_team].dart_enabled ? 1.0f : 0.0f));
      // v13.1 [96..103]: Wide Comeback Urgency, Ctrl Rate Diff, Legal 0x020B Ally Frontline & Info-Wave Active Field Count!
      auto team_ctrl_rate = [&](int tm_i) -> float {
        float rt = 0.0f;
        if (team[0].out_owner == tm_i && team[1].out_owner == tm_i) rt += 1.0f;
        if (team[0].base_owner == tm_i && team[1].base_owner == tm_i) rt += 3.0f;
        return rt;
      };
      float own_c = team[for_team].control;
      float opp_c = team[opp].control;
      float time_rem = std::max(5.0f, duration_s - t);
      vc[vi++] = std::clamp((own_c - opp_c) / 400.0f, -1.0f, 1.0f);
      vc[vi++] = std::clamp((team_ctrl_rate(for_team) - team_ctrl_rate(opp)) / 4.0f, -1.0f, 1.0f);
      vc[vi++] = std::clamp(std::max(0.0f, opp_c - own_c) / std::max(15.0f, time_rem * 3.0f), 0.0f, 1.0f);
      int own_front_c = 0;
      float max_al_x = 0.0f;
      for (int ai = 0; ai < 2; ++ai) {
        const Robot& al = (ai == 0) ? al0 : al1;
        if (al.alive && !al.weakened) {
          float al_ex = flip ? (28.0f - al.x) : al.x;
          if (al_ex >= 14.0f) own_front_c += 1;
          max_al_x = std::max(max_al_x, std::clamp(al_ex / 28.0f, 0.0f, 1.0f));
        }
      }
      vc[vi++] = static_cast<float>(own_front_c) * 0.5f;
      vc[vi++] = max_al_x;
      if (iw_fresh) {
        int own_act_iw = 0, opp_field_act = 0, opp_sup_wk = 0;
        for (int j = 0; j < 3; ++j) {
          if (rob[for_team * 3 + j].alive && !rob[for_team * 3 + j].weakened) own_act_iw += 1;
          const Robot& er = rob[opp * 3 + j];
          if (er.alive) {
            bool in_esup = (g_map.zone_bits[er.cell] & enemy_sup_b) != 0;
            if (!er.weakened && !in_esup) opp_field_act += 1;
            else opp_sup_wk += 1;
          }
        }
        vc[vi++] = static_cast<float>(opp_field_act) / 3.0f;
        vc[vi++] = std::clamp(static_cast<float>(own_act_iw - opp_field_act) / 3.0f, -1.0f, 1.0f);
        vc[vi++] = static_cast<float>(opp_sup_wk) / 3.0f;
      } else {
        vc[vi++] = 0.0f;
        vc[vi++] = 0.0f;
        vc[vi++] = 0.0f;
      }
      // v13.1 [104..107]: Strictly legal Sentry stance_cd, target distance/retreat vector & near-combat enemy count!
      float tx_w = g_map.snapped[r.target_cell][0], ty_w = g_map.snapped[r.target_cell][1];
      float dist_tgt = std::hypot(tx_w - r.x, ty_w - r.y);
      float ego_cur_x = flip ? (28.0f - r.x) : r.x;
      float ego_tgt_x = flip ? (28.0f - tx_w) : tx_w;
      int vis_e_7m = 0;
      for (int ek = 0; ek < 3; ++ek) {
        if (r.vis_now[ek] && std::hypot(r.mem_x[ek] - r.x, r.mem_y[ek] - r.y) <= 7.5f) {
          ++vis_e_7m;
        }
      }
      vc[vi++] = (r.slot == 0) ? std::clamp(r.stance_cd / 5.0f, 0.0f, 1.0f) : 0.0f;
      vc[vi++] = std::clamp(dist_tgt / 12.0f, 0.0f, 1.0f);
      vc[vi++] = std::clamp((ego_cur_x - ego_tgt_x) / 12.0f, -1.0f, 1.0f);
      vc[vi++] = static_cast<float>(vis_e_7m) / 3.0f;
    }
  }

  // Write Centralized Critic State [84] (exact full 6-robot ground truth from `for_team` perspective!)
  void write_critic_state(int for_team, float* out) const {
    std::memset(out, 0, CRITIC_VEC * sizeof(float));
    const bool flip = (for_team == 1);
    int idx = 0;
    for (int side_off = 0; side_off < 2; ++side_off) {
      int tm = (side_off == 0) ? for_team : (1 - for_team);
      for (int k = 0; k < 3; ++k) {
        const Robot& r = rob[tm * 3 + k];
        float rx = flip ? (28.0f - r.x) : r.x;
        float ry = flip ? (15.0f - r.y) : r.y;
        float tx = flip ? (28.0f - g_map.snapped[r.target_cell][0]) : g_map.snapped[r.target_cell][0];
        float ty = flip ? (15.0f - g_map.snapped[r.target_cell][1]) : g_map.snapped[r.target_cell][1];
        out[idx++] = rx / 28.0f;
        out[idx++] = ry / 15.0f;
        out[idx++] = r.z / 0.80f;
        out[idx++] = tx / 28.0f;
        out[idx++] = ty / 15.0f;
        out[idx++] = r.alive ? (r.hp / r.max_hp) : 0.0f;
        out[idx++] = r.alive ? 1.0f : 0.0f;
        out[idx++] = r.weakened ? 1.0f : 0.0f;
        out[idx++] = r.ammo / r.ammo_max;
        out[idx++] = std::min(1.0f, r.hold_time_s / 3.0f);
        out[idx++] = (r.time_since_combat < 2.5f) ? 1.0f : 0.0f;
      }
    }
    // 6 * 11 = 66, remaining 18 global features
    const int opp = 1 - for_team;
    out[idx++] = t / std::max(1.0f, duration_s);
    out[idx++] = static_cast<float>(mode);
    out[idx++] = std::clamp((team[for_team].control - team[opp].control) / 150.0f, -1.0f, 1.0f);
    out[idx++] = team[for_team].gold / 1000.0f;
    out[idx++] = team[opp].gold / 1000.0f;
    out[idx++] = team[for_team].outpost_hp / 1000.0f;
    out[idx++] = team[opp].outpost_hp / 1000.0f;
    out[idx++] = (team[for_team].out_owner == for_team) ? 1.0f : -1.0f;
    out[idx++] = (team[opp].out_owner == for_team) ? 1.0f : -1.0f;
    out[idx++] = (team[for_team].base_owner == for_team) ? 1.0f : -1.0f;
    out[idx++] = (team[opp].base_owner == for_team) ? 1.0f : -1.0f;
    out[idx++] = team[for_team].base_hp / 10000.0f;
    out[idx++] = team[opp].base_hp / 10000.0f;
    out[idx++] = team[for_team].base_armor_open ? 1.0f : 0.0f;
    out[idx++] = team[opp].base_armor_open ? 1.0f : 0.0f;
    out[idx++] = team[opp].fortress_breach_prog / 10.0f;
    out[idx++] = team[for_team].aim_skill - team[opp].aim_skill;
    out[idx++] = team[for_team].speed_scale - team[opp].speed_scale;
    // v11.0 [84..87]: aim_skill & incoming_dps_ema for CTDE value calibration
    out[idx++] = team[for_team].aim_skill;
    out[idx++] = team[opp].aim_skill;
    out[idx++] = std::clamp(team[for_team].incoming_dps_ema / 120.0f, 0.0f, 2.0f);
    out[idx++] = std::clamp(team[opp].incoming_dps_ema / 120.0f, 0.0f, 2.0f);
    // v11.1 [88..95]: Virtual Heavy Tech Core & Infantry Level CTDE ground truth
    out[idx++] = static_cast<float>(team[for_team].tech_core_level) / 4.0f;
    out[idx++] = static_cast<float>(team[opp].tech_core_level) / 4.0f;
    out[idx++] = static_cast<float>(team[for_team].tech_core_cap_level) / 4.0f;
    out[idx++] = static_cast<float>(team[opp].tech_core_cap_level) / 4.0f;
    out[idx++] = team[for_team].tech_core_income_per_10s / 120.0f;
    out[idx++] = team[opp].tech_core_income_per_10s / 120.0f;
    out[idx++] = 0.05f * static_cast<float>(rob[for_team * 3 + 1].level + rob[for_team * 3 + 2].level);
    out[idx++] = 0.05f * static_cast<float>(rob[opp * 3 + 1].level + rob[opp * 3 + 2].level);
    // v11.2 [96..99]: Man-advantage & snowball tempo ground truth for CTDE Critic
    int c_own_act = 0, c_opp_al = 0;
    for (int j = 0; j < 3; ++j) {
      if (rob[for_team * 3 + j].alive && !rob[for_team * 3 + j].weakened) c_own_act += 1;
      if (rob[opp * 3 + j].alive) c_opp_al += 1;
    }
    out[idx++] = static_cast<float>(c_own_act) / 3.0f;
    out[idx++] = static_cast<float>(c_opp_al) / 3.0f;
    out[idx++] = static_cast<float>(c_own_act - c_opp_al) / 3.0f;
    out[idx++] = (team[opp].out_owner == for_team) ? 1.0f : 0.0f;
    // v11.2 [100..103]: Radar & Info Wave ground truth for CTDE Critic
    out[idx++] = team[for_team].radar_on ? 1.0f : 0.0f;
    out[idx++] = team[opp].radar_on ? 1.0f : 0.0f;
    out[idx++] = is_info_wave_fresh(for_team) ? 1.0f : 0.0f;
    out[idx++] = is_info_wave_fresh(opp) ? 1.0f : 0.0f;
    // v13.0 [104..119]: Full CTDE Radar Double Vulnerability & Dart System ground truth
    out[idx++] = team[for_team].radar_vuln_enabled ? 1.0f : 0.0f;
    out[idx++] = team[opp].radar_vuln_enabled ? 1.0f : 0.0f;
    out[idx++] = std::clamp(team[for_team].radar_mark_prog, 0.0f, 1.0f);
    out[idx++] = std::clamp(team[opp].radar_mark_prog, 0.0f, 1.0f);
    out[idx++] = static_cast<float>(team[for_team].radar_dbl_charges) * 0.5f;
    out[idx++] = static_cast<float>(team[opp].radar_dbl_charges) * 0.5f;
    out[idx++] = std::clamp(team[for_team].radar_dbl_active_s / 30.0f, 0.0f, 1.0f);
    out[idx++] = std::clamp(team[opp].radar_dbl_active_s / 30.0f, 0.0f, 1.0f);
    out[idx++] = team[for_team].dart_enabled ? 1.0f : 0.0f;
    out[idx++] = team[opp].dart_enabled ? 1.0f : 0.0f;
    out[idx++] = team[for_team].dart_accuracy;
    out[idx++] = team[opp].dart_accuracy;
    out[idx++] = std::min(1.0f, static_cast<float>(team[for_team].dart_ammo_rem) / 4.0f);
    out[idx++] = std::min(1.0f, static_cast<float>(team[opp].dart_ammo_rem) / 4.0f);
    out[idx++] = std::clamp(team[for_team].recent_dart_hit_s / 12.0f, 0.0f, 1.0f);
    out[idx++] = std::clamp(team[opp].recent_dart_hit_s / 12.0f, 0.0f, 1.0f);
  }

  // Advance one macro step (decision_dt = 1.0s = 10 x 0.1s physics substeps) and compute Red rewards [3]
  void step_macro(
      const int32_t* red_acts,   // [3, 4]: cell, stance, intent, econ
      const int32_t* blue_acts,  // nullptr => scripted Blue; else [3, 4]
      float* red_rewards_out,    // [3]
      int num_substeps = 10) {
    // Snapshot pre-step stats
    float prev_ctrl_diff = team[0].control - team[1].control;
    int prev_out_own0 = team[0].out_owner, prev_out_own1 = team[1].out_owner;
    int prev_base_own0 = team[0].base_owner, prev_base_own1 = team[1].base_owner;
    float prev_out_hp0 = team[0].outpost_hp, prev_out_hp1 = team[1].outpost_hp;
    int prev_post0 = post_owner(0), prev_post1 = post_owner(1);
    int prev_k[6], prev_d[6], prev_heal[3], prev_br[3];
    float prev_dd[3], prev_dt[3];
    bool prev_wk[3];
    float prev_sen_ammo = rob[0].ammo;
    float prev_sen_bank = rob[0].free_ammo_bank;
    float prev_struct_dmg[3] = {rob[0].dmg_dealt_struct, rob[1].dmg_dealt_struct, rob[2].dmg_dealt_struct};
    for (int i = 0; i < 6; ++i) { prev_k[i] = rob[i].kills; prev_d[i] = rob[i].deaths; }
    for (int k = 0; k < 3; ++k) {
      prev_dd[k] = rob[k].dmg_dealt_robots;
      prev_dt[k] = rob[k].dmg_taken_robots;
      prev_heal[k] = rob[k].low_hp_retreats_healed;
      prev_br[k] = rob[k].fortress_breaches;
      prev_wk[k] = rob[k].weakened;
    }

    // Mild target-switch jitter cost ONLY when healthy (>48% HP) and moving far from current target
    bool healthy_switched[3] = {false, false, false};
    for (int k = 0; k < 3; ++k) {
      int prev_tc = rob[k].target_cell;
      bool prev_mov = rob[k].is_moving;
      apply_robot_action(k, red_acts[k * 4 + 0], red_acts[k * 4 + 1], red_acts[k * 4 + 2], red_acts[k * 4 + 3]);
      if (prev_mov && rob[k].alive && !rob[k].weakened && (rob[k].hp / rob[k].max_hp) > 0.48f && rob[k].target_cell != prev_tc) {
        float jump_d = std::hypot(
            g_map.snapped[rob[k].target_cell][0] - g_map.snapped[prev_tc][0],
            g_map.snapped[rob[k].target_cell][1] - g_map.snapped[prev_tc][1]);
        if (jump_d > 2.2f) healthy_switched[k] = true;
      }
    }
    if (blue_acts != nullptr) {
      for (int k = 0; k < 3; ++k) {
        apply_robot_action(3 + k, blue_acts[k * 4 + 0], blue_acts[k * 4 + 1], blue_acts[k * 4 + 2], blue_acts[k * 4 + 3]);
      }
    } else {
      apply_scripted_blue_actions();
    }

    step_crossfire_shots_r = step_multi_shots_r = step_bodyblock_shots_r = step_preaim_shots_r = 0.0f;
    step_spread_sum_r = 0.0f; step_spread_cnt = 0;

    for (int s = 0; s < num_substeps && !done; ++s) {
      tick_substep(0.1f);
    }

    if (pure_win_reward) {
      // 100% PURE OFFICIAL WIN/LOSS SPARSE REWARD (ZERO manual dense reward shaping!)
      float r_term = 0.0f;
      if (done) {
        if (winner == 0) r_term = 1.0f;
        else if (winner == 1) r_term = -1.0f;
        else r_term = -0.10f;
      }
      red_rewards_out[0] = r_term;
      red_rewards_out[1] = r_term;
      red_rewards_out[2] = r_term;
      return;
    }

    // Pure-Win + Zero-Sum Combat Tempo Rewards (ZERO artificial node/spread/crossfire rewards — let real physics teach them!)
    int team_dk = (rob[0].kills - prev_k[0]) + (rob[1].kills - prev_k[1]) + (rob[2].kills - prev_k[2]);
    int team_dd = (rob[0].deaths - prev_d[0]) + (rob[1].deaths - prev_d[1]) + (rob[2].deaths - prev_d[2]);
    float team_r = 0.0f;

    if (mode == 0) {
      // Skirmish reward: pure teamfight dominance (kills, deaths, net damage, winning the round!)
      team_r += 2.2f * static_cast<float>(team_dk - team_dd);
      if (done) {
        if (winner == 0) team_r += 12.0f;
        else if (winner == 1) team_r -= 12.0f;
      }
    } else {
      // Full match reward: pure win + zero-sum teamfight tempo + territory/control milestones
      float ctrl_d = (team[0].control - team[1].control) - prev_ctrl_diff;
      team_r += 0.085f * ctrl_d;
      team_r += 1.35f * static_cast<float>(team_dk - team_dd);
      if (prev_out_own0 != 0 && team[0].out_owner == 0) team_r += 0.65f;
      if (prev_out_own0 == 0 && team[0].out_owner != 0) team_r -= 0.65f;
      if (prev_out_own1 != 0 && team[1].out_owner == 0) team_r += 0.65f;
      if (prev_out_own1 == 0 && team[1].out_owner != 0) team_r -= 0.65f;
      if (prev_base_own0 != 0 && team[0].base_owner == 0) team_r += 0.80f;
      if (prev_base_own0 == 0 && team[0].base_owner != 0) team_r -= 0.80f;
      if (prev_base_own1 != 0 && team[1].base_owner == 0) team_r += 0.80f;
      if (prev_base_own1 == 0 && team[1].base_owner != 0) team_r -= 0.80f;
      if (prev_post1 == 1 && prev_out_hp1 > 0 && (team[1].outpost_hp <= 0 || post_owner(1) == 0)) team_r += 2.20f;
      if (prev_post0 == 0 && prev_out_hp0 > 0 && (team[0].outpost_hp <= 0 || post_owner(0) == 1)) team_r -= 1.20f;
      if (prev_out_hp0 <= 0 && full_post(0, 0)) team_r += 0.90f;
      // v14.3 Comeback Objective Shaping: reward breaking Blue Outpost, flipping territory & recovering deficit while behind!
      if (prev_ctrl_diff <= -35.0f && t >= 120.0f) {
        float dmg_blue_out = prev_post1 == 1 ? std::max(0.0f, prev_out_hp1 - team[1].outpost_hp) : 0.0f;
        team_r += 0.0040f * dmg_blue_out;
        if (prev_post1 == 1 && prev_out_hp1 > 0 && (team[1].outpost_hp <= 0 || post_owner(1) == 0)) team_r += 3.5f;
        if (prev_out_own1 != 0 && team[1].out_owner == 0) team_r += 2.5f;
        if (prev_base_own1 != 0 && team[1].base_owner == 0) team_r += 2.5f;
        if (ctrl_d > 0.0f) team_r += 0.025f * ctrl_d;
      }
      if (done) {
        if (winner == 0) team_r += 42.0f;
        else if (winner == 1) team_r -= 42.0f;
        else team_r -= 4.0f; // Discourage passive 0:0 stalemate camping!
      }
    }

    // v13.1 Team-Push & Anti-Free-Rider context (eliminates passive Own-Half squatting during pushes & comebacks!)
    bool any_ally_opp_fort = false;
    bool any_ally_deep = false;
    bool opp_in_own_half = false;
    int own_active_cnt = 0;
    int opp_field_active_cnt = 0;
    for (int rk = 0; rk < 3; ++rk) {
      if (rob[rk].alive && !rob[rk].weakened) {
        own_active_cnt += 1;
        if (rob[rk].x >= 17.5f) any_ally_deep = true;
        if (mode == 1 && (g_map.zone_bits[rob[rk].cell] & Z_BLUE_FORT) &&
            team[1].outpost_hp <= 0.0f && team[1].out_owner == 0 &&
            (team[1].base_owner != 0 || (t >= 180.0f && !team[1].base_armor_open))) {
          any_ally_opp_fort = true;
        }
      }
      const Robot& eb = rob[3 + rk];
      if (eb.alive && !eb.weakened) {
        if (eb.x <= 14.5f) opp_in_own_half = true;
        if ((g_map.zone_bits[eb.cell] & Z_BLUE_SUP) == 0) opp_field_active_cnt += 1;
      }
    }
    float comeback_urg = std::clamp(std::max(0.0f, team[1].control - team[0].control) / std::max(15.0f, (duration_s - t) * 3.0f), 0.0f, 1.0f);

    for (int k = 0; k < 3; ++k) {
      float dk = static_cast<float>(rob[k].kills - prev_k[k]);
      float dd = static_cast<float>(rob[k].deaths - prev_d[k]);
      float ddr = rob[k].dmg_dealt_robots - prev_dd[k];
      float ddt = rob[k].dmg_taken_robots - prev_dt[k];
      float cured = (prev_wk[k] && !rob[k].weakened && rob[k].alive) ? 0.50f : 0.0f;
      // v15.2: Reward completing low-HP tactical retreats (<40% -> >=78% HP at OwnSup/OwnOut) instead of dying & draining buyback gold!
      float healed_low = static_cast<float>(std::max(0, rob[k].low_hp_retreats_healed - prev_heal[k]));
      if (mode == 1 && healed_low > 0.0f) {
        cured += ((k == 0) ? 1.15f : 0.75f) * healed_low;
      }
      if (mode == 1 && dd > 0.0f) {
        // Extra full-match death cost reflecting 180-340 buyback gold drain & enemy XP feed!
        cured -= ((k == 0) ? 0.45f : 0.30f) * dd;
      }
      float br = static_cast<float>(rob[k].fortress_breaches - prev_br[k]) * 1.20f;
      // Strictly zero-sum combat trade (no heal-farming bonus, no pacifist negative-EV penalty!)
      float sw_pen = healthy_switched[k] ? -0.025f : 0.0f;
      // RMUC anti-ramming foul penalty: discourage chassis-to-chassis crowding (<1.25m) with alive enemies on same level
      float ram_pen = 0.0f;
      if (rob[k].alive && !rob[k].weakened) {
        for (int ek = 0; ek < 3; ++ek) {
          const Robot& e = rob[3 + ek];
          if (e.alive && std::fabs(rob[k].z - e.z) < 0.35f) {
            float d_re = std::hypot(rob[k].x - e.x, rob[k].y - e.y);
            if (d_re < 1.25f) { ram_pen = -0.08f; break; }
          }
        }
      }
      // Incremental Enemy Fortress capture/breach progress reward (encourages converting wipes into Fortress capture/breach instead of spawn camping!)
      bool on_opp_fort_obj = (mode == 1 && rob[k].alive && !rob[k].weakened &&
                              (g_map.zone_bits[rob[k].cell] & Z_BLUE_FORT) &&
                              team[1].outpost_hp <= 0.0f && team[1].out_owner == 0 &&
                              (team[1].base_owner != 0 || (t >= 180.0f && !team[1].base_armor_open)));
      float fort_prog_r = on_opp_fort_obj ? 0.22f : 0.0f;
      // Discourage full-HP/supplied Own-Supply AFK & empty-gun Infantry wandering (teaches clean re-entry & rearm into weights!)
      float sup_afk_pen = 0.0f;
      float push_sync_r = 0.0f;
      if (mode == 1 && rob[k].alive && !rob[k].weakened) {
        bool in_own_sup = (g_map.zone_bits[rob[k].cell] & Z_RED_SUP) != 0;
        bool need_ammo_k = (k > 0) ? (rob[k].ammo < 45.0f && team[0].gold >= 100.0f && team[0].ammo_17mm_bought < 990.0f)
                                   : (rob[k].ammo < 60.0f && rob[k].free_ammo_bank >= 40.0f);
        if (in_own_sup && (rob[k].hp >= rob[k].max_hp * 0.80f) && !need_ammo_k && rob[k].time_since_combat >= 1.2f) {
          // v15.1: crisp exit out of OwnSup once healed & supplied (prevents Sentry squatting at (2,1) waiting for ammo!)
          sup_afk_pen = (k == 0) ? -0.35f : -0.22f;
        } else if (k > 0 && rob[k].ammo <= 8.0f && team[0].gold >= 80.0f && team[0].ammo_17mm_bought < 990.0f && !on_opp_fort_obj) {
          sup_afk_pen = -0.18f;
        } else if (k == 0 && rob[0].ammo <= 12.0f && rob[0].free_ammo_bank >= 50.0f && !on_opp_fort_obj) {
          sup_afk_pen = -0.22f;
        }
        if (k == 0 && prev_sen_ammo < 120.0f) {
          float claimed_free = std::max(0.0f, prev_sen_bank - rob[0].free_ammo_bank);
          if (claimed_free >= 30.0f) {
            sup_afk_pen += 0.45f * std::min(1.0f, claimed_free / 100.0f);
          }
        }
        // v15.2: Role-aligned Outpost siege & low-HP peel-back shaping
        float d_struct_k = std::max(0.0f, rob[k].dmg_dealt_struct - prev_struct_dmg[k]);
        if (k == 0 && d_struct_k > 0.5f && prev_out_hp1 > 0.0f) {
          sup_afk_pen += 0.016f * d_struct_k;
        }
        if (k == 0 && prev_post1 == 1 && prev_out_hp1 > 0 && (team[1].outpost_hp <= 0 || post_owner(1) == 0) && d_struct_k > 0.5f) {
          sup_afk_pen += 2.20f;
        }
        // Tactical peel-back incentive when Sentry is critically low (<32% HP) under active fire far from Supply
        if (k == 0 && rob[0].hp < rob[0].max_hp * 0.32f && rob[0].recent_dmg_2s >= 18.0f && rob[0].x >= 11.5f) {
          float s_tx_p = g_map.snapped[rob[0].target_cell][0];
          if (s_tx_p <= 4.5f) {
            sup_afk_pen += 0.16f;
          } else if (s_tx_p >= 14.5f) {
            sup_afk_pen -= 0.14f;
          }
        }
        if ((any_ally_opp_fort || (own_active_cnt - opp_field_active_cnt >= 2)) &&
            rob[k].hp >= rob[k].max_hp * 0.65f && !need_ammo_k && rob[k].x >= 14.0f) {
          push_sync_r += 0.08f;
        } else if (rob[k].hp >= rob[k].max_hp * 0.80f && !need_ammo_k && rob[k].time_since_combat >= 3.0f &&
                   rob[k].x <= 12.5f && !opp_in_own_half &&
                   (any_ally_opp_fort || any_ally_deep || comeback_urg > 0.25f)) {
          push_sync_r -= 0.12f;
        }
      }
      float stance_r = 0.0f;
      if (!use_pos_stance_ctrl && mode == 1 && k == 0 && rob[0].alive && !rob[0].weakened) {
        int s_vis_7m = 0;
        for (int ek = 0; ek < 3; ++ek) {
          if (rob[0].vis_now[ek] && std::hypot(rob[0].mem_x[ek] - rob[0].x, rob[0].mem_y[ek] - rob[0].y) <= 7.5f) {
            ++s_vis_7m;
          }
        }
        float s_tx = g_map.snapped[rob[0].target_cell][0], s_ty = g_map.snapped[rob[0].target_cell][1];
        float s_dist_tgt = std::hypot(s_tx - rob[0].x, s_ty - rob[0].y);
        bool s_in_fight = (s_vis_7m > 0) || (rob[0].time_since_combat < 2.0f);
        bool s_retreating_low = (rob[0].hp < rob[0].max_hp * 0.50f) && ((rob[0].x - s_tx) >= 3.0f) && (s_tx <= 9.0f);
        // Guard scarce 15s enhanced budgets against empty-air spawn burn & stationary drain
        if ((rob[0].stance == 4 || rob[0].stance == 5) && !s_in_fight && rob[0].time_since_combat >= 2.5f) {
          stance_r -= 0.28f;
        } else if (rob[0].stance == 3 && !rob[0].is_moving && s_dist_tgt < 1.5f) {
          stance_r -= 0.25f;
        }
        // Mobility vs Combat & Clutch Enhanced alignment (RL chooses attack vs defense vs enh_* freely!)
        if (s_retreating_low) {
          if (rob[0].stance == 0) stance_r += 0.35f;
          else if (rob[0].stance == 3) stance_r += 0.48f;
          else if (rob[0].stance == 1 || rob[0].stance == 4) stance_r -= 0.30f;
        } else if (!s_in_fight && (s_dist_tgt >= 3.5f || t < 15.0f)) {
          if (rob[0].stance == 0) stance_r += 0.35f;
          else if (rob[0].stance == 3 && s_dist_tgt >= 6.0f) stance_r += 0.40f;
          else if (rob[0].stance == 1 || rob[0].stance == 2 || rob[0].stance == 4 || rob[0].stance == 5) stance_r -= 0.35f;
        } else if (s_in_fight) {
          bool under_pressure = (s_vis_7m >= 2) || (rob[0].hp < rob[0].max_hp * 0.55f) || (team[1].radar_dbl_active_s > 0.0f);
          if (rob[0].stance == 0 || rob[0].stance == 3) stance_r -= 0.30f;
          else if (rob[0].stance == 5 && under_pressure) stance_r += 0.42f;
          else if (rob[0].stance == 2 && under_pressure) stance_r += 0.15f;
          else if (rob[0].stance == 4 && s_vis_7m >= 1 && (rob[0].heat > rob[0].heat_limit * 0.20f || team[0].radar_dbl_active_s > 0.0f || rob[0].hp >= rob[0].max_hp * 0.45f)) stance_r += 0.25f;
          else if (rob[0].stance == 1 && s_vis_7m >= 1 && !under_pressure) stance_r += 0.10f;
        }
      }
      // v15: Physics-grounded team geometry shaping (penalize body-blocking ally firing lane, reward >=45 deg crossfire!)
      float geom_r = 0.0f;
      if (step_multi_shots_r > 0.05f) {
        geom_r += 0.14f * std::min(1.0f, step_crossfire_shots_r / 1.5f);
        geom_r -= 0.16f * std::min(1.0f, step_bodyblock_shots_r / 1.5f);
      }
      // Re-scaled damage delta (0.0085 vs 0.0052) compensates for 10 HP vs 20 HP real RMUC 2027 17mm damage!
      float indiv = 0.60f * (dk - dd) + 0.0085f * (ddr - ddt) + cured + br + sw_pen + ram_pen + fort_prog_r + sup_afk_pen + push_sync_r + stance_r + geom_r;
      red_rewards_out[k] = team_r + indiv;
    }
  }
};

struct VecEnvPool {
  std::vector<MatchEnv> envs;
  uint64_t seed_counter = 1000;
};

} // namespace rmuc_v10

#if defined(_WIN32) && defined(_MSC_VER)
#define RMUC_EXPORT __declspec(dllexport)
#else
#define RMUC_EXPORT
#endif

extern "C" {

RMUC_EXPORT int rmuc_v10_load_map(const char* bin_path) {
  return rmuc_v10::g_map.load(bin_path) ? 1 : 0;
}

RMUC_EXPORT void* rmuc_v10_create(int num_envs, uint64_t base_seed) {
  auto* pool = new rmuc_v10::VecEnvPool();
  pool->envs.resize(static_cast<size_t>(num_envs));
  pool->seed_counter = base_seed;
  return pool;
}

RMUC_EXPORT void rmuc_v10_destroy(void* ptr) {
  delete static_cast<rmuc_v10::VecEnvPool*>(ptr);
}

RMUC_EXPORT void rmuc_v10_reset_all(void* ptr, const int32_t* modes, const int32_t* blue_styles) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  const int n = static_cast<int>(pool->envs.size());
  for (int i = 0; i < n; ++i) {
    uint64_t sd = ++pool->seed_counter * 6364136223846793005ULL + 1442695040888963407ULL;
    pool->envs[i].reset(modes[i], sd, blue_styles[i]);
  }
}

RMUC_EXPORT void rmuc_v10_get_obs(
    void* ptr,
    int for_team,
    float* spatial_out,      // [E, 3, 18, 28, 15]
    float* vec_out,          // [E, 3, 48]
    float* critic_out,       // [E, 84] (nullable)
    float* cell_mask_out,    // [E, 3, 420]
    float* stance_mask_out,  // [E, 3, 6]
    float* econ_mask_out) {  // [E, 3, 3]
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  const int E = static_cast<int>(pool->envs.size());
  #pragma omp parallel for schedule(static) if(E >= 8)
  for (int e = 0; e < E; ++e) {
    pool->envs[e].write_team_obs(
        for_team,
        spatial_out + static_cast<size_t>(e) * (3 * rmuc_v10::OBS_CH * rmuc_v10::N),
        vec_out + static_cast<size_t>(e) * (3 * rmuc_v10::OBS_VEC),
        cell_mask_out + static_cast<size_t>(e) * (3 * rmuc_v10::N),
        stance_mask_out + static_cast<size_t>(e) * (3 * 6),
        econ_mask_out + static_cast<size_t>(e) * (3 * 3));
    if (critic_out != nullptr) {
      pool->envs[e].write_critic_state(for_team, critic_out + static_cast<size_t>(e) * rmuc_v10::CRITIC_VEC);
    }
  }
}

// Step all envs 1.0s (10 substeps), auto-reset done envs, and write episode summary metrics for finished episodes!
// blue_acts_ptr: [E, 3, 4] or nullptr (or per-env use_blue_rl[e] == 0 -> scripted!)
// ep_stats_out: [E, 10] -> [done_flag, winner, ctrl_diff, r_kills, b_kills, avg_spread, xf_rate, bb_rate, low_hp_heals, ep_t]
// ep_visit_out: [E, 420] -> normalized Red visitation heatmap when done (nullable)
RMUC_EXPORT void rmuc_v10_step_all(
    void* ptr,
    const int32_t* red_acts,      // [E, 3, 4]
    const int32_t* blue_acts,     // [E, 3, 4] or nullptr
    const int32_t* use_blue_rl,   // [E] (0=scripted, 1=use blue_acts)
    const int32_t* next_modes,    // [E] mode for auto-reset
    const int32_t* next_bstyles,  // [E] blue script style for auto-reset
    float* rewards_out,           // [E, 3]
    uint8_t* dones_out,           // [E]
    float* ep_stats_out,          // [E, 10]
    float* ep_visit_out) {        // [E, 420] or nullptr
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  const int E = static_cast<int>(pool->envs.size());
  std::vector<uint64_t> reset_seeds(static_cast<size_t>(E));
  for (int e = 0; e < E; ++e) {
    reset_seeds[e] = ++pool->seed_counter * 6364136223846793005ULL + 1442695040888963407ULL;
  }

  #pragma omp parallel for schedule(static) if(E >= 8)
  for (int e = 0; e < E; ++e) {
    auto& env = pool->envs[e];
    const int32_t* ba = (blue_acts != nullptr && use_blue_rl[e] != 0) ? (blue_acts + e * 12) : nullptr;
    // 1.5s macro step (15 x 0.1s physics substeps): crisp low-HP reaction + smooth commitment!
    env.step_macro(red_acts + e * 12, ba, rewards_out + e * 3, 15);
    dones_out[e] = env.done ? 1 : 0;
    float* st = ep_stats_out + e * rmuc_v10::EP_STATS_DIM;
    if (env.done) {
      st[0] = 1.0f;
      st[1] = static_cast<float>(env.winner);
      st[2] = env.team[0].control - env.team[1].control;
      st[3] = static_cast<float>(env.ep_kills_r);
      st[4] = static_cast<float>(env.ep_kills_b);
      st[5] = (env.ep_spread_cnt > 0) ? (env.ep_spread_sum_r / static_cast<float>(env.ep_spread_cnt)) : 0.0f;
      st[6] = (env.ep_multi_shots_r > 0.05f) ? (env.ep_crossfire_shots_r / env.ep_multi_shots_r) : 0.0f;
      st[7] = (env.ep_multi_shots_r > 0.05f) ? (env.ep_bodyblock_shots_r / env.ep_multi_shots_r) : 0.0f;
      st[8] = static_cast<float>(env.ep_low_hp_heals_r);
      st[9] = env.t;
      st[10] = static_cast<float>(env.ep_pursuit_kills_r);
      st[11] = static_cast<float>(env.ep_spindown_deaths_r);
      st[12] = static_cast<float>(env.ep_buybacks_r);
      st[13] = static_cast<float>(env.ep_remote_heals_r);
      st[14] = env.team[0].gold;
      st[15] = static_cast<float>(env.ep_outpost_kills_r);
      st[16] = env.rob[0].dmg_dealt_robots + env.rob[1].dmg_dealt_robots + env.rob[2].dmg_dealt_robots;
      st[17] = env.rob[0].dmg_taken_robots + env.rob[1].dmg_taken_robots + env.rob[2].dmg_taken_robots;
      if (ep_visit_out != nullptr) {
        float* vo = ep_visit_out + static_cast<size_t>(e) * rmuc_v10::N;
        float tot = 1e-6f;
        for (int c = 0; c < rmuc_v10::N; ++c) tot += env.ep_visitation_r[c];
        for (int c = 0; c < rmuc_v10::N; ++c) vo[c] = env.ep_visitation_r[c] / tot;
      }
      env.reset(next_modes[e], reset_seeds[e], next_bstyles[e]);
    } else {
      st[0] = 0.0f;
    }
  }
}

// Direct single-env diagnostic helpers (unit tests & physics sanity checks!)
RMUC_EXPORT void rmuc_v10_get_robot_states(void* ptr, int env_idx, float* out6x8) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  const auto& env = pool->envs[env_idx];
  for (int i = 0; i < 6; ++i) {
    const auto& r = env.rob[i];
    float* o = out6x8 + i * 8;
    o[0] = r.x; o[1] = r.y; o[2] = r.z; o[3] = r.hp;
    o[4] = r.ammo; o[5] = r.alive ? 1.0f : 0.0f;
    o[6] = static_cast<float>(r.cell); o[7] = static_cast<float>(r.kills);
  }
}

RMUC_EXPORT void rmuc_v10_set_pure_win(void* ptr, int enabled) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  for (auto& env : pool->envs) env.pure_win_reward = (enabled != 0);
}

RMUC_EXPORT void rmuc_v10_set_eval_aim(void* ptr, float red_aim, float blue_aim) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  bool enable = (red_aim > 0.0f && blue_aim > 0.0f);
  for (auto& env : pool->envs) {
    env.eval_aim_override_active = enable;
    if (enable) {
      env.eval_red_aim = red_aim;
      env.eval_blue_aim = blue_aim;
      env.team[0].aim_skill = red_aim;
      env.team[1].aim_skill = blue_aim;
    }
  }
}

RMUC_EXPORT void rmuc_v10_set_eval_mechs(void* ptr, int radar_vuln_mode, int dart_mode) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  for (auto& env : pool->envs) {
    env.eval_radar_vuln_mode = radar_vuln_mode;
    env.eval_dart_mode = dart_mode;
  }
}

RMUC_EXPORT void rmuc_v10_set_curriculum(void* ptr, float endgame_prob, int scenario_override) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  for (auto& env : pool->envs) {
    env.endgame_curriculum_prob = endgame_prob;
    env.eval_scenario_override = scenario_override;
  }
}

RMUC_EXPORT void rmuc_v10_set_pos_stance_ctrl(void* ptr, int enabled) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  for (auto& env : pool->envs) {
    env.use_pos_stance_ctrl = (enabled != 0);
  }
}

RMUC_EXPORT void rmuc_v10_get_scripted_acts(void* ptr, int for_team, const int32_t* styles, int32_t* out_acts) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  const int E = static_cast<int>(pool->envs.size());
  #pragma omp parallel for schedule(static) if(E >= 8)
  for (int e = 0; e < E; ++e) {
    pool->envs[e].compute_scripted_team_actions(for_team, styles[e], out_acts + e * 12);
  }
}

RMUC_EXPORT void rmuc_v10_force_robot_cell_hp(void* ptr, int env_idx, int r_idx, int cell, float hp, float turret_yaw, float hold_s) {
  auto* pool = static_cast<rmuc_v10::VecEnvPool*>(ptr);
  auto& r = pool->envs[env_idx].rob[r_idx];
  r.cell = r.target_cell = cell;
  r.x = rmuc_v10::g_map.snapped[cell][0];
  r.y = rmuc_v10::g_map.snapped[cell][1];
  r.z = rmuc_v10::g_map.snapped[cell][2];
  r.prev_x = r.x;
  r.prev_y = r.y;
  r.vx = 0.0f;
  r.vy = 0.0f;
  r.hp = hp;
  r.alive = hp > 0.0f;
  r.turret_yaw = turret_yaw;
  r.hold_time_s = hold_s;
  r.aim_settle = (hold_s >= 1.0f) ? 1.0f : 0.55f;
  pool->envs[env_idx].team[0].aim_skill = 1.0f;
  pool->envs[env_idx].team[1].aim_skill = 1.0f;
  pool->envs[env_idx].team[0].range_floor = 0.55f;
  pool->envs[env_idx].team[1].range_floor = 0.55f;
  pool->envs[env_idx].update_perception(0.0f);
}

} // extern "C"
