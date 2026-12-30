// RMUC 2027 Native C++20 GDExtension for Godot 4.3 (Plan A Accelerator):
//   1. FastCamPBO: Zero-stall Triple-Buffered OpenGL PBO async readback -> Lock-Free POSIX SHM (/rmuc2027_aim_shm)
//   2. AIAimPool250Hz: Native 250 Hz Isomorphic Auto-Aim for all AI vehicles using the exact C++20 V-APF kit
//      (vapf_tracker.hpp + pnp_cov_adapter.hpp) + RK2 Aerodynamic Ballistics + Second-Order Position MPC.

#include "gdextension_interface.h"

#include <vapf/pnp_cov_adapter.hpp>
#include <vapf/vapf_tracker.hpp>

#include <Eigen/Dense>
#include <GL/gl.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <memory>
#include <random>
#include <unordered_map>
#include <vector>

namespace {

// ============================================================================
// 1. Lock-Free POSIX Shared Memory Layout (byte-identical to szu_autoaim_bridge.py)
// ============================================================================
constexpr const char* kAimShmName = "/rmuc2027_aim_shm";
constexpr uint32_t kShmMagic = 0x38324D52u;  // "RM28"
constexpr uint32_t kShmW = 640;
constexpr uint32_t kShmH = 480;
constexpr uint32_t kShmImgBytes = kShmW * kShmH * 3;

struct alignas(64) AimShmLayout {
  // Godot -> Python request block (cache line 0..1)
  std::atomic<uint64_t> req_seq;
  uint32_t magic;
  uint32_t width;
  uint32_t height;
  uint32_t active;
  double ts;
  float yaw;
  float pitch;
  float cam_x, cam_y, cam_z;
  float vx, vy, vz;
  float fx, fy, v0;
  uint32_t target_priority;  // 0=auto, 1=robot (combat), 2=outpost (siege)

  // Python -> Godot response block (cache line 2)
  alignas(64) std::atomic<uint64_t> resp_seq;
  uint32_t resp_valid;
  uint32_t resp_fire;
  float resp_yaw;
  float resp_pitch;
  float resp_latency_ms;
  uint32_t _pad1;

  // Upright RGB888 image payload (offset 256)
  alignas(256) uint8_t rgb[kShmImgBytes];
};

static_assert(offsetof(AimShmLayout, req_seq) == 0);
static_assert(offsetof(AimShmLayout, ts) == 24);
static_assert(offsetof(AimShmLayout, resp_seq) == 128);
static_assert(offsetof(AimShmLayout, rgb) == 256);

// ============================================================================
// 2. Dynamic OpenGL 3.3 PBO / FBO Loader (zero GLAD dependency)
// ============================================================================
#ifndef GL_READ_FRAMEBUFFER
#define GL_READ_FRAMEBUFFER 0x8CA8
#define GL_READ_FRAMEBUFFER_BINDING 0x8CAA
#define GL_COLOR_ATTACHMENT0 0x8CE0
#define GL_PIXEL_PACK_BUFFER 0x88EB
#define GL_PIXEL_PACK_BUFFER_BINDING 0x88ED
#define GL_STREAM_READ 0x88E1
#define GL_MAP_READ_BIT 0x0001
#endif

using PFN_glGenBuffers = void (*)(GLsizei, GLuint*);
using PFN_glDeleteBuffers = void (*)(GLsizei, const GLuint*);
using PFN_glBindBuffer = void (*)(GLenum, GLuint);
using PFN_glBufferData = void (*)(GLenum, ptrdiff_t, const void*, GLenum);
using PFN_glMapBufferRange = void* (*)(GLenum, ptrdiff_t, ptrdiff_t, GLbitfield);
using PFN_glUnmapBuffer = GLboolean (*)(GLenum);
using PFN_glGenFramebuffers = void (*)(GLsizei, GLuint*);
using PFN_glDeleteFramebuffers = void (*)(GLsizei, const GLuint*);
using PFN_glBindFramebuffer = void (*)(GLenum, GLuint);
using PFN_glFramebufferTexture2D = void (*)(GLenum, GLenum, GLenum, GLuint, GLint);
using PFN_glXGetProcAddress = void* (*)(const uint8_t*);

struct GLProcs {
  PFN_glGenBuffers GenBuffers = nullptr;
  PFN_glDeleteBuffers DeleteBuffers = nullptr;
  PFN_glBindBuffer BindBuffer = nullptr;
  PFN_glBufferData BufferData = nullptr;
  PFN_glMapBufferRange MapBufferRange = nullptr;
  PFN_glUnmapBuffer UnmapBuffer = nullptr;
  PFN_glGenFramebuffers GenFramebuffers = nullptr;
  PFN_glDeleteFramebuffers DeleteFramebuffers = nullptr;
  PFN_glBindFramebuffer BindFramebuffer = nullptr;
  PFN_glFramebufferTexture2D FramebufferTexture2D = nullptr;
  bool loaded = false;

  static void* load_sym(const char* name) {
    static auto glx_get = reinterpret_cast<PFN_glXGetProcAddress>(dlsym(RTLD_DEFAULT, "glXGetProcAddressARB"));
    if (!glx_get) glx_get = reinterpret_cast<PFN_glXGetProcAddress>(dlsym(RTLD_DEFAULT, "glXGetProcAddress"));
    if (glx_get) {
      if (void* p = glx_get(reinterpret_cast<const uint8_t*>(name))) return p;
    }
    return dlsym(RTLD_DEFAULT, name);
  }

  bool ensure() {
    if (loaded) return true;
    GenBuffers = reinterpret_cast<PFN_glGenBuffers>(load_sym("glGenBuffers"));
    DeleteBuffers = reinterpret_cast<PFN_glDeleteBuffers>(load_sym("glDeleteBuffers"));
    BindBuffer = reinterpret_cast<PFN_glBindBuffer>(load_sym("glBindBuffer"));
    BufferData = reinterpret_cast<PFN_glBufferData>(load_sym("glBufferData"));
    MapBufferRange = reinterpret_cast<PFN_glMapBufferRange>(load_sym("glMapBufferRange"));
    UnmapBuffer = reinterpret_cast<PFN_glUnmapBuffer>(load_sym("glUnmapBuffer"));
    GenFramebuffers = reinterpret_cast<PFN_glGenFramebuffers>(load_sym("glGenFramebuffers"));
    DeleteFramebuffers = reinterpret_cast<PFN_glDeleteFramebuffers>(load_sym("glDeleteFramebuffers"));
    BindFramebuffer = reinterpret_cast<PFN_glBindFramebuffer>(load_sym("glBindFramebuffer"));
    FramebufferTexture2D = reinterpret_cast<PFN_glFramebufferTexture2D>(load_sym("glFramebufferTexture2D"));
    loaded = (GenBuffers && DeleteBuffers && BindBuffer && BufferData && MapBufferRange &&
              UnmapBuffer && GenFramebuffers && DeleteFramebuffers && BindFramebuffer && FramebufferTexture2D);
    return loaded;
  }
};

struct ExposureMeta {
  double ts = 0.0;
  float yaw = 0.0f, pitch = 0.0f;
  float cam_x = 0.0f, cam_y = 0.0f, cam_z = 0.0f;
  float vx = 0.0f, vy = 0.0f, vz = 0.0f;
  float fx = 579.41f, fy = 579.41f, v0 = 25.0f;
  uint32_t target_priority = 0;
  bool valid = false;
};

class FastCamPBO {
 public:
  FastCamPBO() = default;
  ~FastCamPBO() { shutdown(); }

  bool ensure_shm() {
    if (shm_) return true;
    shm_fd_ = shm_open(kAimShmName, O_CREAT | O_RDWR, 0666);
    if (shm_fd_ < 0) return false;
    if (ftruncate(shm_fd_, sizeof(AimShmLayout)) != 0) {
      close(shm_fd_);
      shm_fd_ = -1;
      return false;
    }
    void* ptr = mmap(nullptr, sizeof(AimShmLayout), PROT_READ | PROT_WRITE, MAP_SHARED, shm_fd_, 0);
    if (ptr == MAP_FAILED) {
      close(shm_fd_);
      shm_fd_ = -1;
      return false;
    }
    shm_ = reinterpret_cast<AimShmLayout*>(ptr);
    shm_->magic = kShmMagic;
    shm_->width = kShmW;
    shm_->height = kShmH;
    shm_->active = 0;
    shm_->req_seq.store(0, std::memory_order_release);
    shm_->resp_seq.store(0, std::memory_order_release);
    shm_->resp_valid = 0;
    shm_->resp_fire = 0;
    return true;
  }

  void set_active(bool active) {
    if (!ensure_shm()) return;
    shm_->active = active ? 1u : 0u;
    if (!active) reset_ring();
  }

  void reset_ring() {
    write_idx_ = 0;
    filled_ = 0;
    for (auto& m : ring_meta_) m.valid = false;
  }

