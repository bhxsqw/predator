<p align="center">
  <img src="docs/predator-badge.png" alt="Predator Emblem" width="200" />
</p>

<h1 align="center">猎杀 (Predator)</h1>

<p align="center">
  <b>3D Multi-Agent Autonomous Tactical Combat &amp; Squad Coordination Arena</b><br/>
  面向多异构地面机器人 3v3 对抗的 3D 战术博弈、协同决策与实时仿真平台
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Engine-Godot%204.3%20%2B%20C%2B%2B%20OpenMP-dc2626?style=flat-square" alt="Engine" />
  <img src="https://img.shields.io/badge/Inference-ONNX%20%3C1ms-b91c1c?style=flat-square" alt="ONNX" />
  <img src="https://img.shields.io/badge/License-MIT-1f2937?style=flat-square" alt="License" />
</p>

---

## 核心特性 / Highlights

- **异构小队 3v3 协同博弈**：支持三类物理构型差异明显的地面单元协同作战（高速跳跃轮腿单元、低矮穿隧单元、多姿态火力哨戒单元），具备高低差地形、隧道通行约束、掩体交叉火力、领地争夺与残血拉扯回补机制。
- **超轻量空间时序决策网络（`337K` 参数 / `1.4 MB` ONNX / CPU `<1 ms`）**：
  - `24 × 28 × 15` 1m 全分辨率空间栅格感知 + `80D` 战局状态编码；
  - Dilated ResNet 2D CNN + 每车独立 `64D GRU` 时序记忆（在线感知交火节奏与对手压迫强度）；
  - 两阶段空间指针落点输出（粗扇区 → `1m` 精细网格）+ 串行小队意图协同（无非法全局视野共享）。
- **多风格对抗联赛（内置 3 套即开即用 ONNX 策略）**：
  - `brawler_v12_1`：大展开高机动压制风格（`7.57m` 队形展开，高交叉火力与高强度枪法抗压）；
  - `anchor_v12_1`：高换血效率稳健控场风格（高 `K/D` 与稳定经济循环）；
  - `raider_v12_1`：高侵略堡垒奇袭与破阵风格（强力反制稳健控场阵型）。
- **高速 C++ OpenMP 仿真内核 + Godot 4.3 3D 可视化实测闭环**：
  - `core/` 提供百万级步/秒的 C++ OpenMP 向量化战局引擎与多维反刷分行为审计工具；
  - `sim/` 提供基于 Godot 4.3 的 3D 第一人称操控与自由上帝视角观战环境，支持实时加载 ONNX 策略进行 3v3 演练或人机对抗。

---

## 目录结构 / Repository Layout

```text
predator/
├── sim/                                      # Godot 4.3 3D 实时战术仿真与观战客户端
│   ├── project.godot                         # Godot 4.3 工程入口
│   ├── scenes/                               # 3D 赛场与 UI 场景
│   ├── scripts/                              # 物理控制、导航、战局规则与自动瞄准仿真
│   ├── bridges/                              # 本地 ONNX 实时推理 TCP 桥接服务
│   ├── assets/ & data/                       # 3D 模型与场地图谱数据
│   └── tests/                                # 自动化防卡死、联通与实况测试场景
└── core/                                     # 高速 C++ 向量化引擎、决策网络与多维评估框架
    ├── native_v10/                           # C++ OpenMP 高速战局内核与一键编译脚本
    ├── src/                                  # 空间时序网络架构、联赛对抗与导出模块
    ├── scripts/                              # 联赛训练、6 维行为审计与 ONNX 导出脚本
    ├── configs/                              # 场地图与战局参数配置
    └── pretrained/v12_1_spatial_league/      # 3 套开箱即用的轻量化 ONNX 策略权重
```

---

## 快速上手 / Quick Start

### 1. 环境准备

```bash
git clone https://github.com/biqibao112212-bot/predator.git
cd predator

# 安装推理与训练依赖（Python 3.10+）
python3 -m venv core/.venv
source core/.venv/bin/activate
pip install torch numpy onnx onnxruntime pyyaml
```

### 2. 编译 C++ 高速战局引擎

```bash
bash core/native_v10/build.sh
```

### 3. 启动 3D 实时观战与人机对抗

```bash
# 首次运行将自动下载 Godot 4.3 Linux 运行时（或直接用本机 Godot 4.3 打开 sim/project.godot）
bash sim/scripts/run.sh
```

- 进场默认支持第一人称接管，按 `F3` 可切换自由上帝视角观战，按 `Tab` 查看实时战局与策略风格。
- 每局开局桥接服务会从 `core/pretrained/v12_1_spatial_league/` 中随机抽取两套不同流派分别部署给红蓝双方进行非镜像对抗。

### 4. 运行 6 维行为审计与策略对抗评估

```bash
cd core
.venv/bin/python scripts/audit_behavior_v10.py \
  --ckpts "brawler=checkpoints/...,anchor=checkpoints/..." \
  --episodes 24 --device cuda --aim-adapt-test
```

---

## 开源协议 / License

本项目采用 [MIT License](LICENSE) 开源。
