extends RefCounted
## Clean, Lightweight 1:1 Official RoboMaster Armor & Open-Source GLB Vehicle Builder.
##
## Open-source mechanical meshes (indexed lightweight smooth-normal GLBs):
##   - Chassis / Mecanum Wheels / Gimbal Yaw & Pitch / Official 17mm Speed Monitor / Light Indicator: robomaster-oss/rmoss_gz_resources
##   - Livox MID-360 3D LiDAR & Industrial Vision Camera: SMBU-PolarBear-Robotics-Team/pb2025_robot_description
##   - 5-Bar Wheel-Leg Balancing Chassis: 34fdsf232sa/MC02-Infantry-RL
##
## Official RM Small Armor Geometry (strictly calibrated for SZU ONNX + IPPE PnP + V-APF):
##   - Lightbar center-to-center width : 126.0 mm (calibrated to 135mm IPPE)
##   - Lightbar active height          :  56.0 mm
##   - Lightbar width                  :  11.0 mm
##   - Outer matte armor housing       : 142.0 mm x 125.0 mm x 22.0 mm
##   - Number sticker face             : 110.0 mm x 125.0 mm centered between lightbars
##   - Installation tilt               :  15.0 deg upward relative to level chassis

const SMALL_LIGHTBAR_SPAN_M := 0.126
const LARGE_LIGHTBAR_SPAN_M := 0.216
const LIGHTBAR_HEIGHT_M := 0.056
const LIGHTBAR_WIDTH_M := 0.011
const ARMOR_HOUSING_H_M := 0.125
const ARMOR_TILT_DEG := 15.0

const MODEL_PATHS := {
	"chassis": "res://assets/models/rm_chassis.glb",
	"gimbal_yaw": "res://assets/models/rm_gimbal_yaw.glb",
	"gimbal_pitch": "res://assets/models/rm_gimbal_pitch.glb",
	"mid360": "res://assets/models/rm_mid360.glb",
	"leg_chassis": "res://assets/models/rm_leg_chassis.glb",
	"leg_left": "res://assets/models/rm_leg_left.glb",
	"leg_right": "res://assets/models/rm_leg_right.glb",
}

static var _armor_mesh_cache: Dictionary = {}
static var _armor_mat_cache: Dictionary = {}
static var _glb_scene_cache: Dictionary = {}
static var _loading_models: Dictionary = {}
static var _wheel_mesh_cache: Dictionary = {}
static var _chassis_shadow_cache: Dictionary = {}
static var _muzzle_flash_mesh: ArrayMesh = null

class MeshBatcher:
	var buckets: Dictionary = {}

	func _get_st(key: String, mat: Material, shadows: bool, is_accent: bool) -> SurfaceTool:
		var k := key + ("_s" if shadows else "_ns") + ("_ac" if is_accent else "")
		if not buckets.has(k):
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			buckets[k] = {"mat": mat, "st": st, "shadows": shadows, "is_accent": is_accent}
		return buckets[k]["st"]

	func add_box(key: String, mat: Material, size: Vector3, pos: Vector3, rot: Vector3 = Vector3.ZERO, shadows: bool = false, is_accent: bool = false) -> void:
		var bm := BoxMesh.new()
		bm.size = size
		var xform := Transform3D(Basis.from_euler(rot), pos)
		_get_st(key, mat, shadows, is_accent).append_from(bm, 0, xform)

	func add_cyl(key: String, mat: Material, r_top: float, r_bot: float, height: float, pos: Vector3, rot: Vector3 = Vector3.ZERO, shadows: bool = false, segs: int = 14, is_accent: bool = false) -> void:
		var cm := CylinderMesh.new()
		cm.radial_segments = segs
		cm.rings = 1
		cm.top_radius = r_top
		cm.bottom_radius = r_bot
		cm.height = height
		var xform := Transform3D(Basis.from_euler(rot), pos)
		_get_st(key, mat, shadows, is_accent).append_from(cm, 0, xform)

	func flush(parent: Node3D, accent_out: Array = []) -> void:
		if DisplayServer.get_name() == "headless":
			buckets.clear()
			return
		for k in buckets.keys():
			var b: Dictionary = buckets[k]
			var st: SurfaceTool = b["st"]
			var mi := MeshInstance3D.new()
			mi.mesh = st.commit()
			mi.material_override = b["mat"]
			if not bool(b["shadows"]):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			parent.add_child(mi)
			if bool(b["is_accent"]):
				mi.set_meta("accent_on_mat", b["mat"])
				accent_out.append(mi)
		buckets.clear()

	# Parts with the same transform and shadow flags can share a single instance.
	func bake_mesh() -> ArrayMesh:
		var mesh := ArrayMesh.new()
		for bucket in buckets.values():
			var st: SurfaceTool = bucket["st"]
			st.set_material(bucket["mat"])
			st.commit(mesh)
		buckets.clear()
		return mesh

