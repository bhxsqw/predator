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

Windows 下双击仓库根目录的 `start.bat`。在大厅按 `V` 平滑切换场地的立体和俯视视角，按 `F2` 打开设置，按 `F12` 查看操作指南。

选中角色卡后，点击角色名下方的「串联腿」「低姿四轮」或「常规四轮」切换底盘。每队每个机号独立设置，保留原有编号、兵种和武器。例如，红方 3 号和 4 号可以同时用串联腿，蓝方 4 号仍用低姿四轮。

- **本地练习 → 人机模式**。默认 3 对 3，可选 3 号步兵、4 号步兵和 7 号哨兵。左右键轮换角色，数字键直接选角。拖动大模型可以旋转查看，双击复位。
- **本地练习 → 开房间**。还可选择 1 号英雄。换角色后，原位置由人机接替。在「阵容设置」中点击机体切换人机与空位，点击卡片下方的底盘名称可给该机位换底盘。选择「裁判视角」或「自由观战」可以观看两队人机对战。
- **局域网对战**。房主创建房间后，点击顶部地址复制 IP。其他玩家在同一局域网输入地址加入，双方使用相同版本，默认 UDP 端口为 `19826`。玩家可更换自己机位的底盘。房主可在「阵容设置」调整两队各机位的底盘、开放英雄位、设置空位补人机、飞镖和雷达，也可切换要分享的地址。房主开始比赛，也可以在对局设置中返回房间重新选角。

对局中按住 `F12` 查看帮助。操作页沿用 2026 学生端的面板与快捷键，场地和车辆参数沿用本项目的 2027 规则。

| 按键 | 第一人称操作 |
| --- | --- |
| WASD、鼠标 | 移动、转动云台。左键开火，按住右键自瞄 |
| Space | 串联腿底盘正向跳跃。车头和云台夹角在 20° 以内时，按一次跳一次。贴着台阶按住 W，偏离正对方向不超过 20° 时可借力起跳。低姿先压车头，站高先收腿蓄力。离地后靠惯性前进，触地后短暂压缩回弹，逐渐恢复驱动力并回到低姿 |
| W + Space | 沿边路双箭头靠近隧道横梁，车头对准通道，按住 W 再点一下空格。车会根据梁高加大蹬地力度，保持收腿到最高点。外侧通道的轮底离地约 34 厘米，普通跳约 24 厘米 |
| R | 串联腿底盘切换站高和低姿。站高后按住 W 顶住 20 厘米台阶，车头和前进方向均可偏离台阶正对方向最多 30°。机体前倾到触发角后自动收腿上阶，完成后回到低姿 |
| X | 仅限串联腿底盘。底盘跟随云台，快速转身时可能切到 180° 反向。按 X 让无尾灯的一端转向准星，已经正向时不改变方向。只有车头回正且没有倒车时才能跳跃或上阶 |
| P → 轮腿机械音效 | 控车时播放电机、轮胎触地和连杆限位声，落地越重声音越响。默认开启，可单独关闭 |
| Q、E | Q 切到打符，左键每次按下只发一弹，右键跟踪己方亮靶。E 切回打车，按住左键连发。内置自瞄按准心距离统一选择敌车、前哨站和基地，掩体和无敌只影响命中结算。默认打车 |
| Shift | 按住开小陀螺，松开停转。轮腿车在地面原地旋转，停转后保留底盘恢复时间 |
| O | 步兵在己方补给点或基地打开 17 mm 补弹面板。点选数量后点「确定」并再次确认。哨兵在补给区自动领取免费弹量 |
| I | 1 号英雄在己方补给区或基地兑换 42 mm 弹丸 |
| H | 脱战 6 秒且有可兑换项目时打开远程兑换。Ctrl+1 回血，Ctrl+2 兑换 100 发 17 mm 弹丸。Y 确认，N 取消 |
| F | 在任意位置长按 1 秒开启己方能量机关，20 秒内完成 5 组。小符单靶，大符双靶，每组 2.5 秒内打中首靶，大符可在随后 1 秒内补打另一靶 |
| F1、Y | 阵亡后按 F1 花金币立即复活，或等倒计时结束按 Y 免费复活 |
| Tab、~、F12 | 分别按住查看战况、伤害和模块、快捷键帮助，松开关闭 |
| M | 开关大地图。按 A、B、I 选择攻击、防御、警戒，或按其他字母自定义。单击地图在本机标记 8 秒 |
| P、Esc | 开关设置、关闭当前面板或释放鼠标。设置里可返回大厅 |
| 1–6、V、F8 | 切换哨兵姿态、第一或第三人称视角、单机练习车辆 |

按 RMUC 2027 规则第 5.6.3 节，小符在开局和第 90 秒各发放 1 次机会，大符在第 180、255、330 秒各发放 1 次。同阶段机会可累积。模拟器里步兵和手动哨兵均用 `F` 发起请求，哨兵的按键模拟串口指令。开符后，同队均可用 17 mm 弹丸击打己方亮靶。击中暗靶或首靶超时会清空本次进度，20 秒倒计时继续。

1 号英雄是训练预设，使用所选底盘模型和 1 号装甲，开局已安装 42 mm 发射机构，暂未模拟科技核心安装流程与 `Ctrl+3` 远程补弹。默认的 3 号串联腿、4 号低姿四轮和 7 号低姿四轮支持 RL 协同。英雄和更换了默认底盘的人机使用内置巡逻与作战逻辑。

步兵远程兑换 17 mm 弹丸每次消耗 150 金币，6 秒后到账。远程回血需脱战 6 秒，费用为 50 + ceil(比赛已进行秒数 / 3)，6 秒后按后勤系数恢复上限血量的 60%。

本地练习中按 `F3` 切换观战和控车，`F5` 重新开局。观战时用 `WASD` 移动、`E / C` 升降，`H` 开关观战帮助。大厅可用 `F2` 打开设置。每局开局桥接服务会从 `core/pretrained/v14_3_predator_league/` 中随机抽取两套不同流派分别部署给红蓝双方进行非镜像对抗。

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
