extends RefCounted
## Modular 1:1 Official RoboMaster Armor & Multi-Part Vehicle Visual Builder (Batched for 300+ FPS!).
##
## Official RM Small Armor Geometry (strictly calibrated for SZU ONNX + IPPE PnP + V-APF):
##   - Lightbar center-to-center width : 126.0 mm (Daedalus vehicle.glb exact -> 137mm outer, calibrated to 135mm IPPE)
##   - Lightbar active height          :  56.0 mm
##   - Lightbar width                  :  11.0 mm
##   - Outer matte armor housing       : 142.0 mm x 125.0 mm x 22.0 mm (with top/bottom bumper lips)
##   - Number sticker face             : 110.0 mm x 125.0 mm centered between lightbars
##   - Installation tilt               :  15.0 deg upward relative to level chassis

const SMALL_LIGHTBAR_SPAN_M := 0.126
const LARGE_LIGHTBAR_SPAN_M := 0.216
const LIGHTBAR_HEIGHT_M := 0.056
const LIGHTBAR_WIDTH_M := 0.011
const ARMOR_HOUSING_H_M := 0.125
const ARMOR_TILT_DEG := 15.0

# Shared static caches across all 6 robots & 24 armor plates (drastically cuts draw calls & VRAM!)
static var _armor_mesh_cache: Dictionary = {}
static var _armor_mat_cache: Dictionary = {}

class MeshBatcher:
	var buckets: Dictionary = {} # mat_key -> { "mat": Material, "st": SurfaceTool, "shadows": bool }

	func _get_st(key: String, mat: Material, shadows: bool) -> SurfaceTool:
		var k := key + ("_s" if shadows else "_ns")
		if not buckets.has(k):
			var st := SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			buckets[k] = {"mat": mat, "st": st, "shadows": shadows}
		return buckets[k]["st"]

	func add_box(key: String, mat: Material, size: Vector3, pos: Vector3, rot: Vector3 = Vector3.ZERO, shadows: bool = true) -> void:
		var bm := BoxMesh.new()
		bm.size = size
		var xform := Transform3D(Basis.from_euler(rot), pos)
		_get_st(key, mat, shadows).append_from(bm, 0, xform)

	func add_cyl(key: String, mat: Material, r_top: float, r_bot: float, height: float, pos: Vector3, rot: Vector3 = Vector3.ZERO, shadows: bool = true) -> void:
		var cm := CylinderMesh.new()
		cm.radial_segments = 16
		cm.rings = 1
		cm.top_radius = r_top
		cm.bottom_radius = r_bot
		cm.height = height
		var xform := Transform3D(Basis.from_euler(rot), pos)
		_get_st(key, mat, shadows).append_from(cm, 0, xform)

	func flush(parent: Node3D) -> void:
		for k in buckets.keys():
			var b: Dictionary = buckets[k]
			var st: SurfaceTool = b["st"]
			var mi := MeshInstance3D.new()
			mi.mesh = st.commit()
			mi.material_override = b["mat"]
			if not bool(b["shadows"]):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			parent.add_child(mi)
		buckets.clear()