static func request_match_models() -> void:
	if DisplayServer.get_name() == "headless":
		return
	# Let the loader read the seven vehicle parts while the arena and lobby build.
	for key in MODEL_PATHS:
		if _glb_scene_cache.has(key) or _loading_models.has(key):
			continue
		var path: String = MODEL_PATHS[key]
		if ResourceLoader.exists(path) and ResourceLoader.load_threaded_request(path, "PackedScene") == OK:
			_loading_models[key] = true

static func _load_glb_scene(key: String) -> PackedScene:
	if DisplayServer.get_name() == "headless":
		return null
	if _glb_scene_cache.has(key):
		return _glb_scene_cache[key]
	var path: String = str(MODEL_PATHS.get(key, ""))
	if path == "" or not ResourceLoader.exists(path):
		_glb_scene_cache[key] = null
		return null
	var res := ResourceLoader.load_threaded_get(path) if _loading_models.erase(key) else load(path)
	if res is PackedScene:
		_glb_scene_cache[key] = res
		return res
	_glb_scene_cache[key] = null
	return null

static func _instantiate_glb(
	key: String,
	parent: Node3D,
	pos: Vector3,
	mat_overrides: Dictionary,
	accent_out: Array,
	scale_vec: Vector3 = Vector3.ONE,
	cast_shadows: bool = false
) -> Node3D:
	var scene := _load_glb_scene(key)
	if scene == null:
		return null
	var inst := scene.instantiate()
	if not (inst is Node3D):
		inst.queue_free()
		return null
	var root_n := inst as Node3D
	root_n.position = pos
	root_n.scale = scale_vec
	parent.add_child(root_n)
	_apply_glb_materials(root_n, mat_overrides, accent_out, cast_shadows)
	return root_n

static func _apply_glb_materials(node: Node, mat_overrides: Dictionary, accent_out: Array, cast_shadows: bool) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if not cast_shadows:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mesh := mi.mesh
		if mesh != null:
			for s_idx in range(mesh.get_surface_count()):
				var orig_mat := mesh.surface_get_material(s_idx)
				var mname := orig_mat.resource_name.to_lower() if orig_mat != null else ""
				if mat_overrides.has(mname):
					var ov: Material = mat_overrides[mname]
					mi.set_surface_override_material(s_idx, ov)
					if mname == "accent":
						mi.set_meta("accent_surface_idx", s_idx)
						mi.set_meta("accent_on_mat", ov)
						accent_out.append(mi)
				elif mat_overrides.has("*"):
					mi.set_surface_override_material(s_idx, mat_overrides["*"])
	for ch in node.get_children():
		_apply_glb_materials(ch, mat_overrides, accent_out, cast_shadows)

static func _get_muzzle_flash_mesh() -> ArrayMesh:
	if _muzzle_flash_mesh != null:
		return _muzzle_flash_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var q1 := BoxMesh.new()
	q1.size = Vector3(0.070, 0.010, 0.010)
	st.append_from(q1, 0, Transform3D.IDENTITY)
	var q2 := BoxMesh.new()
	q2.size = Vector3(0.010, 0.070, 0.010)
	st.append_from(q2, 0, Transform3D.IDENTITY)
	var cone := CylinderMesh.new()
	cone.radial_segments = 8
	cone.top_radius = 0.003
	cone.bottom_radius = 0.018
	cone.height = 0.075
	st.append_from(cone, 0, Transform3D(Basis.from_euler(Vector3(PI * 0.5, 0.0, 0.0)), Vector3(0.0, 0.0, -0.032)))
	_muzzle_flash_mesh = st.commit()
	return _muzzle_flash_mesh

