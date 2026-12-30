extends RefCounted
## Shared vehicle scenes, low-cost shadow hulls and gameplay armor targets.
## The imported cars already include housings, tires, stickers and light bars.

const CadRig := preload("res://scripts/robot_cad_rig.gd")
const MODEL_PATHS := {
	"serial_leg_26": "res://assets/models/serial_leg_26/serial_leg_26.glb",
	"guigui_11": "res://assets/models/guigui_11/guigui_11.glb",
}

const SMALL_LIGHTBAR_SPAN_M := 0.126
const LARGE_LIGHTBAR_SPAN_M := 0.216
const LIGHTBAR_HEIGHT_M := 0.056
const LIGHTBAR_WIDTH_M := 0.011
const ARMOR_HOUSING_H_M := 0.125
const ARMOR_TILT_DEG := 15.0
const PLATE_YAW := [PI, PI * 0.5, 0.0, -PI * 0.5]
# Midpoints between the CAD light guides in ground coordinates. Guigui's
# armor is deliberately off-center. Keep front/right/back/left network IDs.
const PLATE_CENTERS := {
	"serial_leg_26": [
		Vector3(0, 0.25513, -0.24295), Vector3(0.26690, 0.28715, 0),
		Vector3(0, 0.25413, 0.24295), Vector3(-0.26690, 0.28715, 0),
	],
	"guigui_11": [
		Vector3(0.044, 0.11254, -0.27619), Vector3(0.28169, 0.11163, -0.020),
		Vector3(0.044, 0.11254, 0.27619), Vector3(-0.28169, 0.11158, -0.020),
	],
}

static var _armor_mesh_cache: Dictionary = {}
static var _armor_mat_cache: Dictionary = {}
static var _glb_scene_cache: Dictionary = {}
static var _loading_models: Dictionary = {}
static var _chassis_shadow_cache: Dictionary = {}
static var _muzzle_flash_mesh: ArrayMesh = null
static var _monitor_lid: ArrayMesh


static func request_match_models() -> void:
	if DisplayServer.get_name() == "headless":
		return
	# Let the loader read the two shared assemblies while the arena and lobby build.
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

static func _apply_glb_materials(node: Node, mat_overrides: Dictionary, accent_out: Array) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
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
	for ch in node.get_children():
		_apply_glb_materials(ch, mat_overrides, accent_out)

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

static func _add_shadow(chassis: Node3D, key: String, plates: Array) -> void:
	# One shared shadow draw instead of all CAD surfaces in each cascade.
	if not _chassis_shadow_cache.has(key):
		var leg := key == "serial_leg_26"
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var hull := BoxMesh.new()
		hull.size = Vector3(0.31, 0.135, 0.385) if leg else Vector3(0.38, 0.115, 0.38)
		st.append_from(hull, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.264 if leg else 0.10, 0)))
		var plate_box := BoxMesh.new()
		plate_box.size = Vector3(0.142, ARMOR_HOUSING_H_M, 0.018)
		for plate in plates:
			st.append_from(plate_box, 0, plate.transform)
		var tire := CylinderMesh.new()
		tire.radial_segments = 10
		tire.rings = 1
		tire.top_radius = 0.06 if leg else 0.07594
		tire.bottom_radius = tire.top_radius
		tire.height = 0.026 if leg else 0.045
		for x in [-1.0, 1.0]:
			if leg:
				st.append_from(tire, 0, Transform3D(Basis(Vector3.BACK, PI * 0.5), Vector3(x * CadRig.LEG_WHEEL_X, 0.06, 0)))
			else:
				for z in [-1.0, 1.0]:
					var pos := Vector3(x * 0.2116, 0.07594, z * 0.2116)
					var axis := Vector3(x, 0, z).normalized()
					st.append_from(tire, 0, Transform3D(Basis(Quaternion(Vector3.UP, axis)), pos))
		_chassis_shadow_cache[key] = st.commit()
	var shadow := MeshInstance3D.new()
	shadow.name = "ShadowHull"
	shadow.mesh = _chassis_shadow_cache[key]
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	chassis.add_child(shadow)

static func _mark(glyph: String) -> StandardMaterial3D:
	var key := "mark_" + glyph
	if not _armor_mat_cache.has(key):
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = load("res://assets/textures/armor_%s.png" % glyph)
		# Both cars carry the same notched AM02 face. Extend the black
		# print to its edges without wrapping another digit onto the rim.
		mat.texture_repeat = false
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		mat.albedo_color = Color(0.82, 0.855, 0.85).linear_to_srgb()
		mat.metallic = 0.08
		mat.roughness = 0.76
		_armor_mat_cache[key] = mat
	return _armor_mat_cache[key]

