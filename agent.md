# Agent Workflow Rules

## Commit cadence

- Work on the active feature branch unless the user explicitly requests another branch.
- Create one Git commit after completing each coherent module or meaningful feature.
- Keep each commit focused on one module so that it can be reviewed and reverted independently.
- Do not accumulate thousands of lines or several unrelated modules before committing.
- Do not create commits for isolated two- or three-line edits unless they are an independent bug fix or a required follow-up.
- Before finishing a task, run the relevant project checks and report the branch, commits, and validation result.

## RoboMaster 车辆建模

本节用于从 SolidWorks 总装制作和修改 Godot 车辆模型。先读当前车型的说明，再按用户本次指定的图纸、截图和修改要求处理。只做模型时，改动范围限于模型、对应的导入设置及说明文档，保持游戏逻辑和原始图纸不变。

### 对照图纸

- 从总装确认底盘、云台、装甲、车轮与灯条的来源。检查装配层级、零件可见性、镜像关系、单位和相对位置。必要时单独查看子装配、实体或剖面，再回到整车核对。
- 在简化前标出外轮廓、主要承力板、镂空、关节、各电机的轴心和连接面。跨总装拼接时对齐轴心与安装面，补足必要的转接件，记录根据外形推定的部位。
- 从装配配合、电机、轴承或图纸标注确认转轴。缺少依据的自由度可保留为静态件。展示动画的角度和行程需与实车限位区分。

### 外观与简化

- 优先保留外壳轮廓、碳板厚度与分层、结构开窗、支架、轮辐、关节和可见传动件。内部可用简化外形。去掉外露螺丝、螺母、垫片、细孔、螺纹、隐藏线束和重复内件。按零件用途区分螺丝孔、减重窗和承力结构。
- 检查云台从底盘、回转座、颈架、俯仰支点到头部的连接。区分管壁和辅助圆柱，管口保持中空。轮胎、轮毂、电机端盖和辅助导轮逐侧检查，镜像侧必须引用完整网格。
- 包覆弹仓时沿车架和支撑边界分板。实测原顶板高度，在空位内嵌入前后盖，侧板沿原有斜面收边。检查板厚、窄接缝和回转座、皮带、灯条支脚的空间，避免整块盖住原板或叠高一层。需要保留的开窗可加深色内衬遮挡内部。
- 碳板沿用统一、细密、低反光的暗色编织纹，同一块板的比例、纹向和接缝应连续。切边使用暗色。通过造型和材质区分层次，避免任意旋转贴图、添加装饰花纹、假风口或无依据的刻线。
- 分别设置碳板、金属、电机外壳、镜头和橡胶的基础色、金属度与粗糙度。金属保留柔和边缘高光，轮胎与摩擦轮采用哑黑包胶，轮芯保留金属质感。用中性光检查各材质，避免塑料感、镜面高光或一片死黑。
- 装甲贴纸按对应赛季、兵种与编号查官方制作规范的附录图。核对字形、比例、方向、留白和两侧灯窗。步兵 3 号用整面黑底、居中白字，数字外不加方框、底座或描边。区分装甲灯窗和独立灯条，发光面沿真实灯罩轮廓，保留外壳、端部和支脚。

### 导出与检查

1. 输出带层级、枢轴、贴图和动画的 glTF 2.0 二进制文件（GLB）。项目以米为单位，前方 `-Z`，上方 `+Y`。替换已有资产时保留路径、导入 UID 和已有节点、动画接口。
2. 合并一起运动且共用材质的零件，复用左右相同的网格。保留独立运动节点，优先简化不可见面与小圆角。按模型检查 Godot 的 LOD、阴影网格及贴图导入。视觉资产默认不生成逐零件碰撞体。
3. 用 CAD 对照原总装检查前后、左右、俯视与低角度。再用有光照的渲染和 Godot 实际画面检查材质、装甲编号、板缝、悬空、穿插、反面与闪烁。CAD 选择高亮会改变颜色，判断材质前先取消选择。
4. 验证最终 GLB 可导入并逐段播放。抽查静止、压低、伸展和转动过程，检查左右轮着地、关节轴心、连杆闭合、气弹簧同轴及云台连接。导入后出现误差时比较原始动画和关键帧优化结果，只调整受影响的模型。
5. 用同一版 GLB 更新 CAD 预览、整车图和相关部位近景。有联动时提供短视频。报告实际三角形数、材质、碰撞体和验证范围，将复用网格与整车实例计数分开。保留来源、使用限制及简化说明。

### 已有车型

- [龟龟 1.1](sim/assets/models/guigui_11/guigui_11.glb) 的图纸在 `E:\Robomaster\10_solidworks\龟龟1.1`。保持大、小 Yaw 独立，保留 Pitch、Roll 折叠、仓盖和车轮联动。
- [串联腿 2026](sim/assets/models/serial_leg_26/serial_leg_26_requirements.md) 使用寒假整车预览底盘和上海交通大学交龙战队 RM2025 云台。保留双侧串联腿、连杆、气弹簧、双主轮、四角导轮、镂空颈架、定位模块和斜面后灯条。前后仓盖为固定外观件。前盖在平面内绕开主控安装板，形成“凹”字形，保留原板长槽和中央顶板开窗。后盖沿顶板折角避开灯条支脚。前后盖与原板上表面齐平，核对高度和边界，避免共面重叠、凸边和装饰槽。沿用原碳纹和纹向。车型说明列有原始路径、授权限制、节点与导入设置。
- 3 号、4 号和哨兵的四面小装甲统一采用串联腿原装配中的 AM02 正面轮廓、内收缺口和两端斜切的导光件。保留各自的支架、安装中心和倾角，龟龟装配内的模拟板仅用于定位。独立的车尾灯条按各自总装处理。
- 三种贴纸按 [RoboMaster 2026 机器人制作规范手册 V2.0.0](https://bbs.robomaster.com/wiki/20204847/809871) 附录图 3、4、5 校准比例，使用项目现有的 [3 号](sim/assets/textures/armor_3.png)、[4 号](sim/assets/textures/armor_4.png) 和[哨兵](sim/assets/textures/armor_sentry.png) 图案。两套 GLB 的 `armor_mark` 都是整面哑黑贴纸，表面贴合侧灯缺口。灯窗共用队色材质，贴图边缘留黑，远距离使用多级渐远纹理。不要叠加矩形贴片、凸字或外露螺丝。

### 车型接入对局

- 红蓝双方按 [GameConfig.ARCHETYPES](sim/scripts/game_config.gd) 选择车型。3 号步兵使用串联腿，保留哑黑色 UWB 外壳和底座。4 号步兵和哨兵共用龟龟，分别使用 4 号和哨兵贴纸。只在创建 4 号实例时移除 `Chassis/BigYaw/Mid360` 整组雷达、保护罩和支架。共用 GLB 保留该节点，供哨兵使用。
- 在 [robot_cad_rig.gd](sim/scripts/robot_cad_rig.gd) 驱动运动关节。过洞时的回转座下沉 22 毫米是为模拟器净高做的适配，不作为实车行程。更换图纸后复核装甲灯窗中心、瞄准点、枪口和折叠净高。
- 在带显卡的 Godot 环境运行 `res://tests/vehicle_test.tscn`，用 `-- --capture` 保存红蓝车型、装甲对比、UWB 和折叠近景。核对两队六个位置的车型、灯色、贴纸、断电状态和关节，再用 `res://tests/render_test.tscn` 对比同画质下的帧率。