static func build_robot_visuals(
	robot: Node3D,
	archetype: String,
	team: String,
	spec: Dictionary
) -> Dictionary:
	var w := float(spec["chassis_width"])
	var l := float(spec["chassis_length"])
	var h := float(spec["chassis_height"])
	var is_leg := archetype == "leg_infantry"
	var is_sentry := archetype == "tunnel_sentry"

	var accent_col := Color(1.0, 0.16, 0.16) if team == "red" else Color(0.14, 0.56, 1.0)
	var hull_tint := Color(0.26, 0.20, 0.21) if team == "red" else Color(0.19, 0.24, 0.32)
	var hull_mat := _get_cached_metal("hull_" + team, "res://assets/textures/fortress_metal.png", hull_tint, 0.45, 0.55)
	var dark_mat := _get_cached_metal("dark", "res://assets/textures/wall_panel.png", Color(0.14, 0.15, 0.18), 0.55, 0.40)
	var tire_mat := _get_cached_plain("tire", Color(0.08, 0.09, 0.10), 0.90, 0.05)
	var alloy_mat := _get_cached_plain("alloy", Color(0.58, 0.62, 0.68), 0.32, 0.80)
	var accent_mat := _get_cached_emissive("accent_" + team, accent_col, 2.2)

	var chassis_visual := Node3D.new()
	chassis_visual.name = "ChassisVisual"
	robot.add_child(chassis_visual)

	var chassis_batch := MeshBatcher.new()
	var leg_struts: Array = []

	# 1. Batched Industrial Chassis Body
	var body_y := h * 0.48 if not is_leg else h * 0.68
	var body_h := h * 0.44 if not is_leg else 0.11

	chassis_batch.add_box("dark", dark_mat, Vector3(w * 0.78, body_h * 0.65, l * 0.82), Vector3(0.0, body_y - body_h * 0.12, 0.0), Vector3.ZERO, true)
	chassis_batch.add_box("hull", hull_mat, Vector3(w * 0.68, body_h * 0.55, l * 0.72), Vector3(0.0, body_y + body_h * 0.26, 0.0), Vector3.ZERO, true)

	for sx_v in [-1.0, 1.0]:
		var sx: float = float(sx_v)
		chassis_batch.add_box("dark", dark_mat, Vector3(0.024, 0.030, l * 0.60), Vector3(sx * w * 0.41, body_y, 0.0), Vector3.ZERO, false)

	if is_sentry:
		chassis_batch.add_box("dark", dark_mat, Vector3(w * 0.52, 0.035, l * 0.48), Vector3(0.0, body_y + body_h * 0.55, 0.0), Vector3.ZERO, false)

	# 2. Wheels / Articulated Wheel-Leg Linkages
	if is_leg:
		var wheel_r := 0.090
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			var wx: float = sx * (w * 0.46)
			chassis_batch.add_cyl("tire", tire_mat, wheel_r, wheel_r, 0.048, Vector3(wx, wheel_r, 0.0), Vector3(0.0, 0.0, PI * 0.5), true)
			chassis_batch.add_cyl("alloy", alloy_mat, wheel_r * 0.52, wheel_r * 0.52, 0.054, Vector3(wx, wheel_r, 0.0), Vector3(0.0, 0.0, PI * 0.5), false)
			var leg_group := Node3D.new()
			leg_group.position = Vector3(sx * (w * 0.36), body_y - 0.02, 0.0)
			chassis_visual.add_child(leg_group)
			var lb := MeshBatcher.new()
			lb.add_box("alloy", alloy_mat, Vector3(0.028, 0.13, 0.036), Vector3(0.0, -0.055, -0.025), Vector3(deg_to_rad(18.0), 0.0, 0.0), false)
			lb.add_box("alloy", alloy_mat, Vector3(0.028, 0.13, 0.036), Vector3(0.0, -0.055, 0.025), Vector3(deg_to_rad(-18.0), 0.0, 0.0), false)
			lb.add_box("accent", accent_mat, Vector3(0.036, 0.036, 0.036), Vector3.ZERO, Vector3.ZERO, false)
			lb.flush(leg_group)
			leg_struts.append(leg_group)
	else:
		var wheel_r := 0.064
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			for sz_v in [-1.0, 1.0]:
				var sz: float = float(sz_v)
				var wp := Vector3(sx * (w * 0.44), wheel_r, sz * (l * 0.30))
				chassis_batch.add_cyl("tire", tire_mat, wheel_r, wheel_r, 0.046, wp, Vector3(0.0, 0.0, PI * 0.5), true)
				chassis_batch.add_cyl("alloy", alloy_mat, wheel_r * 0.52, wheel_r * 0.52, 0.052, wp, Vector3(0.0, 0.0, PI * 0.5), false)
				chassis_batch.add_box("dark", dark_mat, Vector3(0.052, 0.014, 0.115), Vector3(wp.x, wheel_r + 0.072, wp.z), Vector3.ZERO, false)

	# 3. Four 1:1 Official RM Armor Modules mounted on rigid brackets
	var glyph := str(spec["armor_glyph"])
	var armor_y := 0.125 if not is_leg else 0.195
	var r_x := maxf(w * 0.54, 0.235)
	var r_z := maxf(l * 0.54, 0.235)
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
		chassis_batch.add_box("alloy", alloy_mat, Vector3(0.045, 0.030, 0.045), b_pos, Vector3.ZERO, false)

		var plate := build_official_armor_plate(team, glyph, robot.robot_id, "robot", int(ac["idx"]), false)
		plate.position = ac["pos"]
		plate.rotation = Vector3(deg_to_rad(-ARMOR_TILT_DEG), float(ac["yaw"]), 0.0)
		chassis_visual.add_child(plate)
		armor_plates.append(plate)

	chassis_batch.flush(chassis_visual)

	# 4. Batched Independent Gimbal (Turret Yoke + Barrel + Coaxial Industrial Camera Lens)
	var gimbal_yaw_node := Node3D.new()
	gimbal_yaw_node.name = "GimbalYaw"
	gimbal_yaw_node.position.y = h - 0.042
	robot.add_child(gimbal_yaw_node)

	var yaw_batch := MeshBatcher.new()
	yaw_batch.add_cyl("alloy", alloy_mat, 0.055, 0.062, 0.036, Vector3(0.0, -0.018, 0.0), Vector3.ZERO, false)
	for sx_v in [-1.0, 1.0]:
		var sx: float = float(sx_v)
		yaw_batch.add_box("dark", dark_mat, Vector3(0.018, 0.062, 0.042), Vector3(sx * 0.068, 0.010, 0.0), Vector3.ZERO, false)
	yaw_batch.flush(gimbal_yaw_node)

	var gimbal_pitch_node := Node3D.new()
	gimbal_pitch_node.name = "GimbalPitch"
	gimbal_yaw_node.add_child(gimbal_pitch_node)

	var pitch_batch := MeshBatcher.new()
	pitch_batch.add_box("hull", hull_mat, Vector3(0.115, 0.058, 0.145), Vector3(0.0, 0.0, -0.01), Vector3.ZERO, true)
	pitch_batch.add_box("dark", dark_mat, Vector3(0.088, 0.042, 0.065), Vector3(0.0, 0.0, -0.105), Vector3.ZERO, false)
	pitch_batch.add_cyl("alloy", alloy_mat, 0.012, 0.015, 0.34, Vector3(0.0, 0.0, -0.22), Vector3(PI * 0.5, 0.0, 0.0), true)
	pitch_batch.add_box("accent", accent_mat, Vector3(0.032, 0.010, 0.22), Vector3(0.0, 0.018, -0.16), Vector3.ZERO, false)
	pitch_batch.add_cyl("dark", dark_mat, 0.018, 0.018, 0.032, Vector3(0.0, 0.0, -0.385), Vector3(PI * 0.5, 0.0, 0.0), false)
	pitch_batch.add_box("dark", dark_mat, Vector3(0.044, 0.036, 0.052), Vector3(0.0, 0.042, -0.065), Vector3.ZERO, false)
	pitch_batch.add_cyl("alloy", alloy_mat, 0.014, 0.016, 0.022, Vector3(0.0, 0.042, -0.098), Vector3(PI * 0.5, 0.0, 0.0), false)
	pitch_batch.flush(gimbal_pitch_node)

	var muzzle_node := Node3D.new()
	muzzle_node.name = "Muzzle"
	muzzle_node.position = Vector3(0.0, 0.0, -0.40)
	gimbal_pitch_node.add_child(muzzle_node)

	return {
		"chassis_visual": chassis_visual,
		"leg_struts": leg_struts,
		"armor_plates": armor_plates,
		"gimbal_yaw_node": gimbal_yaw_node,
		"gimbal_pitch_node": gimbal_pitch_node,
		"muzzle_node": muzzle_node,
		"accent_col": accent_col,
	}