  // Zero-stall triple-buffered async OpenGL PBO capture -> POSIX SHM
  // Returns 1 if a completed frame was published to SHM, 0 if warming up ring, -1 on error.
  int capture_async(uint32_t gl_tex_id, uint32_t w, uint32_t h, const ExposureMeta& meta) {
    if (gl_tex_id == 0 || w != kShmW || h != kShmH) return -1;
    if (!ensure_shm()) return -1;
    if (!gl_.ensure()) return -1;

    if (!pbo_ready_) {
      gl_.GenBuffers(3, pbos_.data());
      for (int i = 0; i < 3; ++i) {
        gl_.BindBuffer(GL_PIXEL_PACK_BUFFER, pbos_[i]);
        gl_.BufferData(GL_PIXEL_PACK_BUFFER, static_cast<ptrdiff_t>(kShmImgBytes), nullptr, GL_STREAM_READ);
      }
      gl_.BindBuffer(GL_PIXEL_PACK_BUFFER, 0);
      gl_.GenFramebuffers(1, &read_fbo_);
      pbo_ready_ = true;
    }

    // Save Godot GL state
    GLint prev_fbo = 0, prev_pbo = 0, prev_align = 4;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &prev_fbo);
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &prev_pbo);
    glGetIntegerv(GL_PACK_ALIGNMENT, &prev_align);

    // 1) Queue non-blocking async GPU -> PBO DMA for current frame
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    gl_.BindFramebuffer(GL_READ_FRAMEBUFFER, read_fbo_);
    gl_.FramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, gl_tex_id, 0);
    gl_.BindBuffer(GL_PIXEL_PACK_BUFFER, pbos_[write_idx_]);
    glReadPixels(0, 0, static_cast<GLsizei>(kShmW), static_cast<GLsizei>(kShmH), GL_RGB, GL_UNSIGNED_BYTE, nullptr);
    ring_meta_[write_idx_] = meta;
    ring_meta_[write_idx_].valid = true;

    // 2) Harvest ALREADY-COMPLETED PBO from 2 frames ago (zero GPU pipeline stall!)
    int published = 0;
    const int read_idx = (write_idx_ + 1) % 3;
    if (filled_ >= 2 && ring_meta_[read_idx].valid) {
      gl_.BindBuffer(GL_PIXEL_PACK_BUFFER, pbos_[read_idx]);
      void* src_ptr = gl_.MapBufferRange(GL_PIXEL_PACK_BUFFER, 0, static_cast<ptrdiff_t>(kShmImgBytes), GL_MAP_READ_BIT);
      if (src_ptr) {
        const auto* src = static_cast<const uint8_t*>(src_ptr);
        const size_t row_bytes = static_cast<size_t>(kShmW) * 3u;
        // Flip OpenGL bottom-up rows to upright top-down RGB888 directly in SHM (~0.04 ms)
        for (uint32_t y = 0; y < kShmH; ++y) {
          std::memcpy(shm_->rgb + static_cast<size_t>(y) * row_bytes,
                      src + static_cast<size_t>(kShmH - 1u - y) * row_bytes, row_bytes);
        }
        gl_.UnmapBuffer(GL_PIXEL_PACK_BUFFER);

        const ExposureMeta& rm = ring_meta_[read_idx];
        shm_->active = 1u;
        shm_->ts = rm.ts;
        shm_->yaw = rm.yaw;
        shm_->pitch = rm.pitch;
        shm_->cam_x = rm.cam_x;
        shm_->cam_y = rm.cam_y;
        shm_->cam_z = rm.cam_z;
        shm_->vx = rm.vx;
        shm_->vy = rm.vy;
        shm_->vz = rm.vz;
        shm_->fx = rm.fx;
        shm_->fy = rm.fy;
        shm_->v0 = rm.v0;
        shm_->target_priority = rm.target_priority;
        shm_->req_seq.fetch_add(1, std::memory_order_release);
        published = 1;
      }
    }

    // Restore Godot GL state cleanly
    gl_.BindBuffer(GL_PIXEL_PACK_BUFFER, static_cast<GLuint>(prev_pbo));
    gl_.BindFramebuffer(GL_READ_FRAMEBUFFER, static_cast<GLuint>(prev_fbo));
    glPixelStorei(GL_PACK_ALIGNMENT, prev_align);

    write_idx_ = (write_idx_ + 1) % 3;
    if (filled_ < 3) ++filled_;
    return published;
  }

  std::array<double, 5> read_response() {
    if (!shm_) return {0.0, 0.0, 0.0, 0.0, 0.0};
    const uint64_t seq = shm_->resp_seq.load(std::memory_order_acquire);
    return {
        static_cast<double>(seq),
        static_cast<double>(shm_->resp_valid),
        static_cast<double>(shm_->resp_yaw),
        static_cast<double>(shm_->resp_pitch),
        static_cast<double>(shm_->resp_fire),
    };
  }

  void shutdown() {
    if (pbo_ready_ && gl_.loaded) {
      gl_.DeleteBuffers(3, pbos_.data());
      gl_.DeleteFramebuffers(1, &read_fbo_);
      pbo_ready_ = false;
    }
    if (shm_) {
      shm_->active = 0;
      munmap(shm_, sizeof(AimShmLayout));
      shm_ = nullptr;
    }
    if (shm_fd_ >= 0) {
      close(shm_fd_);
      shm_fd_ = -1;
    }
  }

 private:
  GLProcs gl_;
  std::array<GLuint, 3> pbos_{0, 0, 0};
  GLuint read_fbo_ = 0;
  bool pbo_ready_ = false;
  int write_idx_ = 0;
  int filled_ = 0;
  std::array<ExposureMeta, 3> ring_meta_{};
  int shm_fd_ = -1;
  AimShmLayout* shm_ = nullptr;
};

// ============================================================================
// 3. Second-Order Position MPC (exact match to szu_autoaim_bridge.py & Godot gimbal plant)
// ============================================================================
class SecondOrderPositionMPC {
 public:
  static constexpr int H = 16;

  explicit SecondOrderPositionMPC(double wn = 22.0, double zeta = 0.92, double dt_horizon = 0.02,
                                  double q_pos = 12.0, double r_du = 0.35,
                                  double max_rate_deg_s = 720.0, double max_lead_deg = 6.0)
      : dt_horizon_(dt_horizon), max_rate_deg_s_(max_rate_deg_s), max_lead_deg_(max_lead_deg) {
    // Exact 3-state 2nd-order gimbal plant: x = [theta, omega, c]^T, u = delta_c
    // Horizon step dt_horizon = 0.02s -> 16 * 0.02 = 0.32s lookahead (covers full wn=22 settling time!)
    Eigen::Matrix3d Ac = Eigen::Matrix3d::Zero();
    Ac(0, 1) = 1.0;
    Ac(1, 0) = -wn * wn;
    Ac(1, 1) = -2.0 * zeta * wn;
    Ac(1, 2) = wn * wn;

    const Eigen::Matrix3d At = Ac * dt_horizon;
    const Eigen::Matrix3d At2 = At * At;
    const Eigen::Matrix3d At3 = At2 * At;
    const Eigen::Matrix3d At4 = At3 * At;
    A_ = Eigen::Matrix3d::Identity() + At + 0.5 * At2 + (1.0 / 6.0) * At3 + (1.0 / 24.0) * At4;
    B_ = Eigen::Vector3d(0.0, 0.0, 1.0);

    Eigen::Matrix<double, H, 3> Phi = Eigen::Matrix<double, H, 3>::Zero();
    Eigen::Matrix<double, H, H> Gamma = Eigen::Matrix<double, H, H>::Zero();
    Eigen::Matrix3d Ak = Eigen::Matrix3d::Identity();
    for (int k = 0; k < H; ++k) {
      Ak = A_ * Ak;
      Phi.row(k) = Ak.row(0);
      Eigen::Matrix3d Aj = Eigen::Matrix3d::Identity();
      for (int j = k; j >= 0; --j) {
        Gamma(k, j) = (Aj * B_)(0);
        Aj = A_ * Aj;
      }
    }
    Eigen::Matrix<double, H, H> Hess = q_pos * (Gamma.transpose() * Gamma) + r_du * Eigen::Matrix<double, H, H>::Identity();
    Eigen::Matrix<double, H, H> InvH = Hess.ldlt().solve(Eigen::Matrix<double, H, H>::Identity());
    K_ref_ = q_pos * (InvH.row(0) * Gamma.transpose());
    K_x_ = K_ref_ * Phi;
  }

  void reset(double angle_deg = 0.0) {
    x_ = Eigen::Vector3d(angle_deg, 0.0, angle_deg);
    last_meas_deg_ = angle_deg;
    initialized_ = false;
  }