static func _build_clean_wheel(
	parent: Node3D,
	pos: Vector3,
	wheel_r: float,
	wheel_w: float,
	is_mecanum: bool,
	tire_mat: Material,
	alloy_mat: Material,
	gunmetal_mat: Material
) -> Node3D:
	# Only the transform rotates independently. Both teams use the same wheel materials.
	var w_node: Node3D
	if DisplayServer.get_name() == "headless":
		w_node = Node3D.new()
	else:
		var key := Vector3(wheel_r, wheel_w, 1.0 if is_mecanum else 0.0)
		if not _wheel_mesh_cache.has(key):
			_wheel_mesh_cache[key] = _bake_wheel(wheel_r, wheel_w, is_mecanum, tire_mat, alloy_mat, gunmetal_mat)
		var instance := MeshInstance3D.new()
		instance.mesh = _wheel_mesh_cache[key]
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		w_node = instance
	w_node.position = pos
	w_node.set_meta("wheel_r", wheel_r)
	parent.add_child(w_node)
	return w_node

static func _bake_wheel(
	wheel_r: float, wheel_w: float, is_mecanum: bool,
	tire_mat: Material, alloy_mat: Material, gunmetal_mat: Material
) -> ArrayMesh:
	var wb := MeshBatcher.new()
	wb.add_cyl("tire", tire_mat, wheel_r, wheel_r, wheel_w, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 18)
	wb.add_cyl("alloy", alloy_mat, wheel_r * 0.62, wheel_r * 0.62, wheel_w + 0.004, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 14)
	wb.add_cyl("gunmetal", gunmetal_mat, wheel_r * 0.34, wheel_r * 0.34, wheel_w + 0.008, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 12)
	if is_mecanum:
		for ri in range(8):
			var a := float(ri) * TAU / 8.0
			wb.add_box("gunmetal", gunmetal_mat, Vector3(wheel_w * 0.92, 0.010, 0.018), Vector3(0.0, sin(a) * (wheel_r - 0.002), cos(a) * (wheel_r - 0.002)), Vector3(a, deg_to_rad(35.0), 0.0), false)
	else:
		for si in range(4):
			var a2 := float(si) * TAU / 4.0
			wb.add_box("alloy", alloy_mat, Vector3(wheel_w + 0.006, 0.008, wheel_r * 0.54), Vector3(0.0, sin(a2) * wheel_r * 0.26, cos(a2) * wheel_r * 0.26), Vector3(a2, 0.0, 0.0), false)
	return wb.bake_mesh()

static func _add_chassis_shadow(chassis: Node3D, archetype: String, wheels: Array, plates: Array) -> void:
	if DisplayServer.get_name() == "headless":
		return
	# One shadow surface per chassis. Leave open space beneath the wheel-leg
	# body and use the same wheel and plate locations as the visible model.
	if not _chassis_shadow_cache.has(archetype):
		var leg := archetype == "leg_infantry"
		var batch := MeshBatcher.new()
		var deck := Vector3(0.27, 0.11, 0.29) if leg else Vector3(0.30, 0.08, 0.34)
		var top := 0.32 if leg else 0.148
		batch.add_box("shadow", null, deck, Vector3(0.0, top - deck.y * 0.5, 0.0))
		for wheel in wheels:
			var center: Vector3 = wheel.position
			var radius: float = wheel.get_meta("wheel_r")
			if leg:
				center = wheel.get_parent().transform * center
				batch.add_box("shadow", null, Vector3(0.028, 0.19, 0.04), Vector3(center.x, 0.17, center.z))
			batch.add_cyl("shadow", null, radius, radius, 0.038 if leg else 0.044,
				center, Vector3(0.0, 0.0, PI * 0.5), false, 10)
		for plate in plates:
			var size := Vector3(plate.get_meta("plate_w"), ARMOR_HOUSING_H_M, 0.018)
			batch.add_box("shadow", null, size, plate.position, plate.rotation)
		_chassis_shadow_cache[archetype] = batch.bake_mesh()
	var shadow := MeshInstance3D.new()
	shadow.mesh = _chassis_shadow_cache[archetype]
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	chassis.add_child(shadow)

