<p align="center">
  <img src="docs/predator-s21.png" alt="Predator S21 #1" width="155" />
  &nbsp;&nbsp;
  <img src="docs/predator-s27.png" alt="Predator S27 #1" width="165" />
  &nbsp;&nbsp;
  <img src="docs/predator-s23.png" alt="Predator S23 #1" width="155" />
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
- **超轻量 `PredatorMoE-6` 局内动态变阵网络（`1.7 MB` ONNX / CPU `<1 ms`）**：
  - `24 × 28 × 15` 1m 全分辨率空间栅格感知 + `108D` 战局状态编码（含雷达双倍易伤、飞镖发射窗口与命中预警、5.7.4 解析波、己方半场视觉雷达、姿态冷却与近敌态势感知）；
  - Dilated ResNet 2D CNN + 每车独立 `64D GRU` 时序记忆 + **`K=6` 独立专家门控路由（`PredatorMoE-6` + `per_expert_bias` + 专家 JSD 多样性正则）**，在局内无需人工状态机，自主根据对手压迫强度、残局逆风/顺风与战局阶段动态切换阵型（6×6 专家扇区动作 JSD = `0.479`，逆风局 `E0`/`E4` 权重可瞬时跃升 `15×–32×`）；
  - 两阶段空间指针落点输出（粗扇区 → `1m` 精细网格）+ **合法站位驱动 6 姿态控制器**（基于自身/目标坐标、区域属性、`0x020B` 队友距离、光学/雷达/解析波敌方站位预判切换 `mobile / attack / defense / enh_mobile / enh_attack / enh_defense`）+ 串行小队意图协同（无非法全局视野共享）。
- **六流派正交对抗联赛 & 逆风专精 MoE-6（内置 `v14.3` + `v14.0` + `v13.0` + `v12.1` 即开即用 ONNX 策略）**：
  - `predator_grandmaster_v14_3`：`v14.3` 逆风专精 `PredatorMoE-6` 宗师旗舰（正常局路由器锚定 + 逆风 `E0+E4` 专精路由最高 `80.1%` 激活，行为审计 `TOTAL 77.6`、Sampled `62.5%` / Greedy `81.2%` 胜率、`DmgTr=1.01`、`AdvCnv=92.6%`）；
  - 五大高异质性常驻风格模型：`style_bastion_v14`（高控场铁桶）、`style_omega_v14`（大展开侧翼穿插）、`style_nemesis_v14`（Round-2 反 MoE 交叉火力克星）、`style_brawler_v14`（高压近战搏杀）、`style_crossfire_v14`（多线交叉火力）。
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
    └── pretrained/
        ├── v14_3_predator_league/          # v14.3 逆风专精 PredatorMoE-6 + 合法站位 6 姿态
        ├── v14_predator_league/            # v14.0 PredatorMoE-6 六专家宗师联赛
        ├── v13_0_predator_league/            # v13.0 PredatorMoE 四专家旗舰联赛
        └── v12_1_spatial_league/             # v12.1 经典三流派联赛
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

- 大厅可以选「第一人称操作」或「自由观战」。操作手可选红蓝方和 3 号轮腿步兵、4 号隧道步兵、7 号隧道哨兵。步兵在己方基地按 `B` 买弹，按住鼠标右键自瞄，左键射击。
- 操作页顶部显示基地和前哨站血量、占点积分、金币、倒计时和双方车辆状态。准星外环显示热量，右侧显示弹速和允许发弹量。按 `H` 展开小地图和按键说明，按 `V` 切换跟随视角。
- 本地练习中按 `F3` 切换观战和控车，控车时按 `Tab` 切换己方车辆。观战时用 `WASD` 移动、`E / C` 升降。按 `F2` 可返回大厅，按 `F5` 重新开局。
- 每局开局桥接服务会从 `core/pretrained/v14_3_predator_league/` 中随机抽取两套不同流派分别部署给红蓝双方进行非镜像对抗。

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