  double update_trajectory(const std::array<double, H>& ref_deg, double measured_deg, double dt_app) {
    if (!initialized_ || !std::isfinite(x_(0)) || !std::isfinite(x_(1)) || !std::isfinite(x_(2))) {
      x_ = Eigen::Vector3d(measured_deg, 0.0, measured_deg);
      last_meas_deg_ = measured_deg;
      initialized_ = true;
    }
    const double dt_s = std::max(dt_app, 1e-3);
    double d_meas = std::fmod(measured_deg - last_meas_deg_ + 180.0, 360.0);
    if (d_meas < 0.0) d_meas += 360.0;
    d_meas -= 180.0;
    const double vel = std::clamp(d_meas / dt_s, -max_rate_deg_s_, max_rate_deg_s_);
    last_meas_deg_ = measured_deg;

    const double unwrapped_base = measured_deg;
    x_(0) = unwrapped_base;
    x_(1) = 0.65 * x_(1) + 0.35 * vel;
    double c_err = std::fmod(x_(2) - unwrapped_base + 180.0, 360.0);
    if (c_err < 0.0) c_err += 360.0;
    c_err -= 180.0;
    x_(2) = unwrapped_base + c_err;

    Eigen::Matrix<double, H, 1> r_vec;
    for (int k = 0; k < H; ++k) {
      double e = std::fmod(ref_deg[k] - unwrapped_base + 180.0, 360.0);
      if (e < 0.0) e += 360.0;
      e -= 180.0;
      r_vec(k) = unwrapped_base + e;
    }

    // Scale discrete horizon increment to actual applied dt_app, enforce lead bound THEN strict rate bound!
    double du_horizon = (K_ref_ * r_vec - K_x_ * x_)(0);
    if (!std::isfinite(du_horizon)) du_horizon = 0.0;
    const double scale = std::clamp(dt_s / dt_horizon_, 0.1, 1.5);
    const double max_step = max_rate_deg_s_ * dt_s;
    const double raw_next = std::clamp(x_(2) + du_horizon * scale, r_vec(0) - max_lead_deg_, r_vec(0) + max_lead_deg_);
    const double next_c = x_(2) + std::clamp(raw_next - x_(2), -max_step, max_step);
    x_(2) = next_c;
    return std::isfinite(next_c) ? next_c : ref_deg[0];
  }

 private:
  double dt_horizon_;
  double max_rate_deg_s_;
  double max_lead_deg_;
  Eigen::Matrix3d A_;
  Eigen::Vector3d B_;
  Eigen::RowVector<double, H> K_ref_;
  Eigen::RowVector3d K_x_;
  Eigen::Vector3d x_ = Eigen::Vector3d::Zero();
  double last_meas_deg_ = 0.0;
  bool initialized_ = false;
};

// ============================================================================
// 4. Native 250 Hz Isomorphic Auto-Aim Pool (Real IPPE + V-APF + Idea-5 + RK2 + MPC)
// ============================================================================
constexpr double kGravity = 9.81;
// Keep the optional Linux predictor aligned with scripts/pellet_physics.gd.
constexpr double kBulletDragOverM = (0.5 * 1.225 * 0.47 * vapf::kPi * 0.0084 * 0.0084) / 0.0032;

inline Eigen::Vector3d godot_to_flu(double gx, double gy, double gz) noexcept {
  return Eigen::Vector3d(-gz, -gx, gy);
}

inline Eigen::Matrix3d flu_rot_from_godot_yaw_pitch(double yaw, double pitch) noexcept {
  const double cy = std::cos(yaw), sy = std::sin(yaw);
  const double cp = std::cos(pitch), sp = std::sin(pitch);
  const Eigen::Vector3d fwd(cy * cp, sy * cp, sp);
  const Eigen::Vector3d left(-sy, cy, 0.0);
  const Eigen::Vector3d up = fwd.cross(left);
  Eigen::Matrix3d R;
  R.col(0) = fwd;
  R.col(1) = left;
  R.col(2) = up;
  return R;
}

// RK2 Aerodynamic Ballistic Lead (exact 0.40m barrel offset, matched to projectile.gd & szu_autoaim_bridge.py)
inline std::pair<double, double> solve_rk2_ballistic_angles(
    const Eigen::Vector3d& muzzle_flu,
    const Eigen::Vector3d& target_flu,
    const Eigen::Vector3d& v_self_flu,
    double v0,
    double* out_tof = nullptr) noexcept {
  const Eigen::Vector3d d = target_flu - muzzle_flu;
  const double dist = std::max(0.25, d.norm() - 0.40);
  double tof = dist / std::max(v0, 5.0);
  double yaw = 0.0;
  double pitch = 0.0;

  for (int outer = 0; outer < 2; ++outer) {
    const Eigen::Vector3d eff_d = d - v_self_flu * tof;
    const double raw_horiz = std::max(0.05, std::hypot(eff_d.x(), eff_d.y()));
    yaw = std::atan2(eff_d.y(), eff_d.x());
    if (outer == 0) pitch = std::atan2(eff_d.z(), raw_horiz);
    for (int it = 0; it < 4; ++it) {
      const double eff_horiz = std::max(0.05, raw_horiz - 0.40 * std::cos(pitch));
      const double vx0 = v0 * std::cos(pitch);
      const double vz0 = v0 * std::sin(pitch);
      const int steps = 8;
      const double dt = tof / steps;
      double px = 0.0, pz = 0.40 * std::sin(pitch), vx = vx0, vz = vz0;
      for (int s = 0; s < steps; ++s) {
        const double spd1 = std::hypot(vx, vz);
        const double ax1 = -kBulletDragOverM * spd1 * vx;
        const double az1 = -kGravity - kBulletDragOverM * spd1 * vz;
        const double vxm = vx + 0.5 * ax1 * dt;
        const double vzm = vz + 0.5 * az1 * dt;
        const double spd2 = std::hypot(vxm, vzm);
        const double ax2 = -kBulletDragOverM * spd2 * vxm;
        const double az2 = -kGravity - kBulletDragOverM * spd2 * vzm;
        px += vxm * dt;
        pz += vzm * dt;
        vx += ax2 * dt;
        vz += az2 * dt;
      }
      if (px > 0.05) tof *= std::clamp(eff_horiz / px, 0.7, 1.35);
      const double dz_err = eff_d.z() - pz;
      pitch += std::atan2(dz_err, std::max(raw_horiz, 0.25)) * 0.85;
      pitch = std::clamp(pitch, -0.50, 0.62);
    }
  }
  if (out_tof) *out_tof = tof;
  return {yaw, pitch};
}

// ============================================================================
// 4B. Dedicated 3-Plate 120-deg Rotating Outpost EKF Tracker (r = 0.2765 m)
// ============================================================================
class Outpost3PlateTracker {
 public:
  using Vec5 = Eigen::Matrix<double, 5, 1>;
  using Mat5 = Eigen::Matrix<double, 5, 5>;
  using Mat4x5 = Eigen::Matrix<double, 4, 5>;

  static constexpr double kRadius = 0.2765;
  static constexpr double kSlotStep = 2.0 * vapf::kPi / 3.0;

  void reset() {
    inited_ = false;
    t_last_ = 0.0;
    x_.setZero();
    P_.setIdentity();
    updates_ = 0;
  }

  bool initialized() const noexcept { return inited_; }

  static void h_and_H(const Vec5& x, int slot, Eigen::Vector4d& h, Mat4x5& H) {
    const double ang = x(3) + slot * kSlotStep;
    const double c = std::cos(ang), s = std::sin(ang);
    h(0) = x(0) + kRadius * c;
    h(1) = x(1) + kRadius * s;
    h(2) = x(2);
    h(3) = vapf::wrap_angle(ang);
    H.setZero();
    H(0, 0) = 1.0; H(0, 3) = -kRadius * s;
    H(1, 1) = 1.0; H(1, 3) =  kRadius * c;
    H(2, 2) = 1.0;
    H(3, 3) = 1.0;
  }

  void step(double t_sec, const std::vector<vapf::ArmorObservation>& obs_list) {
    if (!inited_) {
      if (obs_list.empty()) return;
      const auto& o = obs_list[0];
      x_ << o.p_world.x() - kRadius * std::cos(o.yaw_world),
            o.p_world.y() - kRadius * std::sin(o.yaw_world),
            o.p_world.z(),
            o.yaw_world,
            0.0;
      P_.setZero();
      P_.diagonal() << 0.03, 0.03, 0.01, 0.08, 12.0;
      t_last_ = t_sec;
      inited_ = true;
      updates_ = 1;
      return;
    }

    const double dt = std::clamp(t_sec - t_last_, 1e-4, 0.25);
    t_last_ = t_sec;

    Mat5 F = Mat5::Identity();
    F(3, 4) = dt;
    Mat5 Q = Mat5::Zero();
    // Outpost tower is fixed in space; omega is constant (+-0.8*PI rad/s)
    Q(0, 0) = 1e-6 * dt;
    Q(1, 1) = 1e-6 * dt;
    Q(2, 2) = 1e-6 * dt;
    const double q_w = (updates_ < 30) ? 12.0 : 0.8;
    Q(3, 3) = 0.25 * dt * dt * dt * dt * q_w;
    Q(3, 4) = 0.5 * dt * dt * dt * q_w;
    Q(4, 3) = Q(3, 4);
    Q(4, 4) = dt * dt * q_w;

    x_ = F * x_;
    x_(3) = vapf::wrap_angle(x_(3));
    P_ = F * P_ * F.transpose() + Q;

    if (obs_list.empty()) return;

    // Update with best front-facing observation(s), associating to nearest of 3 slots (120 deg apart)
    const int n_use = std::min<int>(static_cast<int>(obs_list.size()), 2);
    for (int oi = 0; oi < n_use; ++oi) {
      const auto& o = obs_list[oi];
      int best_sl = 0;
      double best_cost = 1e18;
      Eigen::Vector4d h4;
      Mat4x5 H4;
      for (int sl = 0; sl < 3; ++sl) {
        h_and_H(x_, sl, h4, H4);
        const double dp = (o.p_world - h4.head<3>()).norm();
        const double dy = std::abs(vapf::wrap_angle(o.yaw_world - h4(3)));
        const double cost = dp + 0.30 * dy;
        if (cost < best_cost) {
          best_cost = cost;
          best_sl = sl;
        }
      }
      if (best_cost > 0.75) continue;
      h_and_H(x_, best_sl, h4, H4);
      Eigen::Vector4d y;
      y.head<3>() = o.p_world - h4.head<3>();
      y(3) = vapf::wrap_angle(o.yaw_world - h4(3));

      Eigen::Matrix4d R = Eigen::Matrix4d::Zero();
      R.topLeftCorner<3, 3>() = o.cov_world + Eigen::Matrix3d::Identity() * 3.6e-5;
      R(3, 3) = o.yaw_var;

      Eigen::Matrix4d S = H4 * P_ * H4.transpose() + R + Eigen::Matrix4d::Identity() * 1e-7;
      S = 0.5 * (S + S.transpose());
      const Eigen::Matrix<double, 5, 4> K = S.ldlt().solve(H4 * P_).transpose();
      x_ += K * y;
      x_(3) = vapf::wrap_angle(x_(3));
      x_(4) = std::clamp(x_(4), -5.0, 5.0);
      const Mat5 I_KH = Mat5::Identity() - K * H4;
      P_ = I_KH * P_ * I_KH.transpose() + K * R * K.transpose();
      P_ = 0.5 * (P_ + P_.transpose());
      ++updates_;
    }
  }