static func build_robot_visuals(
	robot: Node3D,
	archetype: String,
	team: String,
	spec: Dictionary
) -> Dictionary:
	var w := float(spec["chassis_width"])
	var l := float(spec["chassis_length"])
	var is_leg := archetype == "leg_infantry"
	var is_sentry := archetype == "tunnel_sentry"

	# Clean, smooth, zero-noise PBR materials (authentic matte carbon + CNC satin aluminum + subtle team trim!)
	var accent_col := Color("e6222c") if team == "red" else Color("1874f0")
	var team_trim_col := Color("7a1f26") if team == "red" else Color("1d4478")
	var carbon_mat := _get_cached_plain("clean_carbon", Color("1b1f26"), 0.52, 0.16)
	var dark_mat := _get_cached_plain("clean_dark", Color("14171d"), 0.58, 0.18)
	var gunmetal_mat := _get_cached_plain("clean_gunmetal", Color("2d3440"), 0.38, 0.42)
	var alloy_mat := _get_cached_plain("clean_alloy", Color("adb6c2"), 0.28, 0.62)
	var tire_mat := _get_cached_plain("clean_tire", Color("121418"), 0.88, 0.04)
	var team_mat := _get_cached_plain("clean_team_" + team, team_trim_col, 0.40, 0.32)
	var accent_mat := _get_cached_emissive("clean_accent_" + team, accent_col, 1.45)
	var lidar_mat := _get_cached_emissive("clean_lidar_ring", Color("18d8f0"), 1.6)
	var flash_col := Color(1.0, 0.72, 0.28) if team == "red" else Color(0.38, 0.88, 1.0)
	var flash_mat := _get_cached_unshaded("mflash_" + team, flash_col)

	var chassis_visual := Node3D.new()
	chassis_visual.name = "ChassisVisual"
	robot.add_child(chassis_visual)

	var chassis_batch := MeshBatcher.new()
	var leg_struts: Array = []
	var wheel_nodes: Array = []
	var accent_nodes: Array = []
	var lidar_rotor: Node3D = null

	# =========================================================================
	# 1. Clean Open-Source Mechanical Chassis & Drivetrain (zero clipping, zero egg wheels!)
	# =========================================================================
	if is_leg:
		# === WHEEL-LEG BALANCING INFANTRY (MC02 5-Bar Wheel-Leg CAD, scaled cleanly inside armor plates!) ===
		_instantiate_glb(
			"leg_chassis",
			chassis_visual,
			Vector3.ZERO,
			{"leg_hull": carbon_mat},
			accent_nodes,
			Vector3(0.84, 1.0, 0.90),
			false
		)
		var wheel_r := 0.066
		for side_cfg in [
			{"side": "left", "hip_x": -0.126, "wheel_x": -0.032, "leg_key": "leg_left"},
			{"side": "right", "hip_x": 0.126, "wheel_x": 0.032, "leg_key": "leg_right"},
		]:
			var leg_group := Node3D.new()
			leg_group.name = "Leg_" + str(side_cfg["side"])
			leg_group.position = Vector3(float(side_cfg["hip_x"]), 0.303, 0.0)
			chassis_visual.add_child(leg_group)

			_instantiate_glb(
				str(side_cfg["leg_key"]),
				leg_group,
				Vector3.ZERO,
				{"leg_alloy": alloy_mat, "leg_gunmetal": gunmetal_mat},
				accent_nodes,
				Vector3(0.92, 1.0, 0.92),
				false
			)

			var w_node := _build_clean_wheel(
				leg_group,
				Vector3(float(side_cfg["wheel_x"]), -0.237, -0.002),
				wheel_r, 0.038, false, tire_mat, alloy_mat, gunmetal_mat
			)
			w_node.name = "Wheel_" + str(side_cfg["side"])
			w_node.set_meta("counter_scale_y", true)
			wheel_nodes.append(w_node)
			leg_struts.append(leg_group)
	else:
		# === TUNNEL INFANTRY & AUTO SENTRY (RMUA19 Carbon Chassis + Lightweight Round Mecanum Wheels) ===
		var ch_scale := Vector3(1.02, 0.96, 0.96) if is_sentry else Vector3(0.96, 0.92, 0.92)
		_instantiate_glb(
			"chassis",
			chassis_visual,
			Vector3.ZERO,
			{
				"hull_carbon": carbon_mat,
				"metallic": alloy_mat,
				"accent": accent_mat,
			},
			accent_nodes,
			ch_scale,
			false
		)
		if is_sentry:
			chassis_batch.add_cyl("gunmetal", gunmetal_mat, 0.062, 0.066, 0.058, Vector3(0.0, 0.180, 0.126), Vector3.ZERO, false, 16)
			chassis_batch.add_cyl("accent", accent_mat, 0.048, 0.048, 0.008, Vector3(0.0, 0.212, 0.126), Vector3.ZERO, false, 14, true)

		var wheel_r := 0.064
		var wx := 0.186 if is_sentry else 0.178
		var wz := 0.168 if is_sentry else 0.160
		for wpos in [
			Vector3(-wx, wheel_r, -wz),
			Vector3(wx, wheel_r, -wz),
			Vector3(-wx, wheel_r, wz),
			Vector3(wx, wheel_r, wz),
		]:
			var sw_wheel := _build_clean_wheel(
				chassis_visual, wpos, wheel_r, 0.044, true, tire_mat, alloy_mat, gunmetal_mat
			)
			wheel_nodes.append(sw_wheel)

	# =========================================================================
	# 2. Four 1:1 Official RM Armor Modules (strict Daedalus geometry, zero wheel/hull clipping!)
	# =========================================================================
	var glyph := str(spec["armor_glyph"])
	var armor_y := 0.120 if not is_leg else 0.205
	var r_x := 0.246 if is_leg else maxf(w * 0.54, 0.238)
	var r_z := 0.242 if is_leg else maxf(l * 0.54, 0.248)
	var armor_configs := [
		{"pos": Vector3(0.0, armor_y, -r_z), "yaw": PI, "idx": 0},
		{"pos": Vector3(r_x, armor_y, 0.0), "yaw": PI * 0.5, "idx": 1},
		{"pos": Vector3(0.0, armor_y, r_z), "yaw": 0.0, "idx": 2},
		{"pos": Vector3(-r_x, armor_y, 0.0), "yaw": -PI * 0.5, "idx": 3},
	]
	var armor_plates: Array = []
	for ac in armor_configs:
		var b_pos: Vector3 = ac["pos"] * 0.78
		b_pos.y = armor_y
		chassis_batch.add_box("gunmetal", gunmetal_mat, Vector3(0.036, 0.020, 0.036), b_pos, Vector3.ZERO, false)

		var plate := build_official_armor_plate(team, glyph, robot.robot_id, "robot", int(ac["idx"]), false)
		plate.position = ac["pos"]
		plate.rotation = Vector3(deg_to_rad(-ARMOR_TILT_DEG), float(ac["yaw"]), 0.0)
		chassis_visual.add_child(plate)
		armor_plates.append(plate)

	chassis_batch.flush(chassis_visual, accent_nodes)
	_add_chassis_shadow(chassis_visual, archetype, wheel_nodes, armor_plates)

	# =========================================================================
	# 3. Official RMUA19 Gimbal Yaw & Pitch + 17mm Referee Speed Monitor (Exact CAD!)
	# =========================================================================
	var gimbal_yaw_node := Node3D.new()
	gimbal_yaw_node.name = "GimbalYaw"
	# Flush-seated onto chassis top deck (ZERO floating gap!)
	gimbal_yaw_node.position.y = (0.320 if is_leg else 0.148)
	robot.add_child(gimbal_yaw_node)

	_instantiate_glb(
		"gimbal_yaw",
		gimbal_yaw_node,
		Vector3(0.0, -0.015, 0.0),
		{"gimbal_yaw": gunmetal_mat},
		accent_nodes,
		Vector3(1.04, 0.96, 1.04) if is_sentry else Vector3.ONE,
		false
	)

	if not is_leg:
		# Compact Roll-Fold hinge collar on tunnel cars
		var yaw_batch := MeshBatcher.new()
		yaw_batch.add_cyl("alloy", alloy_mat, 0.020, 0.020, 0.072, Vector3(0.052, -0.015, 0.0), Vector3(PI * 0.5, 0.0, 0.0), false, 12)
		yaw_batch.flush(gimbal_yaw_node, accent_nodes)

	var gimbal_pitch_node := Node3D.new()
	gimbal_pitch_node.name = "GimbalPitch"
	gimbal_pitch_node.position.y = 0.095
	gimbal_yaw_node.add_child(gimbal_pitch_node)

	var barrel_visual := Node3D.new()
	barrel_visual.name = "BarrelVisual"
	gimbal_pitch_node.add_child(barrel_visual)

	# Pure official RM gimbal_pitch + 17mm speed monitor (pose 0.07, 0, 0) + industrial vision camera!
	_instantiate_glb(
		"gimbal_pitch",
		barrel_visual,
		Vector3.ZERO,
		{
			"gimbal_pitch": team_mat,
			"speed_monitor": dark_mat,
			"vision_cam": gunmetal_mat,
			"accent": accent_mat,
		},
		accent_nodes,
		Vector3(1.05, 1.04, 1.05) if is_sentry else Vector3.ONE,
		true
	)

	if is_sentry:
		# Real Livox MID-360 3D LiDAR mounted cleanly upright atop Sentry turret (alloy base + dark optical dome!)
		_instantiate_glb(
			"mid360",
			barrel_visual,
			Vector3(0.0, 0.102, 0.016),
			{"mid360_0": dark_mat, "mid360_1": alloy_mat, "mid360_2": alloy_mat, "mid360_3": dark_mat},
			accent_nodes,
			Vector3.ONE,
			false
		)
		lidar_rotor = Node3D.new()
		lidar_rotor.position = Vector3(0.0, 0.114, 0.016)
		barrel_visual.add_child(lidar_rotor)
		var lrb := MeshBatcher.new()
		lrb.add_cyl("lidar_ring", lidar_mat, 0.035, 0.037, 0.008, Vector3.ZERO, Vector3.ZERO, false, 14, true)
		lrb.flush(lidar_rotor, accent_nodes)

	# Muzzle right at the front exit of the official 17mm speed monitor module!
	var muzzle_node := Node3D.new()
	muzzle_node.name = "Muzzle"
	muzzle_node.position = Vector3(0.0, 0.0, -0.195)
	gimbal_pitch_node.add_child(muzzle_node)

	var muzzle_flash := MeshInstance3D.new()
	muzzle_flash.name = "MuzzleFlash"
	if DisplayServer.get_name() != "headless":
		muzzle_flash.mesh = _get_muzzle_flash_mesh()
		muzzle_flash.material_override = flash_mat
	muzzle_flash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	muzzle_flash.position = Vector3(0.0, 0.0, -0.205)
	muzzle_flash.visible = false
	barrel_visual.add_child(muzzle_flash)

	return {
		"chassis_visual": chassis_visual,
		"leg_struts": leg_struts,
		"wheel_nodes": wheel_nodes,
		"armor_plates": armor_plates,
		"accent_nodes": accent_nodes,
		"gimbal_yaw_node": gimbal_yaw_node,
		"gimbal_pitch_node": gimbal_pitch_node,
		"barrel_visual": barrel_visual,
		"muzzle_node": muzzle_node,
		"muzzle_flash": muzzle_flash,
		"lidar_rotor": lidar_rotor,
		"accent_col": accent_col,
	}