static func _add_monitor_detail(rig: CadRig) -> void:
	# The reduced SM01 mesh keeps the aperture and the two countersinks.
	# Restore the near-field lid, latch and heads as one shared, lit draw.
	if not _monitor_lid:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var lid := BoxMesh.new()
		lid.size = Vector3(0.0312, 0.0005, 0.058)
		st.append_from(lid, 0, Transform3D(Basis.IDENTITY, Vector3(0, -0.00025, 0.029)))
		var latch := BoxMesh.new()
		latch.size = Vector3(0.0065, 0.0036, 0.016)
		st.append_from(latch, 0, Transform3D(Basis.IDENTITY, Vector3(0, 0.0016, 0.008)))
		var head := CylinderMesh.new()
		head.radial_segments = 12
		head.rings = 1
		head.height = 0.0008
		head.bottom_radius = 0.002
		head.top_radius = 0.00155
		for x in [-0.011, 0.011]:
			st.append_from(head, 0, Transform3D(Basis.IDENTITY, Vector3(x, 0.0004, 0.0085)))
		var mat := ShaderMaterial.new()
		mat.shader = preload("res://scripts/speed_monitor.gdshader")
		var atlas: Texture2D = load("res://assets/operator/client_hud.png")
		var mark: Rect2 = preload("res://assets/operator/client_regions.gd").REGIONS.red
		var start := mark.position / atlas.get_size()
		var size := mark.size / atlas.get_size()
		mat.set_shader_parameter("sheet", atlas)
		mat.set_shader_parameter("badge_uv", Vector4(start.x, start.y, size.x, size.y))
		st.set_material(mat)
		_monitor_lid = st.commit()
	var detail := MeshInstance3D.new()
	detail.name = "SM01"
	detail.mesh = _monitor_lid
	detail.position = Vector3(0, 0.02165, -0.1813 if rig.leg else -0.1843)
	detail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	detail.visibility_range_end = 0.85
	rig.barrel.add_child(detail)

static func build_robot_visuals(robot: Node3D, team: String, spec: Dictionary) -> Dictionary:
	var key: String = spec["visual_model"]
	var glyph: String = spec["armor_glyph"]
	var chassis := Node3D.new()
	chassis.name = "ChassisVisual"
	robot.add_child(chassis)
	var accents: Array = []
	var model: Node3D
	if DisplayServer.get_name() != "headless":
		var scene := _load_glb_scene(key)
		if scene:
			model = scene.instantiate()
			var color := Color("ff252f") if team == "red" else Color("1987ff")
			var overrides := {
				"accent": _get_cached_unshaded("cad_led_" + team, color),
				"armor_mark": _mark(glyph),
			}
			if key == "guigui_11":
				# The LiDAR, cage and brackets are one removable subassembly.
				# Remove it before entering the tree, leaving the shared scene intact.
				if spec["robot_class"] != "sentry":
					var lidar := model.get_node_or_null("Chassis/BigYaw/Mid360")
					if lidar:
						lidar.free()
					else:
						push_error("Stale Guigui import. Reimport " + MODEL_PATHS[key])
			_apply_glb_materials(model, overrides, accents)
			chassis.add_child(model)
		else:
			push_error("Missing vehicle scene. Import " + MODEL_PATHS[key])
	var rig := CadRig.new(model, key == "serial_leg_26")
	var plates: Array = []
	for i in PLATE_YAW.size():
		var plate := build_official_armor_plate(team, glyph, robot.robot_id, "robot", i, false, false)
		plate.rotation = Vector3(deg_to_rad(-ARMOR_TILT_DEG), PLATE_YAW[i], 0)
		plate.position = PLATE_CENTERS[key][i] - plate.basis.z * 0.008
		chassis.add_child(plate)
		plates.append(plate)
	if model:
		_add_shadow(chassis, key, plates)

	# Keep targeting, cameras and projectile launch usable on a headless host.
	var sight := Node3D.new()
	sight.name = "GimbalYaw"
	robot.add_child(sight)
	var elevation := Node3D.new()
	elevation.name = "GimbalPitch"
	sight.add_child(elevation)
	rig.update_gimbal(chassis, sight, elevation, 0.0, 0.0)
	var muzzle := Node3D.new()
	muzzle.name = "Muzzle"
	muzzle.position.z = -CadRig.LEG_MUZZLE if rig.leg else -CadRig.GUI_MUZZLE
	elevation.add_child(muzzle)
	var flash := MeshInstance3D.new()
	flash.name = "MuzzleFlash"
	flash.visible = false
	flash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if rig.barrel:
		_add_monitor_detail(rig)
		flash.mesh = _get_muzzle_flash_mesh()
		var color := Color(1.0, 0.72, 0.28) if team == "red" else Color(0.38, 0.88, 1.0)
		flash.material_override = _get_cached_unshaded("mflash_" + team, color)
		flash.position.z = muzzle.position.z - 0.01
		rig.barrel.add_child(flash)
	else:
		muzzle.add_child(flash)
	return {
		"chassis_visual": chassis, "rig": rig, "armor_plates": plates, "accent_nodes": accents,
		"gimbal_yaw_node": sight, "gimbal_pitch_node": elevation,
		"muzzle_node": muzzle, "muzzle_flash": flash,
	}


static func set_robot_powered(armor_plates: Array, accent_nodes: Array, team: String, powered: bool) -> void:
	## The light surfaces are shared by color, but overrides belong to one instance.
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
	is_large: bool = false,
	include_mesh: bool = true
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
	area.set_meta("glyph", glyph)
	if not include_mesh or DisplayServer.get_name() == "headless":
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

static func _get_cached_unshaded(key: String, col: Color) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.albedo_color = col
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]