  vapf::FireSolution solve_fire_control(const Eigen::Vector3d& muzzle_world, double dt_lead,
                                        const vapf::FireControlConfig& fcfg,
                                        double* out_facing = nullptr) const {
    vapf::FireSolution sol;
    if (!inited_) return sol;

    Mat5 F = Mat5::Identity();
    F(3, 4) = dt_lead;
    Mat5 Q = Mat5::Zero();
    const double q_w = 0.8;
    Q(3, 3) = 0.25 * dt_lead * dt_lead * dt_lead * dt_lead * q_w;
    Q(3, 4) = 0.5 * dt_lead * dt_lead * dt_lead * q_w;
    Q(4, 3) = Q(3, 4);
    Q(4, 4) = dt_lead * dt_lead * q_w;

    Vec5 xf = F * x_;
    xf(3) = vapf::wrap_angle(xf(3));
    Mat5 Pf = F * P_ * F.transpose() + Q;

    const Eigen::Vector3d ref_z(0.0, 0.0, 1.0);
    double best_p = -1.0;
    double best_f = 0.0;
    Eigen::Vector3d best_pt = xf.head<3>();
    for (int sl = 0; sl < 3; ++sl) {
      Eigen::Vector4d h4;
      Mat4x5 H4;
      h_and_H(xf, sl, h4, H4);
      const Eigen::Vector3d pa = h4.head<3>();
      const Eigen::Vector3d na(std::cos(h4(3)), std::sin(h4(3)), 0.0);
      const Eigen::Vector3d d_vec = pa - muzzle_world;
      const double dist = d_vec.norm();
      const Eigen::Vector3d d_hat = d_vec / std::max(1e-9, dist);
      const double facing = (-d_hat).dot(na);
      if (facing <= 0.20) {
        sol.slot_hit_probs[sl] = 0.0;
        continue;
      }
      Eigen::Vector3d e_h = ref_z.cross(d_hat);
      e_h /= std::max(1e-9, e_h.norm());
      const Eigen::Vector3d e_v = d_hat.cross(e_h);
      Eigen::Matrix<double, 2, 3> B;
      B.row(0) = e_h.transpose();
      B.row(1) = e_v.transpose();
      const Eigen::Matrix3d cov3 = H4.topRows<3>() * Pf * H4.topRows<3>().transpose() + Eigen::Matrix3d::Identity() * 1e-6;
      const double b_var = (dist * fcfg.sigma_barrel_rad) * (dist * fcfg.sigma_barrel_rad);
      const Eigen::Matrix2d cov2 = (fcfg.cov_temp * fcfg.cov_temp) * (B * cov3 * B.transpose()) + Eigen::Matrix2d::Identity() * b_var;
      const double sig_h = std::sqrt(std::max(1e-9, cov2(0, 0)));
      const double sig_v = std::sqrt(std::max(1e-9, cov2(1, 1)));
      const double ph = std::erf((fcfg.armor_half_w_m * facing) / (std::sqrt(2.0) * sig_h));
      const double pv = std::erf(fcfg.armor_half_h_m / (std::sqrt(2.0) * sig_v));
      const double p_hit = ph * pv;
      sol.slot_hit_probs[sl] = p_hit;
      if (p_hit > best_p) {
        best_p = p_hit;
        best_f = facing;
        best_pt = pa;
        sol.best_slot = sl;
      }
    }
    sol.aim_point_world = best_pt;
    sol.hit_probability = std::max(0.0, best_p);
    sol.fire_advice = (updates_ >= 12) && (sol.hit_probability >= fcfg.fire_prob_threshold) && (best_f > 0.30);
    if (out_facing) *out_facing = best_f;
    return sol;
  }

  Eigen::Vector3d center_world() const noexcept { return x_.head<3>(); }

 private:
  bool inited_ = false;
  double t_last_ = 0.0;
  int updates_ = 0;
  Vec5 x_ = Vec5::Zero();
  Mat5 P_ = Mat5::Identity();
};

struct AIAimSlot {
  vapf::VAPFTracker tracker;
  Outpost3PlateTracker outpost_tracker;
  SecondOrderPositionMPC mpc_yaw{22.0, 0.92, 0.02, 12.0, 0.35, 720.0, 2.5};
  SecondOrderPositionMPC mpc_pitch{22.0, 0.92, 0.02, 12.0, 0.35, 540.0, 2.0};
  std::mt19937 rng{1337};
  double last_ts = -1.0;
  double last_seen_ts = -10.0;
  bool has_lock = false;
  bool is_outpost_mode = false;

  void reset(uint32_t seed) {
    tracker = vapf::VAPFTracker();
    outpost_tracker.reset();
    mpc_yaw.reset(0.0);
    mpc_pitch.reset(0.0);
    rng.seed(seed);
    last_ts = -1.0;
    last_seen_ts = -10.0;
    has_lock = false;
  }
};