static func set_robot_powered(armor_plates: Array, accent_nodes: Array, team: String, powered: bool) -> void:
	## Official RMUC Power-Off Visual State: turns off all 4 armor LEDs + speed monitor LEDs + LiDAR ring in place!
	for p in armor_plates:
		if is_instance_valid(p):
			set_armor_plate_team(p, team, powered)
	if DisplayServer.get_name() == "headless":
		return
	var off_mat := _get_cached_plain("accent_off", Color(0.10, 0.11, 0.14), 0.84, 0.16)
	for node in accent_nodes:
		if not is_instance_valid(node) or not (node is MeshInstance3D):
			continue
		var mi := node as MeshInstance3D
		var on_mat = mi.get_meta("accent_on_mat", null)
		if mi.has_meta("accent_surface_idx"):
			var s_idx := int(mi.get_meta("accent_surface_idx"))
			mi.set_surface_override_material(s_idx, on_mat if powered else off_mat)
		else:
			mi.material_override = on_mat if powered else off_mat

static func _get_shared_armor_meshes(is_large: bool) -> Dictionary:
	var key := "large" if is_large else "small"
	if _armor_mesh_cache.has(key):
		return _armor_mesh_cache[key]

	var span := LARGE_LIGHTBAR_SPAN_M if is_large else SMALL_LIGHTBAR_SPAN_M
	var housing_w := span + 0.016
	var housing_h := ARMOR_HOUSING_H_M

	var st_h := SurfaceTool.new()
	st_h.begin(Mesh.PRIMITIVE_TRIANGLES)
	var b_body := BoxMesh.new()
	b_body.size = Vector3(housing_w, housing_h, 0.018)
	st_h.append_from(b_body, 0, Transform3D.IDENTITY)
	var b_lip := BoxMesh.new()
	b_lip.size = Vector3(housing_w + 0.004, 0.012, 0.024)
	st_h.append_from(b_lip, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, housing_h * 0.5 - 0.004, 0.002)))
	st_h.append_from(b_lip, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, -housing_h * 0.5 + 0.004, 0.002)))
	var housing_mesh := st_h.commit()

	var st_l := SurfaceTool.new()
	st_l.begin(Mesh.PRIMITIVE_TRIANGLES)
	var b_led := BoxMesh.new()
	b_led.size = Vector3(LIGHTBAR_WIDTH_M, LIGHTBAR_HEIGHT_M, 0.014)
	st_l.append_from(b_led, 0, Transform3D(Basis.IDENTITY, Vector3(-span * 0.5, 0.0, 0.012)))
	st_l.append_from(b_led, 0, Transform3D(Basis.IDENTITY, Vector3(span * 0.5, 0.0, 0.012)))
	var led_mesh := st_l.commit()

	var qm := QuadMesh.new()
	qm.size = Vector2(0.110 if not is_large else 0.180, 0.125)

	var res := {"housing": housing_mesh, "led": led_mesh, "sticker": qm}
	_armor_mesh_cache[key] = res
	return res

