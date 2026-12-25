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

# Shared static caches across all robots & armor plates (cuts draw calls & VRAM)
static var _armor_mesh_cache: Dictionary = {}
static var _armor_mat_cache: Dictionary = {}
static var _muzzle_flash_mesh: ArrayMesh = null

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

	func add_cyl(key: String, mat: Material, r_top: float, r_bot: float, height: float, pos: Vector3, rot: Vector3 = Vector3.ZERO, shadows: bool = true, segs: int = 16) -> void:
		var cm := CylinderMesh.new()
		cm.radial_segments = segs
		cm.rings = 1
		cm.top_radius = r_top
		cm.bottom_radius = r_bot
		cm.height = height
		var xform := Transform3D(Basis.from_euler(rot), pos)
		_get_st(key, mat, shadows).append_from(cm, 0, xform)

	func flush(parent: Node3D) -> void:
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
		buckets.clear()

static func _build_wheel_assembly(
	parent: Node3D,
	pos: Vector3,
	wheel_r: float,
	wheel_w: float,
	tire_mat: Material,
	alloy_mat: Material,
	copper_mat: Material,
	carbon_mat: Material
) -> Node3D:
	var wheel_node := Node3D.new()
	wheel_node.position = pos
	parent.add_child(wheel_node)
	var wb := MeshBatcher.new()
	# Vulcanized rubber tire + chamfered sidewall
	wb.add_cyl("tire", tire_mat, wheel_r, wheel_r, wheel_w, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), true, 20)
	# Brushed CNC 7075 aluminum rim + 5-spoke star pattern (makes wheel rotation unmistakably visible!)
	wb.add_cyl("alloy", alloy_mat, wheel_r * 0.64, wheel_r * 0.64, wheel_w + 0.005, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 16)
	wb.add_cyl("carbon", carbon_mat, wheel_r * 0.52, wheel_r * 0.52, wheel_w + 0.007, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 16)
	for sp_i in range(5):
		var ang := float(sp_i) * TAU / 5.0
		wb.add_box("alloy", alloy_mat, Vector3(wheel_w + 0.009, 0.011, wheel_r * 0.56), Vector3(0.0, sin(ang) * wheel_r * 0.28, cos(ang) * wheel_r * 0.28), Vector3(ang, 0.0, 0.0), false)
	# Brushless copper hub motor core
	wb.add_cyl("copper", copper_mat, wheel_r * 0.30, wheel_r * 0.30, wheel_w + 0.011, Vector3.ZERO, Vector3(0.0, 0.0, PI * 0.5), false, 12)
	# 8 grip tread lugs around circumference
	for ti in range(8):
		var ta := float(ti) * TAU / 8.0
		var tp := Vector3(0.0, sin(ta) * (wheel_r - 0.002), cos(ta) * (wheel_r - 0.002))
		wb.add_box("carbon", carbon_mat, Vector3(wheel_w + 0.002, 0.009, 0.018), tp, Vector3(ta, 0.0, 0.0), false)
	wb.flush(wheel_node)
	return wheel_node