// Signed-Tilt Disambiguated OpenCV SOLVEPNP_IPPE + 1-DOF Physical Yaw Refinement (roll=0, pitch=+-15 deg) -> Zero mirror flips!
inline std::optional<vapf::ArmorObservation> solve_4pt_ippe_disambiguated(
    const std::array<Eigen::Vector2d, 4>& corners_uv,
    const vapf::CameraIntrinsics& cam,
    const Eigen::Vector3d& cam_pos_world,
    const Eigen::Matrix3d& R_world_from_cam_flu,
    const vapf::Szu4PtConfig& cfg,
    bool is_outpost = false) {
  const double hw = 0.5 * cfg.armor_width_m;
  const double hh = 0.5 * cfg.armor_height_m;
  std::vector<cv::Point3f> obj_pts = {
      cv::Point3f(static_cast<float>(-hw), static_cast<float>(-hh), 0.0f),
      cv::Point3f(static_cast<float>( hw), static_cast<float>(-hh), 0.0f),
      cv::Point3f(static_cast<float>( hw), static_cast<float>( hh), 0.0f),
      cv::Point3f(static_cast<float>(-hw), static_cast<float>( hh), 0.0f),
  };
  std::vector<cv::Point2f> img_pts(4);
  for (int i = 0; i < 4; ++i) {
    img_pts[i] = cv::Point2f(static_cast<float>(corners_uv[i].x()), static_cast<float>(corners_uv[i].y()));
  }
  cv::Mat K = (cv::Mat_<double>(3, 3) << cam.fx, 0.0, cam.cx, 0.0, cam.fy, cam.cy, 0.0, 0.0, 1.0);
  cv::Mat dist = cv::Mat::zeros(1, 5, CV_64F);

  std::vector<cv::Mat> rvecs, tvecs;
  if (!cv::solvePnPGeneric(obj_pts, img_pts, K, dist, rvecs, tvecs, false, cv::SOLVEPNP_IPPE) || rvecs.empty()) {
    return std::nullopt;
  }

  const Eigen::Matrix3d M_wo = R_world_from_cam_flu * vapf::R_opt_from_flu().transpose();
  const Eigen::Matrix3d M_ow = M_wo.transpose();
  // Robot armor tilts +15 deg UP (+sin15); Outpost armor tilts -15 deg DOWN (-sin15)!
  const double tilt_rad = (is_outpost ? -15.0 : 15.0) * vapf::kPi / 180.0;
  const double target_nz = std::sin(tilt_rad);
  const double ct = std::cos(tilt_rad);

  bool found = false;
  double best_cost = 1e9;
  Eigen::Vector3d best_t_opt = Eigen::Vector3d::Zero();

  for (size_t s = 0; s < rvecs.size(); ++s) {
    const double tz = tvecs[s].at<double>(2);
    if (tz <= 0.25 || tz > 15.0) continue;
    std::vector<cv::Point2f> proj;
    cv::projectPoints(obj_pts, rvecs[s], tvecs[s], K, dist, proj);
    double sq = 0.0;
    for (int i = 0; i < 4; ++i) {
      const double dx = proj[i].x - img_pts[i].x;
      const double dy = proj[i].y - img_pts[i].y;
      sq += dx * dx + dy * dy;
    }
    const double rms = std::sqrt(sq / 4.0);
    cv::Mat R_cv;
    cv::Rodrigues(rvecs[s], R_cv);
    Eigen::Matrix3d R_opt;
    for (int r = 0; r < 3; ++r)
      for (int c = 0; c < 3; ++c) R_opt(r, c) = R_cv.at<double>(r, c);
    Eigen::Vector3d t_opt(tvecs[s].at<double>(0), tvecs[s].at<double>(1), tz);
    Eigen::Vector3d n_opt = R_opt.col(2);
    if (n_opt.dot(-t_opt) < 0.0) n_opt = -n_opt;
    const Eigen::Vector3d n_w = M_wo * n_opt;
    // SIGNED tilt prior strictly distinguishes the true +-15 deg pose from the planar IPPE mirror!
    const double tilt_pen = std::abs(n_w.z() - target_nz) * 8.0;
    const double cost = rms + tilt_pen;
    if (cost < best_cost) {
      best_cost = cost;
      best_t_opt = t_opt;
      found = true;
    }
  }
  if (!found) return std::nullopt;

  const Eigen::Vector3d p_world = cam_pos_world + M_wo * best_t_opt;
  const Eigen::Vector3d to_cam = cam_pos_world - p_world;
  const double d = std::max(0.25, to_cam.norm());
  const Eigen::Vector3d to_cam_hat = to_cam / d;
  const double ray_back_yaw = std::atan2(to_cam.y(), to_cam.x());

  // 1-DOF Physical Yaw Refinement (exact roll=0, pitch=tilt_rad): eliminates IPPE mirror flips & cuts yaw noise 4x!
  auto eval_yaw_err = [&](double yaw_w) -> double {
    const double cy = std::cos(yaw_w), sy = std::sin(yaw_w);
    const Eigen::Vector3d n_w(cy * ct, sy * ct, target_nz);
    const Eigen::Vector3d u_w(-sy, cy, 0.0);
    const Eigen::Vector3d v_w = u_w.cross(n_w);
    const std::array<Eigen::Vector3d, 4> corners_w = {{
        p_world - hw * u_w - hh * v_w,
        p_world + hw * u_w - hh * v_w,
        p_world + hw * u_w + hh * v_w,
        p_world - hw * u_w + hh * v_w,
    }};
    double sq = 0.0;
    for (int i = 0; i < 4; ++i) {
      const Eigen::Vector3d co = M_ow * (corners_w[i] - cam_pos_world);
      if (co.z() <= 0.1) return 1e9;
      const double du = (cam.fx * (co.x() / co.z()) + cam.cx) - corners_uv[i].x();
      const double dv = (cam.fy * (co.y() / co.z()) + cam.cy) - corners_uv[i].y();
      sq += du * du + dv * dv;
    }
    return sq;
  };

  constexpr int kGrid = 24;
  constexpr double kSpan = 1.32;  // +-75.6 deg around camera ray
  double best_off = 0.0;
  double best_sq = 1e18;
  for (int g = 0; g <= kGrid; ++g) {
    const double off = -kSpan + (2.0 * kSpan) * (static_cast<double>(g) / kGrid);
    const double sq = eval_yaw_err(ray_back_yaw + off);
    if (sq < best_sq) {
      best_sq = sq;
      best_off = off;
    }
  }
  const double step = (2.0 * kSpan) / kGrid;
  double lo = best_off - step;
  double hi = best_off + step;
  constexpr double kPhi = 0.6180339887498949;
  double x1 = hi - kPhi * (hi - lo);
  double x2 = lo + kPhi * (hi - lo);
  double f1 = eval_yaw_err(ray_back_yaw + x1);
  double f2 = eval_yaw_err(ray_back_yaw + x2);
  for (int it = 0; it < 14; ++it) {
    if (f1 < f2) {
      hi = x2; x2 = x1; f2 = f1;
      x1 = hi - kPhi * (hi - lo);
      f1 = eval_yaw_err(ray_back_yaw + x1);
    } else {
      lo = x1; x1 = x2; f1 = f2;
      x2 = lo + kPhi * (hi - lo);
      f2 = eval_yaw_err(ray_back_yaw + x2);
    }
  }
  const double yaw_world = vapf::wrap_angle(ray_back_yaw + 0.5 * (lo + hi));
  const double best_rms = std::sqrt(std::min(f1, f2) / 4.0);
  const Eigen::Vector3d n_world(std::cos(yaw_world) * ct, std::sin(yaw_world) * ct, target_nz);
  const double facing = n_world.dot(to_cam_hat);
  if (facing < cfg.min_facing) return std::nullopt;

  const double d_ratio = d / 3.5;
  const double sig_lat = cfg.sig_lat_at_35m * d_ratio / std::sqrt(std::max(0.35, facing));
  const double sig_dep = cfg.sig_dep_at_35m * (d_ratio * d_ratio) / std::max(0.35, facing);
  const double yaw_std_deg = std::max(cfg.yaw_base_deg_at_35m,
                                      cfg.yaw_slope_deg_at_35m / std::max(0.30, facing)) * d_ratio;
  const double yaw_std_rad = yaw_std_deg * vapf::kPi / 180.0;

  vapf::ArmorObservation obs;
  obs.p_world = p_world;
  obs.yaw_world = yaw_world;
  obs.cov_world = vapf::build_ray_aligned_cov_world(best_t_opt, M_wo, sig_lat, sig_dep);
  obs.yaw_var = yaw_std_rad * yaw_std_rad;
  obs.score = 0.90;
  obs.facing = facing;
  obs.rms16 = best_rms;
  return obs;
}

class AIAimPool250Hz {
 public:
  void reset_slot(int slot_id) {
    slots_[slot_id].reset(static_cast<uint32_t>(1009 + slot_id * 97));
  }