static func build_official_armor_plate(
	team: String,
	glyph: String,
	owner_id: String,
	target_type: String,
	plate_idx: int,
	is_large: bool = false
) -> Area3D:
	var span := LARGE_LIGHTBAR_SPAN_M if is_large else SMALL_LIGHTBAR_SPAN_M
	var housing_w := span + 0.016
	var housing_h := ARMOR_HOUSING_H_M

	var area := Area3D.new()
	area.name = "Armor_%d" % plate_idx
	area.set_meta("team", team)
	area.set_meta("owner_id", owner_id)
	area.set_meta("target_type", target_type)
	area.set_meta("plate_idx", plate_idx)
	area.set_meta("plate_w", housing_w)
	area.set_meta("plate_h", housing_h)
	area.set_meta("lightbar_span", span)
	area.collision_layer = 4
	area.collision_mask = 0

	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(housing_w, housing_h, 0.026)
	cs.shape = bs
	area.add_child(cs)
	if DisplayServer.get_name() == "headless":
		return area

	var meshes := _get_shared_armor_meshes(is_large)

	var h_mi := MeshInstance3D.new()
	h_mi.mesh = meshes["housing"]
	h_mi.material_override = _get_cached_plain("armor_housing", Color(0.14, 0.16, 0.19), 0.72, 0.16)
	h_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	area.add_child(h_mi)

	var quad_mi := MeshInstance3D.new()
	quad_mi.name = "StickerQuad"
	quad_mi.mesh = meshes["sticker"]
	quad_mi.position = Vector3(0.0, 0.0, 0.0102)
	quad_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	area.set_meta("glyph", glyph)
	var s_key := "sticker_" + glyph
	if not _armor_mat_cache.has(s_key):
		var smat := StandardMaterial3D.new()
		var tex_path := "res://assets/textures/armor_%s.png" % glyph
		if ResourceLoader.exists(tex_path):
			smat.albedo_texture = load(tex_path)
		else:
			smat.albedo_color = Color(0.12, 0.13, 0.15)
		smat.roughness = 0.68
		smat.emission_enabled = true
		smat.emission = Color(0.30, 0.31, 0.33)
		if smat.albedo_texture != null:
			smat.emission_texture = smat.albedo_texture
		smat.emission_energy_multiplier = 0.55
		_armor_mat_cache[s_key] = smat
	quad_mi.material_override = _armor_mat_cache[s_key]
	area.add_child(quad_mi)

	var l_key := "led_" + team
	if not _armor_mat_cache.has(l_key):
		var led_mat := StandardMaterial3D.new()
		led_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		led_mat.albedo_color = Color(1.0, 0.12, 0.08) if team == "red" else Color(0.08, 0.48, 1.0)
		_armor_mat_cache[l_key] = led_mat
	var led_mi := MeshInstance3D.new()
	led_mi.name = "LedBars"
	led_mi.mesh = meshes["led"]
	led_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	led_mi.material_override = _armor_mat_cache[l_key]
	area.add_child(led_mi)

	return area