static func _get_muzzle_flash_mesh() -> ArrayMesh:
	if _muzzle_flash_mesh != null:
		return _muzzle_flash_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var q1 := BoxMesh.new()
	q1.size = Vector3(0.085, 0.012, 0.012)
	st.append_from(q1, 0, Transform3D.IDENTITY)
	var q2 := BoxMesh.new()
	q2.size = Vector3(0.012, 0.085, 0.012)
	st.append_from(q2, 0, Transform3D.IDENTITY)
	var cone := CylinderMesh.new()
	cone.radial_segments = 8
	cone.top_radius = 0.003
	cone.bottom_radius = 0.022
	cone.height = 0.095
	st.append_from(cone, 0, Transform3D(Basis.from_euler(Vector3(PI * 0.5, 0.0, 0.0)), Vector3(0.0, 0.0, -0.042)))
	_muzzle_flash_mesh = st.commit()
	return _muzzle_flash_mesh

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

	var accent_col := Color(1.0, 0.20, 0.22) if team == "red" else Color(0.18, 0.62, 1.0)
	# Calibrated PBR values for gl_compatibility: distinct anodized team cowls, satin graphite carbon, bright CNC 7075 aluminum!
	var hull_tint := Color(0.58, 0.25, 0.27) if team == "red" else Color(0.23, 0.42, 0.66)
	var hull_mat := _get_cached_metal("hull_" + team, "res://assets/textures/fortress_metal.png", hull_tint, 0.34, 0.28)
	var dark_mat := _get_cached_metal("dark", "res://assets/textures/wall_panel.png", Color(0.25, 0.28, 0.34), 0.42, 0.22)
	var carbon_mat := _get_cached_plain("carbon", Color(0.17, 0.19, 0.23), 0.40, 0.18)
	var gunmetal_mat := _get_cached_plain("gunmetal", Color(0.45, 0.50, 0.58), 0.30, 0.38)
	var copper_mat := _get_cached_plain("copper", Color(0.88, 0.56, 0.26), 0.26, 0.46)
	var tire_mat := _get_cached_plain("tire", Color(0.11, 0.12, 0.14), 0.88, 0.04)
	var alloy_mat := _get_cached_plain("alloy", Color(0.82, 0.86, 0.91), 0.24, 0.42)
	var accent_mat := _get_cached_emissive("accent_" + team, accent_col, 2.3)
	var lens_mat := _get_cached_emissive("lens", Color(0.16, 0.72, 0.95), 1.4)
	var lidar_mat := _get_cached_emissive("lidar_ring", Color(0.16, 0.94, 1.0), 2.8)
	var flash_col := Color(1.0, 0.72, 0.28) if team == "red" else Color(0.38, 0.88, 1.0)
	var flash_mat := _get_cached_unshaded("mflash_" + team, flash_col)

	var chassis_visual := Node3D.new()
	chassis_visual.name = "ChassisVisual"
	robot.add_child(chassis_visual)

	var chassis_batch := MeshBatcher.new()
	var leg_struts: Array = []
	var wheel_nodes: Array = []
	var lidar_rotor: Node3D = null

	# 1 & 2. Archetype-Specific Mechanical Chassis & Suspension / Drivetrain
	if is_leg:
		# === WHEEL-LEG INFANTRY (Five-Bar Parallel Wheel-Leg Balancing Mecha) ===
		var body_y := h * 0.68
		# Main beveled carbon-graphite suspended core + CNC silver frame spine + anodized team upper armor cowl
		chassis_batch.add_box("carbon", carbon_mat, Vector3(w * 0.62, 0.074, l * 0.72), Vector3(0.0, body_y, 0.0), Vector3.ZERO, true)
		chassis_batch.add_box("alloy", alloy_mat, Vector3(w * 0.64, 0.014, l * 0.68), Vector3(0.0, body_y + 0.038, 0.0), Vector3.ZERO, false)
		chassis_batch.add_box("hull", hull_mat, Vector3(w * 0.56, 0.034, l * 0.58), Vector3(0.0, body_y + 0.054, -0.01), Vector3.ZERO, true)
		# Sloped front glacis armor & rear referee power module cowl
		chassis_batch.add_box("hull", hull_mat, Vector3(w * 0.52, 0.050, 0.090), Vector3(0.0, body_y + 0.010, -l * 0.38), Vector3(deg_to_rad(28.0), 0.0, 0.0), true)
		chassis_batch.add_box("dark", dark_mat, Vector3(w * 0.52, 0.052, 0.080), Vector3(0.0, body_y + 0.008, l * 0.37), Vector3(deg_to_rad(-24.0), 0.0, 0.0), false)
		# Rear 4-cell silver/copper supercapacitor bank + referee LED status strip
		for ci in range(4):
			var cx := -0.075 + float(ci) * 0.050
			chassis_batch.add_cyl("alloy", alloy_mat, 0.018, 0.018, 0.074, Vector3(cx, body_y + 0.062, l * 0.22), Vector3(PI * 0.5, 0.0, 0.0), false)
			chassis_batch.add_cyl("copper", copper_mat, 0.019, 0.019, 0.014, Vector3(cx, body_y + 0.062, l * 0.245), Vector3(PI * 0.5, 0.0, 0.0), false)
		chassis_batch.add_box("accent", accent_mat, Vector3(w * 0.42, 0.012, 0.014), Vector3(0.0, body_y + 0.044, l * 0.39), Vector3.ZERO, false)

		# Side CNC motor rails, neon team trim & twin high-torque brushless hip motors per side
		var wheel_r := 0.092
		var wheel_dy := -(body_y - 0.015 - wheel_r)
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			chassis_batch.add_box("gunmetal", gunmetal_mat, Vector3(0.024, 0.046, l * 0.66), Vector3(sx * (w * 0.32), body_y - 0.004, 0.0), Vector3.ZERO, false)
			chassis_batch.add_box("accent", accent_mat, Vector3(0.011, 0.013, l * 0.54), Vector3(sx * (w * 0.338), body_y + 0.026, 0.0), Vector3.ZERO, false)
			for fz_v in [-1.0, 1.0]:
				var fz: float = float(fz_v)
				var hip_p := Vector3(sx * (w * 0.355), body_y - 0.014, fz * 0.096)
				chassis_batch.add_cyl("gunmetal", gunmetal_mat, 0.043, 0.043, 0.032, hip_p, Vector3(0.0, 0.0, PI * 0.5), true)
				chassis_batch.add_cyl("alloy", alloy_mat, 0.036, 0.036, 0.035, hip_p, Vector3(0.0, 0.0, PI * 0.5), false)
				chassis_batch.add_cyl("copper", copper_mat, 0.024, 0.024, 0.038, hip_p, Vector3(0.0, 0.0, PI * 0.5), false)

			# Articulated Five-Bar Parallel Leg + Spinning Hub-Motor Wheel
			var leg_group := Node3D.new()
			leg_group.position = Vector3(sx * (w * 0.41), body_y - 0.015, 0.0)
			chassis_visual.add_child(leg_group)
			var lb := MeshBatcher.new()
			# Upper front/rear machined thighs
			lb.add_box("gunmetal", gunmetal_mat, Vector3(0.022, 0.118, 0.032), Vector3(0.0, -0.042, -0.105), Vector3(deg_to_rad(32.0), 0.0, 0.0), true)
			lb.add_box("gunmetal", gunmetal_mat, Vector3(0.022, 0.118, 0.032), Vector3(0.0, -0.042, 0.105), Vector3(deg_to_rad(-32.0), 0.0, 0.0), true)
			# Bright CNC knee joint bearings
			lb.add_cyl("alloy", alloy_mat, 0.025, 0.025, 0.034, Vector3(0.0, -0.082, -0.132), Vector3(0.0, 0.0, PI * 0.5), false)
			lb.add_cyl("alloy", alloy_mat, 0.025, 0.025, 0.034, Vector3(0.0, -0.082, 0.132), Vector3(0.0, 0.0, PI * 0.5), false)
			# Lower front/rear 7075 aluminum shins converging cleanly to wheel axle
			lb.add_box("alloy", alloy_mat, Vector3(0.020, 0.138, 0.028), Vector3(sx * 0.012, wheel_dy * 0.5 - 0.035, -0.068), Vector3(deg_to_rad(-42.0), 0.0, 0.0), true)
			lb.add_box("alloy", alloy_mat, Vector3(0.020, 0.138, 0.028), Vector3(sx * 0.012, wheel_dy * 0.5 - 0.035, 0.068), Vector3(deg_to_rad(42.0), 0.0, 0.0), true)
			# Central shock-absorber strut + glowing accent coil collar + upper wheel fender
			lb.add_cyl("gunmetal", gunmetal_mat, 0.013, 0.013, absf(wheel_dy) * 0.78, Vector3(-sx * 0.012, wheel_dy * 0.45, 0.0), Vector3.ZERO, false)
			lb.add_cyl("accent", accent_mat, 0.016, 0.016, 0.020, Vector3(-sx * 0.012, wheel_dy * 0.30, 0.0), Vector3.ZERO, false)
			var w_loc := Vector3(sx * 0.040, wheel_dy, 0.0)
			lb.add_box("hull", hull_mat, Vector3(0.062, 0.014, 0.142), w_loc + Vector3(0.0, wheel_r + 0.018, 0.0), Vector3.ZERO, false)
			lb.flush(leg_group)
			var w_node := _build_wheel_assembly(leg_group, w_loc, wheel_r, 0.054, tire_mat, alloy_mat, copper_mat, carbon_mat)
			w_node.set_meta("wheel_r", wheel_r)
			wheel_nodes.append(w_node)
			leg_struts.append(leg_group)
	else:
		# === TUNNEL INFANTRY & AUTO SENTRY (Low-Profile 4-Swerve Combat Chassis) ===
		var body_y := 0.095
		var deck_w := w * (0.86 if is_sentry else 0.78)
		var deck_l := l * (0.88 if is_sentry else 0.80)
		# Lower graphite belly pan + CNC alloy perimeter rim + chamfered anodized upper armor deck
		chassis_batch.add_box("carbon", carbon_mat, Vector3(deck_w, 0.040, deck_l), Vector3(0.0, body_y - 0.016, 0.0), Vector3.ZERO, true)
		chassis_batch.add_box("alloy", alloy_mat, Vector3(deck_w * 0.92, 0.010, deck_l * 0.90), Vector3(0.0, body_y + 0.008, 0.0), Vector3.ZERO, false)
		chassis_batch.add_box("hull", hull_mat, Vector3(deck_w * 0.84, 0.044, deck_l * 0.82), Vector3(0.0, body_y + 0.028, 0.0), Vector3.ZERO, true)

		# Sloped front/rear anti-collision bumper skirts + neon team light strips
		for sz_v in [-1.0, 1.0]:
			var sz: float = float(sz_v)
			chassis_batch.add_box("gunmetal", gunmetal_mat, Vector3(deck_w * 0.70, 0.036, 0.036), Vector3(0.0, body_y - 0.004, sz * (deck_l * 0.50)), Vector3(sz * deg_to_rad(-18.0), 0.0, 0.0), false)
			chassis_batch.add_box("accent", accent_mat, Vector3(deck_w * 0.58, 0.011, 0.013), Vector3(0.0, body_y + 0.020, sz * (deck_l * 0.44)), Vector3.ZERO, false)
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			chassis_batch.add_box("dark", dark_mat, Vector3(0.034, 0.044, deck_l * 0.56), Vector3(sx * (deck_w * 0.48), body_y + 0.004, 0.0), Vector3.ZERO, false)
			chassis_batch.add_box("accent", accent_mat, Vector3(0.011, 0.013, deck_l * 0.46), Vector3(sx * (deck_w * 0.508), body_y + 0.024, 0.0), Vector3.ZERO, false)

		# Top power distribution / referee UWB module
		chassis_batch.add_box("dark", dark_mat, Vector3(0.145, 0.026, 0.165), Vector3(0.0, body_y + 0.056, 0.04), Vector3.ZERO, false)
		if is_sentry:
			# Sentry sloped reactive side armor skirts + 500-round rotary drum hopper with glowing status ring
			for sx_v in [-1.0, 1.0]:
				var sx: float = float(sx_v)
				chassis_batch.add_box("hull", hull_mat, Vector3(0.048, 0.056, deck_l * 0.72), Vector3(sx * (deck_w * 0.44), body_y + 0.034, 0.0), Vector3(0.0, 0.0, sx * deg_to_rad(14.0)), true)
			chassis_batch.add_cyl("gunmetal", gunmetal_mat, 0.074, 0.078, 0.070, Vector3(0.0, body_y + 0.074, l * 0.24), Vector3.ZERO, true)
			chassis_batch.add_cyl("alloy", alloy_mat, 0.078, 0.078, 0.012, Vector3(0.0, body_y + 0.098, l * 0.24), Vector3.ZERO, false)
			chassis_batch.add_cyl("accent", accent_mat, 0.054, 0.054, 0.014, Vector3(0.0, body_y + 0.110, l * 0.24), Vector3.ZERO, false)
		else:
			# Tunnel infantry exposed CNC supercap bank
			for ci in range(3):
				chassis_batch.add_cyl("alloy", alloy_mat, 0.015, 0.015, 0.098, Vector3(-0.038 + float(ci) * 0.038, body_y + 0.064, l * 0.20), Vector3(PI * 0.5, 0.0, 0.0), false)
				chassis_batch.add_cyl("copper", copper_mat, 0.016, 0.016, 0.016, Vector3(-0.038 + float(ci) * 0.038, body_y + 0.064, l * 0.23), Vector3(PI * 0.5, 0.0, 0.0), false)

		# 4 Independent Swerve-Drive Wheel Modules (Steering turret + fender arch + real rotating wheel node!)
		var wheel_r := 0.066 if is_sentry else 0.060
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			for sz_v in [-1.0, 1.0]:
				var sz: float = float(sz_v)
				var wp := Vector3(sx * (w * 0.43), wheel_r, sz * (l * 0.31))
				chassis_batch.add_cyl("gunmetal", gunmetal_mat, 0.028, 0.031, 0.046, Vector3(wp.x * 0.88, wheel_r + 0.068, wp.z), Vector3.ZERO, false)
				chassis_batch.add_cyl("alloy", alloy_mat, 0.030, 0.030, 0.010, Vector3(wp.x * 0.88, wheel_r + 0.092, wp.z), Vector3.ZERO, false)
				chassis_batch.add_box("hull", hull_mat, Vector3(0.060, 0.014, 0.132), Vector3(wp.x, wheel_r + 0.070, wp.z), Vector3.ZERO, false)
				chassis_batch.add_box("carbon", carbon_mat, Vector3(0.060, 0.044, 0.015), Vector3(wp.x, wheel_r + 0.046, wp.z + sz * 0.064), Vector3.ZERO, false)
				var sw_wheel := _build_wheel_assembly(chassis_visual, wp, wheel_r, 0.048, tire_mat, alloy_mat, copper_mat, carbon_mat)
				sw_wheel.set_meta("wheel_r", wheel_r)
				wheel_nodes.append(sw_wheel)

	# 3. Four 1:1 Official RM Armor Modules mounted on rigid CNC brackets (strict Daedalus geometry preserved!)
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
		chassis_batch.add_box("alloy", alloy_mat, Vector3(0.046, 0.028, 0.046), b_pos, Vector3.ZERO, false)

		var plate := build_official_armor_plate(team, glyph, robot.robot_id, "robot", int(ac["idx"]), false)
		plate.position = ac["pos"]
		plate.rotation = Vector3(deg_to_rad(-ARMOR_TILT_DEG), float(ac["yaw"]), 0.0)
		chassis_visual.add_child(plate)
		armor_plates.append(plate)

	chassis_batch.flush(chassis_visual)

	# 4. High-Detail Independent Gimbal (Roll-Fold Hinge for Tunnel Cars, Dual Flywheels, Coaxial Cam, Sentry Spinning LiDAR)
	var gimbal_yaw_node := Node3D.new()
	gimbal_yaw_node.name = "GimbalYaw"
	gimbal_yaw_node.position.y = h - 0.042
	robot.add_child(gimbal_yaw_node)

	var yaw_batch := MeshBatcher.new()
	yaw_batch.add_cyl("gunmetal", gunmetal_mat, 0.066, 0.074, 0.034, Vector3(0.0, -0.022, 0.0), Vector3.ZERO, false)
	yaw_batch.add_cyl("alloy", alloy_mat, 0.056, 0.056, 0.012, Vector3(0.0, -0.004, 0.0), Vector3.ZERO, false)
	if not is_leg:
		# Visible lateral Roll-Fold Actuator Drum & L-Bracket on tunnel infantry & sentry
		yaw_batch.add_cyl("alloy", alloy_mat, 0.026, 0.026, 0.090, Vector3(0.056, -0.022, 0.0), Vector3(PI * 0.5, 0.0, 0.0), true)
		yaw_batch.add_cyl("copper", copper_mat, 0.029, 0.029, 0.022, Vector3(0.056, -0.022, -0.032), Vector3(PI * 0.5, 0.0, 0.0), false)
		yaw_batch.add_box("gunmetal", gunmetal_mat, Vector3(0.022, 0.052, 0.050), Vector3(0.056, 0.008, 0.0), Vector3.ZERO, false)
	var arm_x := 0.082 if is_sentry else 0.072
	for sx_v in [-1.0, 1.0]:
		var sx: float = float(sx_v)
		yaw_batch.add_box("alloy", alloy_mat, Vector3(0.018, 0.074, 0.048), Vector3(sx * arm_x, 0.018, 0.0), Vector3.ZERO, true)
		yaw_batch.add_cyl("gunmetal", gunmetal_mat, 0.025, 0.025, 0.020, Vector3(sx * (arm_x + 0.010), 0.030, 0.0), Vector3(0.0, 0.0, PI * 0.5), false)
		yaw_batch.add_cyl("copper", copper_mat, 0.016, 0.016, 0.024, Vector3(sx * (arm_x + 0.011), 0.030, 0.0), Vector3(0.0, 0.0, PI * 0.5), false)
	yaw_batch.flush(gimbal_yaw_node)

	var gimbal_pitch_node := Node3D.new()
	gimbal_pitch_node.name = "GimbalPitch"
	gimbal_pitch_node.position.y = 0.030
	gimbal_yaw_node.add_child(gimbal_pitch_node)

	# Visual recoil carrier inside gimbal_pitch_node (so recoil kick never perturbs AimCamAnchor or true ballistic aim!)
	var barrel_visual := Node3D.new()
	barrel_visual.name = "BarrelVisual"
	gimbal_pitch_node.add_child(barrel_visual)

	var pitch_batch := MeshBatcher.new()
	var rec_w := 0.132 if is_sentry else 0.112
	pitch_batch.add_box("hull", hull_mat, Vector3(rec_w, 0.056, 0.155), Vector3(0.0, 0.0, -0.005), Vector3.ZERO, true)
	pitch_batch.add_box("gunmetal", gunmetal_mat, Vector3(rec_w * 0.88, 0.020, 0.170), Vector3(0.0, 0.030, -0.010), Vector3.ZERO, false)
	var fw_r := 0.038 if is_sentry else 0.033
	for sx_v in [-1.0, 1.0]:
		var sx: float = float(sx_v)
		pitch_batch.add_cyl("gunmetal", gunmetal_mat, fw_r, fw_r, 0.034, Vector3(sx * (fw_r + 0.010), 0.0, -0.095), Vector3.ZERO, true)
		pitch_batch.add_cyl("copper", copper_mat, fw_r * 0.54, fw_r * 0.54, 0.038, Vector3(sx * (fw_r + 0.010), 0.0, -0.095), Vector3.ZERO, false)

	var barrel_len := 0.36 if is_sentry else 0.33
	pitch_batch.add_cyl("gunmetal", gunmetal_mat, 0.013, 0.015, barrel_len, Vector3(0.0, 0.0, -0.22), Vector3(PI * 0.5, 0.0, 0.0), true)
	pitch_batch.add_box("carbon", carbon_mat, Vector3(0.036, 0.028, 0.140), Vector3(0.0, -0.002, -0.170), Vector3.ZERO, false)
	pitch_batch.add_box("accent", accent_mat, Vector3(0.038, 0.006, 0.120), Vector3(0.0, 0.011, -0.170), Vector3.ZERO, false)
	pitch_batch.add_cyl("dark", dark_mat, 0.020, 0.018, 0.038, Vector3(0.0, 0.0, -0.385), Vector3(PI * 0.5, 0.0, 0.0), false)

	if is_sentry:
		for fi in range(4):
			pitch_batch.add_cyl("alloy", alloy_mat, 0.023, 0.023, 0.007, Vector3(0.0, 0.0, -0.25 - float(fi) * 0.028), Vector3(PI * 0.5, 0.0, 0.0), false)
		# Livox MID-360 3D LiDAR base & cap + spinning cyan scanner rotor
		pitch_batch.add_cyl("gunmetal", gunmetal_mat, 0.040, 0.045, 0.026, Vector3(0.0, 0.056, 0.022), Vector3.ZERO, true)
		pitch_batch.add_cyl("alloy", alloy_mat, 0.035, 0.039, 0.014, Vector3(0.0, 0.094, 0.022), Vector3.ZERO, true)
		for sx_v in [-1.0, 1.0]:
			var sx: float = float(sx_v)
			pitch_batch.add_box("dark", dark_mat, Vector3(0.034, 0.030, 0.046), Vector3(sx * 0.034, 0.048, -0.065), Vector3.ZERO, false)
			pitch_batch.add_cyl("lens", lens_mat, 0.011, 0.013, 0.018, Vector3(sx * 0.034, 0.048, -0.093), Vector3(PI * 0.5, 0.0, 0.0), false)

		lidar_rotor = Node3D.new()
		lidar_rotor.position = Vector3(0.0, 0.078, 0.022)
		barrel_visual.add_child(lidar_rotor)
		var lrb := MeshBatcher.new()
		lrb.add_cyl("lidar_ring", lidar_mat, 0.037, 0.039, 0.020, Vector3.ZERO, Vector3.ZERO, false, 12)
		lrb.add_box("alloy", alloy_mat, Vector3(0.078, 0.018, 0.008), Vector3.ZERO, Vector3.ZERO, false)
		lrb.flush(lidar_rotor)
	else:
		# Infantry coaxial vision camera set slightly back so FPV camera at z=-0.115 sees a clean sleek barrel sightline!
		pitch_batch.add_box("dark", dark_mat, Vector3(0.042, 0.032, 0.052), Vector3(0.0, 0.048, -0.048), Vector3.ZERO, false)
		pitch_batch.add_cyl("alloy", alloy_mat, 0.015, 0.017, 0.018, Vector3(0.0, 0.048, -0.078), Vector3(PI * 0.5, 0.0, 0.0), false)
		pitch_batch.add_cyl("lens", lens_mat, 0.011, 0.011, 0.008, Vector3(0.0, 0.048, -0.089), Vector3(PI * 0.5, 0.0, 0.0), false)
		pitch_batch.add_box("dark", dark_mat, Vector3(0.076, 0.044, 0.068), Vector3(0.0, 0.014, 0.096), Vector3.ZERO, false)
	pitch_batch.flush(barrel_visual)

	var muzzle_node := Node3D.new()
	muzzle_node.name = "Muzzle"
	muzzle_node.position = Vector3(0.0, 0.0, -0.40)
	gimbal_pitch_node.add_child(muzzle_node)

	# Pre-allocated MuzzleFlash MeshInstance3D (zero per-shot node allocation!)
	var muzzle_flash := MeshInstance3D.new()
	muzzle_flash.name = "MuzzleFlash"
	if DisplayServer.get_name() != "headless":
		muzzle_flash.mesh = _get_muzzle_flash_mesh()
		muzzle_flash.material_override = flash_mat
	muzzle_flash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	muzzle_flash.position = Vector3(0.0, 0.0, -0.41)
	muzzle_flash.visible = false
	barrel_visual.add_child(muzzle_flash)

	return {
		"chassis_visual": chassis_visual,
		"leg_struts": leg_struts,
		"wheel_nodes": wheel_nodes,
		"armor_plates": armor_plates,
		"gimbal_yaw_node": gimbal_yaw_node,
		"gimbal_pitch_node": gimbal_pitch_node,
		"barrel_visual": barrel_visual,
		"muzzle_node": muzzle_node,
		"muzzle_flash": muzzle_flash,
		"lidar_rotor": lidar_rotor,
		"accent_col": accent_col,
	}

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
		m.roughness = 0.22
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]

static func _get_cached_unshaded(key: String, col: Color) -> StandardMaterial3D:
	if not _armor_mat_cache.has(key):
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.albedo_color = col
		_armor_mat_cache[key] = m
	return _armor_mat_cache[key]