  // plates_flat: N * 6 doubles [px, py, pz, nx, ny, nz] in Godot Y-up world coordinates
  // Returns [valid, cmd_yaw_rad, cmd_pitch_rad, fire_bool, p_hit]
  std::array<double, 5> step(int slot_id, double ts, double cam_yaw, double cam_pitch,
                             const Eigen::Vector3d& cam_pos_godot,
                             const Eigen::Vector3d& v_self_godot,
                             double v0,
                             const double* plates_flat, int num_plates,
                             bool is_outpost = false) {
    auto& slot = slots_[slot_id];
    const bool mode_changed = (slot.has_lock && slot.is_outpost_mode != is_outpost);
    if (mode_changed || slot.last_ts < 0.0 || ts < slot.last_ts - 0.5 || (ts - slot.last_seen_ts) > 0.65) {
      if (num_plates == 0) {
        slot.has_lock = false;
        return {0.0, cam_yaw, cam_pitch, 0.0, 0.0};
      }
      slot.reset(static_cast<uint32_t>(1009 + slot_id * 97));
      slot.is_outpost_mode = is_outpost;
    }

    const double dt_app = (slot.last_ts > 0.0) ? std::clamp(ts - slot.last_ts, 0.002, 0.05) : 0.004;
    slot.last_ts = ts;

    const Eigen::Vector3d cam_flu = godot_to_flu(cam_pos_godot.x(), cam_pos_godot.y(), cam_pos_godot.z());
    // Exact muzzle origin: 45mm directly below coaxial camera (matched to robot_controller.gd:154 & szu_autoaim_bridge.py:546)
    const Eigen::Vector3d muzzle_flu = cam_flu - Eigen::Vector3d(0.0, 0.0, 0.045);
    const Eigen::Vector3d v_self_flu = godot_to_flu(v_self_godot.x(), v_self_godot.y(), v_self_godot.z());
    const Eigen::Matrix3d R_wc = flu_rot_from_godot_yaw_pitch(cam_yaw, cam_pitch);
    const Eigen::Matrix3d M_wo = R_wc * vapf::R_opt_from_flu().transpose();
    const Eigen::Matrix3d M_ow = M_wo.transpose();

    vapf::CameraIntrinsics cam{579.41, 579.41, 320.0, 240.0, {0, 0, 0, 0, 0}};
    vapf::Szu4PtConfig szu_cfg;
    szu_cfg.armor_width_m = 0.135;
    szu_cfg.armor_height_m = 0.055;
    szu_cfg.min_facing = 0.30;

    std::normal_distribution<double> px_noise(0.0, 0.45);  // Calibrated SZU FP16 sub-pixel corner noise (0.45 px)
    std::vector<vapf::ArmorObservation> obs_list;
    obs_list.reserve(static_cast<size_t>(std::max(0, num_plates)));

    constexpr double hw = 0.0675;
    constexpr double hh = 0.0275;
    static const std::array<Eigen::Vector3d, 4> kCornersLocal = {{
        {-hw, -hh, 0.0},  // TL
        { hw, -hh, 0.0},  // TR
        { hw,  hh, 0.0},  // BR
        {-hw,  hh, 0.0},  // BL
    }};

    for (int i = 0; i < num_plates; ++i) {
      const double* p = plates_flat + i * 6;
      const Eigen::Vector3d p_flu = godot_to_flu(p[0], p[1], p[2]);
      Eigen::Vector3d n_flu = godot_to_flu(p[3], p[4], p[5]);
      const double n_len = n_flu.norm();
      if (n_len < 1e-4) continue;
      n_flu /= n_len;

      const Eigen::Vector3d up_flu(0.0, 0.0, 1.0);
      Eigen::Vector3d u_flu = up_flu.cross(n_flu);
      if (u_flu.norm() < 1e-4) continue;
      u_flu.normalize();
      Eigen::Vector3d v_flu = u_flu.cross(n_flu).normalized();

      Eigen::Matrix3d R_wa;
      R_wa.col(0) = u_flu;
      R_wa.col(1) = v_flu;
      R_wa.col(2) = n_flu;

      std::array<Eigen::Vector2d, 4> uv{};
      bool in_frustum = true;
      for (int c = 0; c < 4; ++c) {
        const Eigen::Vector3d cw = p_flu + R_wa * kCornersLocal[c];
        const Eigen::Vector3d co = M_ow * (cw - cam_flu);
        if (co.z() < 0.35 || co.z() > 11.5) {
          in_frustum = false;
          break;
        }
        const double u = cam.fx * (co.x() / co.z()) + cam.cx + px_noise(slot.rng);
        const double v = cam.fy * (co.y() / co.z()) + cam.cy + px_noise(slot.rng);
        if (u < 6.0 || u > 634.0 || v < 6.0 || v > 474.0) {
          in_frustum = false;
          break;
        }
        uv[c] = Eigen::Vector2d(u, v);
      }
      if (!in_frustum) continue;

      auto obs = solve_4pt_ippe_disambiguated(uv, cam, cam_flu, R_wc, szu_cfg, is_outpost);
      if (!obs) continue;

      // Single-target spatial lock gate (prevents hopping between two enemy robots!)
      if (slot.has_lock) {
        const Eigen::Vector3d c_pred = slot.is_outpost_mode
                                           ? slot.outpost_tracker.center_world()
                                           : slot.tracker.predict(0.0).center_world;
        if ((obs->p_world - c_pred).norm() > 1.35) continue;
      }
      obs_list.push_back(*obs);
    }

    // Always sort by descending facing so primary observation obs_list[0] is the most head-on armor plate!
    std::sort(obs_list.begin(), obs_list.end(),
              [](const vapf::ArmorObservation& a, const vapf::ArmorObservation& b) {
                return a.facing > b.facing;
              });

    if (!obs_list.empty()) {
      slot.last_seen_ts = ts;
      slot.has_lock = true;
    } else if (!slot.has_lock || (ts - slot.last_seen_ts) > 0.25) {
      slot.has_lock = false;
      return {0.0, cam_yaw, cam_pitch, 0.0, 0.0};
    }

    constexpr double kLatency = 0.004;
    constexpr double kRad2Deg = 180.0 / vapf::kPi;
    double tof = 0.14;
    vapf::FireControlConfig fcfg;
    fcfg.fire_prob_threshold = 0.45;
    vapf::FireSolution fire_sol;
    double best_facing = 0.6;
    std::array<double, SecondOrderPositionMPC::H> ref_yaw_deg{};
    std::array<double, SecondOrderPositionMPC::H> ref_pitch_deg{};
    double aim_yaw_0 = cam_yaw;
    double aim_pitch_0 = cam_pitch;

    if (slot.is_outpost_mode) {
      slot.outpost_tracker.step(ts, obs_list);
      if (!slot.outpost_tracker.initialized()) {
        return {0.0, cam_yaw, cam_pitch, 0.0, 0.0};
      }
      for (int it = 0; it < 2; ++it) {
        fire_sol = slot.outpost_tracker.solve_fire_control(muzzle_flu, tof + kLatency, fcfg, &best_facing);
        double next_tof = tof;
        solve_rk2_ballistic_angles(muzzle_flu, fire_sol.aim_point_world, v_self_flu, v0, &next_tof);
        tof = 0.5 * tof + 0.5 * next_tof;
      }
      std::tie(aim_yaw_0, aim_pitch_0) = solve_rk2_ballistic_angles(muzzle_flu, fire_sol.aim_point_world, v_self_flu, v0);
      for (int k = 0; k < SecondOrderPositionMPC::H; ++k) {
        const double lead_s = tof + kLatency + k * 0.02;
        const auto fk = slot.outpost_tracker.solve_fire_control(muzzle_flu, lead_s, fcfg);
        const auto [y_rad, p_rad] = solve_rk2_ballistic_angles(muzzle_flu, fk.aim_point_world, v_self_flu, v0);
        ref_yaw_deg[k] = y_rad * kRad2Deg;
        ref_pitch_deg[k] = p_rad * kRad2Deg;
      }
    } else {
      slot.tracker.step(ts, obs_list);
      if (!slot.tracker.initialized()) {
        return {0.0, cam_yaw, cam_pitch, 0.0, 0.0};
      }
      vapf::PredictionOutput pred0;
      for (int it = 0; it < 2; ++it) {
        pred0 = slot.tracker.predict(tof + kLatency);
        fire_sol = vapf::VAPFTracker::solve_fire_control(muzzle_flu, pred0, fcfg);
        double next_tof = tof;
        solve_rk2_ballistic_angles(muzzle_flu, fire_sol.aim_point_world, v_self_flu, v0, &next_tof);
        tof = 0.5 * tof + 0.5 * next_tof;
      }
      const Eigen::Vector3d d_hat = (fire_sol.aim_point_world - muzzle_flu).normalized();
      const double ay = pred0.armor_yaw[fire_sol.best_slot];
      best_facing = std::max(0.15, (-d_hat).dot(Eigen::Vector3d(std::cos(ay), std::sin(ay), 0.0)));
      std::tie(aim_yaw_0, aim_pitch_0) = solve_rk2_ballistic_angles(muzzle_flu, fire_sol.aim_point_world, v_self_flu, v0);
      for (int k = 0; k < SecondOrderPositionMPC::H; ++k) {
        const double lead_s = tof + kLatency + k * 0.02;
        const auto pk = slot.tracker.predict(lead_s);
        // Evaluate best front-facing plate at EACH horizon step k (never chase a spinning plate around the back!)
        const auto fk = vapf::VAPFTracker::solve_fire_control(muzzle_flu, pk, fcfg);
        const auto [y_rad, p_rad] = solve_rk2_ballistic_angles(muzzle_flu, fk.aim_point_world, v_self_flu, v0);
        ref_yaw_deg[k] = y_rad * kRad2Deg;
        ref_pitch_deg[k] = p_rad * kRad2Deg;
      }
    }

    const double cmd_yaw_deg = slot.mpc_yaw.update_trajectory(ref_yaw_deg, cam_yaw * kRad2Deg, dt_app);
    const double cmd_pitch_deg = slot.mpc_pitch.update_trajectory(ref_pitch_deg, cam_pitch * kRad2Deg, dt_app);
    const double cmd_yaw = vapf::wrap_angle(cmd_yaw_deg / kRad2Deg);
    const double cmd_pitch = std::clamp(cmd_pitch_deg / kRad2Deg, -0.49, 0.62);

    // Exact on-plate angular firing gate: only pull trigger when barrel points inside the physical armor envelope!
    const double aim_dist = std::max(0.5, (fire_sol.aim_point_world - muzzle_flu).norm());
    const double tol_yaw = std::clamp(std::atan2(0.062 * best_facing, aim_dist) + 0.003, 0.009, 0.028);
    const double tol_pitch = std::clamp(std::atan2(0.056, aim_dist) + 0.003, 0.010, 0.028);
    const bool on_plate = (std::abs(vapf::wrap_angle(cam_yaw - aim_yaw_0)) <= tol_yaw) &&
                          (std::abs(cam_pitch - aim_pitch_0) <= tol_pitch);
    const bool want_fire = fire_sol.fire_advice && on_plate;

    return {
        1.0,
        cmd_yaw,
        cmd_pitch,
        want_fire ? 1.0 : 0.0,
        fire_sol.hit_probability,
    };
  }

 private:
  std::unordered_map<int, AIAimSlot> slots_;
};

// ============================================================================
// 5. Godot 4.3 GDExtension C-API Binding (`RmucNative` inheriting `RefCounted`)
// ============================================================================
struct RmucNativeObj {
  FastCamPBO fast_cam;
  AIAimPool250Hz ai_pool;
};

struct GDAPI {
  GDExtensionInterfaceGetProcAddress get_proc = nullptr;
  GDExtensionClassLibraryPtr library = nullptr;