static func _get_shared_armor_meshes(is_large: bool) -> Dictionary:
	var key := "large" if is_large else "small"
	if _armor_mesh_cache.has(key):
		return _armor_mesh_cache[key]

	var span := LARGE_LIGHTBAR_SPAN_M if is_large else SMALL_LIGHTBAR_SPAN_M
	var housing_w := span + 0.016
	var housing_h := ARMOR_HOUSING_H_M

	# Merge housing + top/bottom bumper lips into 1 mesh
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

	# Merge left + right LED lightbars into 1 mesh (exact ±span/2 centers!)
	var st_l := SurfaceTool.new()
	st_l.begin(Mesh.PRIMITIVE_TRIANGLES)
	var b_led := BoxMesh.new()
	b_led.size = Vector3(LIGHTBAR_WIDTH_M, LIGHTBAR_HEIGHT_M, 0.014)
	st_l.append_from(b_led, 0, Transform3D(Basis.IDENTITY, Vector3(-span * 0.5, 0.0, 0.012)))
	st_l.append_from(b_led, 0, Transform3D(Basis.IDENTITY, Vector3(span * 0.5, 0.0, 0.012)))
	var led_mesh := st_l.commit()

	# Sticker quad mesh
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

	var meshes := _get_shared_armor_meshes(is_large)

	# 1. Merged matte housing + lips (1 draw call)
	var h_mi := MeshInstance3D.new()
	h_mi.mesh = meshes["housing"]
	h_mi.material_override = _get_cached_plain("armor_housing", Color(0.07, 0.08, 0.09), 0.85, 0.12)
	h_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	area.add_child(h_mi)

	# 2. Front Number Sticker Quad (1 draw call, cached material)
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
			smat.albedo_color = Color(0.10, 0.11, 0.13)
		smat.roughness = 0.72
		smat.emission_enabled = true
		smat.emission = Color(0.28, 0.29, 0.30)
		if smat.albedo_texture != null:
			smat.emission_texture = smat.albedo_texture
		smat.emission_energy_multiplier = 0.55
		_armor_mat_cache[s_key] = smat
	quad_mi.material_override = _armor_mat_cache[s_key]
	area.add_child(quad_mi)

	# 3. Merged Left + Right LED Lightbars (1 draw call, cached unshaded saturated LED material)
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
	## Flip armor plate ownership, hitbox collision layer, LED bar power & sticker emission (dark/off when destroyed or closed!).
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
				off_mat.albedo_color = Color(0.11, 0.12, 0.14)
				off_mat.roughness = 0.78
				off_mat.metallic = 0.25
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
				smat.albedo_color = Color(0.26, 0.27, 0.30)
				smat.roughness = 0.88
				smat.emission_enabled = false
				_armor_mat_cache[off_key] = smat
			quad_node.material_override = _armor_mat_cache[off_key]

static func _get_cached_metal(key: String, tex_path: String, tint: Color, roughness: float, metallic: float) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		if ResourceLoader.exists(tex_path):
			m.albedo_texture = load(tex_path)
		m.albedo_color = tint
		m.roughness = roughness
		m.metallic = metallic
		m.uv1_triplanar = true
		m.uv1_scale = Vector3(2.0, 2.0, 2.0)
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]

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
		m.roughness = 0.15
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]