static func set_armor_plate_team(area: Area3D, new_team: String, is_alive: bool = true) -> void:
	if not is_instance_valid(area):
		return
	area.set_meta("team", new_team)
	area.collision_layer = 4 if is_alive else 0

	var led_node := area.get_node_or_null("LedBars")
	if is_instance_valid(led_node):
		if is_alive:
			var l_key := "led_" + new_team
			if not _armor_mat_cache.has(l_key):
				var led_mat := StandardMaterial3D.new()
				led_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				led_mat.albedo_color = Color(1.0, 0.12, 0.08) if new_team == "red" else Color(0.08, 0.48, 1.0)
				_armor_mat_cache[l_key] = led_mat
			led_node.material_override = _armor_mat_cache[l_key]
		else:
			if not _armor_mat_cache.has("led_off"):
				var off_mat := StandardMaterial3D.new()
				off_mat.albedo_color = Color(0.14, 0.16, 0.19)
				off_mat.roughness = 0.78
				off_mat.metallic = 0.20
				_armor_mat_cache["led_off"] = off_mat
			led_node.material_override = _armor_mat_cache["led_off"]
		led_node.visible = true

	var quad_node := area.get_node_or_null("StickerQuad")
	if is_instance_valid(quad_node):
		var glyph := str(area.get_meta("glyph", "outpost"))
		if is_alive:
			var on_key := "sticker_" + glyph
			if _armor_mat_cache.has(on_key):
				quad_node.material_override = _armor_mat_cache[on_key]
		else:
			var off_key := "sticker_off_" + glyph
			if not _armor_mat_cache.has(off_key):
				var smat := StandardMaterial3D.new()
				var tex_path := "res://assets/textures/armor_%s.png" % glyph
				if ResourceLoader.exists(tex_path):
					smat.albedo_texture = load(tex_path)
				smat.albedo_color = Color(0.28, 0.30, 0.33)
				smat.roughness = 0.88
				smat.emission_enabled = false
				_armor_mat_cache[off_key] = smat
			quad_node.material_override = _armor_mat_cache[off_key]

static func _get_cached_plain(key: String, col: Color, roughness: float, metallic: float) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color = col
		m.roughness = roughness
		m.metallic = metallic
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]

static func _get_cached_emissive(key: String, col: Color, energy: float) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color = col
		m.emission_enabled = true
		m.emission = col
		m.emission_energy_multiplier = energy
		m.roughness = 0.24
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]

static func _get_cached_unshaded(key: String, col: Color) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.albedo_color = col
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]