  GDExtensionInterfaceStringNameNewWithUtf8Chars sn_new = nullptr;
  GDExtensionInterfaceVariantGetPtrDestructor var_get_dtor = nullptr;
  GDExtensionInterfaceVariantGetPtrConstructor var_get_ctor = nullptr;
  GDExtensionVariantFromTypeConstructorFunc from_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX]{};
  GDExtensionTypeFromVariantConstructorFunc to_type[GDEXTENSION_VARIANT_TYPE_VARIANT_MAX]{};
  GDExtensionInterfaceVariantCall var_call = nullptr;
  GDExtensionInterfaceVariantSetIndexed var_set_idx = nullptr;
  GDExtensionInterfaceVariantNewNil var_new_nil = nullptr;
  GDExtensionInterfaceVariantDestroy var_destroy = nullptr;
  GDExtensionInterfacePackedFloat64ArrayOperatorIndexConst pfa_idx_const = nullptr;
  GDExtensionInterfaceClassdbConstructObject construct_obj = nullptr;
  GDExtensionInterfaceObjectSetInstance obj_set_inst = nullptr;
  GDExtensionInterfaceClassdbRegisterExtensionClass3 reg_class3 = nullptr;
  GDExtensionInterfaceClassdbRegisterExtensionClassMethod reg_method = nullptr;
  GDExtensionInterfaceClassdbUnregisterExtensionClass unreg_class = nullptr;

  GDExtensionPtrDestructor sn_dtor = nullptr;
  GDExtensionPtrConstructor pfa_ctor = nullptr;
  GDExtensionPtrDestructor pfa_dtor = nullptr;
} g_api;

struct SN {
  alignas(8) uint8_t data[16]{};
  explicit SN(const char* s) { g_api.sn_new(data, s); }
  ~SN() { if (g_api.sn_dtor) g_api.sn_dtor(data); }
  GDExtensionStringNamePtr ptr() { return data; }
};

inline int64_t arg_int(GDExtensionConstVariantPtr v) {
  int64_t out = 0;
  g_api.to_type[GDEXTENSION_VARIANT_TYPE_INT](&out, const_cast<GDExtensionVariantPtr>(v));
  return out;
}

inline double arg_float(GDExtensionConstVariantPtr v) {
  double out = 0.0;
  g_api.to_type[GDEXTENSION_VARIANT_TYPE_FLOAT](&out, const_cast<GDExtensionVariantPtr>(v));
  return out;
}

inline bool arg_bool(GDExtensionConstVariantPtr v) {
  GDExtensionBool out = 0;
  g_api.to_type[GDEXTENSION_VARIANT_TYPE_BOOL](&out, const_cast<GDExtensionVariantPtr>(v));
  return out != 0;
}

inline void ret_int(GDExtensionVariantPtr r, int64_t val) {
  g_api.from_type[GDEXTENSION_VARIANT_TYPE_INT](r, &val);
}

inline void ret_pfa5(GDExtensionVariantPtr r, const std::array<double, 5>& vals) {
  alignas(8) uint8_t pfa_raw[32]{};
  g_api.pfa_ctor(pfa_raw, nullptr);
  g_api.from_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY](r, pfa_raw);
  g_api.pfa_dtor(pfa_raw);

  // Resize to 5 via variant_call("resize", [5])
  alignas(8) uint8_t v_len[32]{};
  int64_t n = 5;
  g_api.from_type[GDEXTENSION_VARIANT_TYPE_INT](v_len, &n);
  GDExtensionConstVariantPtr r_args[1] = {v_len};
  alignas(8) uint8_t v_dummy[32]{};
  GDExtensionCallError cerr{};
  SN sn_resize("resize");
  g_api.var_call(r, sn_resize.ptr(), r_args, 1, v_dummy, &cerr);
  g_api.var_destroy(v_dummy);
  g_api.var_destroy(v_len);

  for (int i = 0; i < 5; ++i) {
    alignas(8) uint8_t v_val[32]{};
    double d = vals[static_cast<size_t>(i)];
    g_api.from_type[GDEXTENSION_VARIANT_TYPE_FLOAT](v_val, &d);
    GDExtensionBool valid = 0, oob = 0;
    g_api.var_set_idx(r, i, v_val, &valid, &oob);
    g_api.var_destroy(v_val);
  }
}

// Read PackedFloat64Array into vector<double> safely via official C API
inline std::vector<double> read_pfa(GDExtensionConstVariantPtr v_pfa) {
  std::vector<double> out;
  alignas(8) uint8_t v_sz[32]{};
  GDExtensionCallError cerr{};
  SN sn_size("size");
  g_api.var_call(const_cast<GDExtensionVariantPtr>(v_pfa), sn_size.ptr(), nullptr, 0, v_sz, &cerr);
  const int64_t n = arg_int(v_sz);
  g_api.var_destroy(v_sz);
  if (n <= 0) return out;

  alignas(8) uint8_t pfa_raw[32]{};
  g_api.to_type[GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY](pfa_raw, const_cast<GDExtensionVariantPtr>(v_pfa));
  const double* ptr = g_api.pfa_idx_const(pfa_raw, 0);
  if (ptr) {
    out.assign(ptr, ptr + n);
  }
  g_api.pfa_dtor(pfa_raw);
  return out;
}

// --- Method callbacks ---

// capture_cam_async(gl_tex_id: int, w: int, h: int, meta12: PackedFloat64Array) -> int
void m_capture_cam_async(void*, GDExtensionClassInstancePtr inst,
                         const GDExtensionConstVariantPtr* args, GDExtensionInt argc,
                         GDExtensionVariantPtr r_ret, GDExtensionCallError* r_err) {
  if (r_err) r_err->error = GDEXTENSION_CALL_OK;
  auto* obj = static_cast<RmucNativeObj*>(inst);
  if (argc < 4) { ret_int(r_ret, -1); return; }
  const uint32_t tex = static_cast<uint32_t>(arg_int(args[0]));
  const uint32_t w = static_cast<uint32_t>(arg_int(args[1]));
  const uint32_t h = static_cast<uint32_t>(arg_int(args[2]));
  const auto m = read_pfa(args[3]);
  if (m.size() < 12) { ret_int(r_ret, -1); return; }
  ExposureMeta meta;
  meta.ts = m[0];
  meta.yaw = static_cast<float>(m[1]);
  meta.pitch = static_cast<float>(m[2]);
  meta.cam_x = static_cast<float>(m[3]);
  meta.cam_y = static_cast<float>(m[4]);
  meta.cam_z = static_cast<float>(m[5]);
  meta.vx = static_cast<float>(m[6]);
  meta.vy = static_cast<float>(m[7]);
  meta.vz = static_cast<float>(m[8]);
  meta.fx = static_cast<float>(m[9]);
  meta.fy = static_cast<float>(m[10]);
  meta.v0 = static_cast<float>(m[11]);
  meta.target_priority = (m.size() >= 13) ? static_cast<uint32_t>(std::max(0.0, m[12])) : 0u;
  ret_int(r_ret, obj->fast_cam.capture_async(tex, w, h, meta));
}

// set_cam_active(active: bool) -> int
void m_set_cam_active(void*, GDExtensionClassInstancePtr inst,
                      const GDExtensionConstVariantPtr* args, GDExtensionInt argc,
                      GDExtensionVariantPtr r_ret, GDExtensionCallError* r_err) {
  if (r_err) r_err->error = GDEXTENSION_CALL_OK;
  auto* obj = static_cast<RmucNativeObj*>(inst);
  obj->fast_cam.set_active(argc >= 1 && arg_bool(args[0]));
  ret_int(r_ret, 1);
}

// read_aim_response() -> PackedFloat64Array([resp_seq, valid, yaw, pitch, fire])
void m_read_aim_response(void*, GDExtensionClassInstancePtr inst,
                         const GDExtensionConstVariantPtr*, GDExtensionInt,
                         GDExtensionVariantPtr r_ret, GDExtensionCallError* r_err) {
  if (r_err) r_err->error = GDEXTENSION_CALL_OK;
  auto* obj = static_cast<RmucNativeObj*>(inst);
  ret_pfa5(r_ret, obj->fast_cam.read_response());
}

// step_ai_aim(slot_id: int, state10: PackedFloat64Array, plates_flat: PackedFloat64Array) -> PackedFloat64Array
// state10 = [ts, cam_yaw, cam_pitch, cam_x, cam_y, cam_z, vx, vy, vz, v0]
void m_step_ai_aim(void*, GDExtensionClassInstancePtr inst,
                   const GDExtensionConstVariantPtr* args, GDExtensionInt argc,
                   GDExtensionVariantPtr r_ret, GDExtensionCallError* r_err) {
  if (r_err) r_err->error = GDEXTENSION_CALL_OK;
  auto* obj = static_cast<RmucNativeObj*>(inst);
  if (argc < 3) { ret_pfa5(r_ret, {0, 0, 0, 0, 0}); return; }
  const int slot_id = static_cast<int>(arg_int(args[0]));
  const auto st = read_pfa(args[1]);
  const auto pl = read_pfa(args[2]);
  if (st.size() < 10) { ret_pfa5(r_ret, {0, 0, 0, 0, 0}); return; }
  const int n_plates = static_cast<int>(pl.size() / 6);
  const bool is_outpost = (st.size() >= 11 && st[10] > 0.5);
  const auto res = obj->ai_pool.step(
      slot_id, st[0], st[1], st[2],
      Eigen::Vector3d(st[3], st[4], st[5]),
      Eigen::Vector3d(st[6], st[7], st[8]),
      st[9], pl.empty() ? nullptr : pl.data(), n_plates, is_outpost);
  ret_pfa5(r_ret, res);
}

// reset_ai_slot(slot_id: int) -> int
void m_reset_ai_slot(void*, GDExtensionClassInstancePtr inst,
                     const GDExtensionConstVariantPtr* args, GDExtensionInt argc,
                     GDExtensionVariantPtr r_ret, GDExtensionCallError* r_err) {
  if (r_err) r_err->error = GDEXTENSION_CALL_OK;
  auto* obj = static_cast<RmucNativeObj*>(inst);
  if (argc >= 1) obj->ai_pool.reset_slot(static_cast<int>(arg_int(args[0])));
  ret_int(r_ret, 1);
}

// --- Class lifecycle ---
GDExtensionObjectPtr create_rmuc_native(void*) {
  SN sn_parent("RefCounted");
  SN sn_cls("RmucNative");
  GDExtensionObjectPtr gd_obj = g_api.construct_obj(sn_parent.ptr());
  auto* native = new RmucNativeObj();
  g_api.obj_set_inst(gd_obj, sn_cls.ptr(), native);
  return gd_obj;
}

void free_rmuc_native(void*, GDExtensionClassInstancePtr inst) {
  delete static_cast<RmucNativeObj*>(inst);
}

void register_method(GDExtensionStringNamePtr cls_sn, const char* name,
                     GDExtensionClassMethodCall fn,
                     GDExtensionVariantType ret_type,
                     const std::vector<GDExtensionVariantType>& arg_types) {
  SN sn_name(name);
  SN sn_empty("");
  GDExtensionPropertyInfo ret_info{};
  ret_info.type = ret_type;
  ret_info.name = sn_empty.ptr();
  ret_info.class_name = sn_empty.ptr();
  ret_info.hint = 0;
  ret_info.hint_string = sn_empty.ptr();
  ret_info.usage = 0;

  std::vector<GDExtensionPropertyInfo> ainfo(arg_types.size());
  std::vector<GDExtensionClassMethodArgumentMetadata> ameta(arg_types.size(), GDEXTENSION_METHOD_ARGUMENT_METADATA_NONE);
  for (size_t i = 0; i < arg_types.size(); ++i) {
    ainfo[i].type = arg_types[i];
    ainfo[i].name = sn_empty.ptr();
    ainfo[i].class_name = sn_empty.ptr();
    ainfo[i].hint = 0;
    ainfo[i].hint_string = sn_empty.ptr();
    ainfo[i].usage = 0;
  }

  GDExtensionClassMethodInfo mi{};
  mi.name = sn_name.ptr();
  mi.method_userdata = nullptr;
  mi.call_func = fn;
  mi.ptrcall_func = nullptr;
  mi.method_flags = GDEXTENSION_METHOD_FLAGS_DEFAULT;
  mi.has_return_value = 1;
  mi.return_value_info = &ret_info;
  mi.return_value_metadata = GDEXTENSION_METHOD_ARGUMENT_METADATA_NONE;
  mi.argument_count = static_cast<uint32_t>(arg_types.size());
  mi.arguments_info = ainfo.empty() ? nullptr : ainfo.data();
  mi.arguments_metadata = ameta.empty() ? nullptr : ameta.data();
  mi.default_argument_count = 0;
  mi.default_arguments = nullptr;

  g_api.reg_method(g_api.library, cls_sn, &mi);
}

void initialize_level(void*, GDExtensionInitializationLevel level) {
  if (level != GDEXTENSION_INITIALIZATION_SCENE) return;

  SN sn_cls("RmucNative");
  SN sn_parent("RefCounted");

  GDExtensionClassCreationInfo3 info{};
  info.is_virtual = 0;
  info.is_abstract = 0;
  info.is_exposed = 1;
  info.is_runtime = 0;
  info.create_instance_func = create_rmuc_native;
  info.free_instance_func = free_rmuc_native;
  g_api.reg_class3(g_api.library, sn_cls.ptr(), sn_parent.ptr(), &info);

  register_method(sn_cls.ptr(), "capture_cam_async", m_capture_cam_async,
                  GDEXTENSION_VARIANT_TYPE_INT,
                  {GDEXTENSION_VARIANT_TYPE_INT, GDEXTENSION_VARIANT_TYPE_INT,
                   GDEXTENSION_VARIANT_TYPE_INT, GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY});
  register_method(sn_cls.ptr(), "set_cam_active", m_set_cam_active,
                  GDEXTENSION_VARIANT_TYPE_INT, {GDEXTENSION_VARIANT_TYPE_BOOL});
  register_method(sn_cls.ptr(), "read_aim_response", m_read_aim_response,
                  GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY, {});
  register_method(sn_cls.ptr(), "step_ai_aim", m_step_ai_aim,
                  GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY,
                  {GDEXTENSION_VARIANT_TYPE_INT, GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY,
                   GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY});
  register_method(sn_cls.ptr(), "reset_ai_slot", m_reset_ai_slot,
                  GDEXTENSION_VARIANT_TYPE_INT, {GDEXTENSION_VARIANT_TYPE_INT});
}

void deinitialize_level(void*, GDExtensionInitializationLevel level) {
  if (level != GDEXTENSION_INITIALIZATION_SCENE) return;
  SN sn_cls("RmucNative");
  g_api.unreg_class(g_api.library, sn_cls.ptr());
}

}  // namespace

extern "C" __attribute__((visibility("default"))) GDExtensionBool rmuc_native_init(
    GDExtensionInterfaceGetProcAddress p_get_proc_address,
    GDExtensionClassLibraryPtr p_library,
    GDExtensionInitialization* r_initialization) {
  g_api.get_proc = p_get_proc_address;
  g_api.library = p_library;

  auto gp = [&](const char* name) { return p_get_proc_address(name); };
  g_api.sn_new = reinterpret_cast<GDExtensionInterfaceStringNameNewWithUtf8Chars>(gp("string_name_new_with_utf8_chars"));
  g_api.var_get_dtor = reinterpret_cast<GDExtensionInterfaceVariantGetPtrDestructor>(gp("variant_get_ptr_destructor"));
  g_api.var_get_ctor = reinterpret_cast<GDExtensionInterfaceVariantGetPtrConstructor>(gp("variant_get_ptr_constructor"));
  auto get_from = reinterpret_cast<GDExtensionInterfaceGetVariantFromTypeConstructor>(gp("get_variant_from_type_constructor"));
  auto get_to = reinterpret_cast<GDExtensionInterfaceGetVariantToTypeConstructor>(gp("get_variant_to_type_constructor"));
  for (int t = 1; t < GDEXTENSION_VARIANT_TYPE_VARIANT_MAX; ++t) {
    g_api.from_type[t] = get_from(static_cast<GDExtensionVariantType>(t));
    g_api.to_type[t] = get_to(static_cast<GDExtensionVariantType>(t));
  }
  g_api.var_call = reinterpret_cast<GDExtensionInterfaceVariantCall>(gp("variant_call"));
  g_api.var_set_idx = reinterpret_cast<GDExtensionInterfaceVariantSetIndexed>(gp("variant_set_indexed"));
  g_api.var_new_nil = reinterpret_cast<GDExtensionInterfaceVariantNewNil>(gp("variant_new_nil"));
  g_api.var_destroy = reinterpret_cast<GDExtensionInterfaceVariantDestroy>(gp("variant_destroy"));
  g_api.pfa_idx_const = reinterpret_cast<GDExtensionInterfacePackedFloat64ArrayOperatorIndexConst>(gp("packed_float64_array_operator_index_const"));
  g_api.construct_obj = reinterpret_cast<GDExtensionInterfaceClassdbConstructObject>(gp("classdb_construct_object"));
  g_api.obj_set_inst = reinterpret_cast<GDExtensionInterfaceObjectSetInstance>(gp("object_set_instance"));
  g_api.reg_class3 = reinterpret_cast<GDExtensionInterfaceClassdbRegisterExtensionClass3>(gp("classdb_register_extension_class3"));
  g_api.reg_method = reinterpret_cast<GDExtensionInterfaceClassdbRegisterExtensionClassMethod>(gp("classdb_register_extension_class_method"));
  g_api.unreg_class = reinterpret_cast<GDExtensionInterfaceClassdbUnregisterExtensionClass>(gp("classdb_unregister_extension_class"));

  g_api.sn_dtor = g_api.var_get_dtor(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
  g_api.pfa_ctor = g_api.var_get_ctor(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY, 0);
  g_api.pfa_dtor = g_api.var_get_dtor(GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT64_ARRAY);

  r_initialization->initialize = initialize_level;
  r_initialization->deinitialize = deinitialize_level;
  r_initialization->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
  return 1;
}
