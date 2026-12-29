extends Node3D
## RMUC 2027 field assembly. Geometry and plan view share one procedural model.
const Terrain = preload("res://scripts/arena_terrain.gd")
const Centerpiece = preload("res://scripts/arena_centerpiece.gd")
const RobotMesh = preload("res://scripts/robot_mesh_builder.gd")

const OUTPOST_ROTATION_SPEED := 0.8 * PI # Official RMUC / Daedalus 0.8*PI rad/s (2.513 rad/s)
const OUTPOST_ARMOR_RADIUS := 0.2765     # Official RMUC / Daedalus OUTPOST.glb rotor radius (276.5 mm)

var outposts: Dictionary = {}
var bases: Dictionary = {}
var zone_rings: Dictionary = {}
var rune_pads: Dictionary = {}
var rune_rotor: Node3D = null
var node_debug_root: Node3D
var show_node_debug := false
var _pulse_t: float = 0.0

func _ready() -> void:
	build_arena()

func _process(delta: float) -> void:
	_pulse_t += delta
	for site_team in outposts.keys():
		var info: Dictionary = outposts[site_team]
		var rotor: Node3D = info.get("rotor")
		var ts: Dictionary = MatchRules.team_state.get(site_team, {})
		var alive := float(ts.get("outpost_hp", 1000.0)) > 0.0
		var cur_owner: String = str(ts.get("outpost_owner", site_team))
		if is_instance_valid(rotor) and alive:
			var dir := -1.0 if cur_owner == "red" else 1.0
			rotor.rotate_y(dir * OUTPOST_ROTATION_SPEED * delta)
		var prev_owner: String = str(info.get("_vis_owner", ""))
		var prev_alive: bool = bool(info.get("_vis_alive", true))
		if cur_owner != prev_owner or alive != prev_alive:
			info["_vis_owner"] = cur_owner
			info["_vis_alive"] = alive
			var col := Color(1.0, 0.18, 0.20) if cur_owner == "red" else Color(0.16, 0.58, 1.0)
			var off_mat := _make_mat(Color(0.18, 0.21, 0.26), 0.72, 0.24)
			var on_mat := _make_emissive_mat(col, 1.15)
			var beacon: MeshInstance3D = info.get("beacon")
			if is_instance_valid(beacon):
				beacon.visible = true
				beacon.material_override = on_mat if alive else off_mat
			for strip_mi in info.get("strips", []):
				if is_instance_valid(strip_mi):
					strip_mi.material_override = on_mat if alive else off_mat
			for p in info.get("plates", []):
				RobotMesh.set_armor_plate_team(p, cur_owner, alive)

	# Sync Base lower armor shield petals (smooth mechanical fold!) & plates with base_armor_open OR 30s dart temp exposure
	for b_team in bases.keys():
		var binfo: Dictionary = bases[b_team]
		var bts: Dictionary = MatchRules.team_state.get(b_team, {})
		var armor_open := bool(bts.get("base_armor_open", false)) or float(bts.get("base_armor_temp_open_s", 0.0)) > 0.0
		var target_petal_rx := deg_to_rad(74.0) if armor_open else deg_to_rad(-14.0)
		for pivot in binfo.get("petals", []):
			if is_instance_valid(pivot):
				pivot.rotation.x = lerpf(pivot.rotation.x, target_petal_rx, minf(1.0, delta * 9.5))
		var prev_open := bool(binfo.get("_vis_armor_open", not armor_open))
		if armor_open != prev_open:
			binfo["_vis_armor_open"] = armor_open
			for p in binfo.get("plates", []):
				if is_instance_valid(p):
					p.visible = armor_open
					RobotMesh.set_armor_plate_team(p, b_team, armor_open)
			var b_ring: MeshInstance3D = binfo.get("ring")
			if is_instance_valid(b_ring):
				var bcol := Color(1.0, 0.18, 0.20) if b_team == "red" else Color(0.16, 0.58, 1.0)
				b_ring.material_override = _make_emissive_mat(bcol, 1.35 if armor_open else 0.55)

	# Live 3D Territory & Fortress Zone Rings (reflect ownership & flash amber when contested/capturing!)
	for z_key in zone_rings.keys():
		var zinfo: Dictionary = zone_rings[z_key]
		var ring_mi: MeshInstance3D = zinfo.get("mesh")
		var rmat: StandardMaterial3D = zinfo.get("mat")
		if not is_instance_valid(ring_mi) or rmat == null:
			continue
		var tid: String = str(zinfo.get("tid", ""))
		var ter: Dictionary = MatchRules.territories.get(tid, {})
		var owner: String = str(ter.get("owner", "red"))
		var contested: bool = bool(ter.get("contested", false))
		var cap_prog: float = float(ter.get("progress", 0.0))
		var base_col := Color(1.0, 0.22, 0.26) if owner == "red" else Color(0.20, 0.62, 1.0)
		var energy := 0.75
		if contested or cap_prog > 0.1:
			var pulse := 0.5 + 0.5 * sin(_pulse_t * 7.5)
			base_col = base_col.lerp(Color(1.0, 0.76, 0.22), 0.65 + 0.35 * pulse)
			energy = 1.05 + 0.55 * pulse
		rmat.albedo_color = Color(base_col, 0.85)
		rmat.emission = base_col
		rmat.emission_energy_multiplier = energy

	if is_instance_valid(rune_rotor):
		var any_large := false
		for tk in ["red", "blue"]:
			var rs: Dictionary = MatchRules.rune_state.get(tk, {})
			if str(rs.get("window_type", "")) == "large" or str(rs.get("buff_type", "")) == "large":
				any_large = true
			var bmat: StandardMaterial3D = rune_rotor.get_meta("red_mat" if tk == "red" else "blue_mat", null)
			var open_now: bool = MatchRules.is_rune_window_open(tk)
			var buff_rem: float = float(rs.get("buff_remaining_s", 0.0))
			var lit_count: int = int(rs.get("lit_count", 0))
			if bmat != null:
				if buff_rem > 0.0:
					bmat.emission_energy_multiplier = 2.6
				elif open_now:
					bmat.emission_energy_multiplier = 0.85 + 0.45 * (0.5 + 0.5 * sin(_pulse_t * 4.5))
				else:
					bmat.emission_energy_multiplier = 0.25

			# Official RMUC pure Red/Blue blade illumination (NEVER white/yellow blowout!):
			# - Active waiting blade: pulsing pure Red/Blue flow bar + hollow target ring
			# - Already hit blade: steady pure Red/Blue
			# - Unlit blade / window closed: dark off
			var blades: Array = rune_rotor.get_meta("red_blades" if tk == "red" else "blue_blades", [])
			var lit_blades: Array = rs.get("lit_blades", [])
			var active_b: int = int(rs.get("active_blade", -1))
			var base_c := Color("ff1822") if tk == "red" else Color("1278ff")
			var off_c := Color(0.09, 0.10, 0.13)
			for binfo in blades:
				var bi: int = int(binfo.get("idx", -1))
				var bm: StandardMaterial3D = binfo.get("mat", null)
				if bm == null:
					continue
				if buff_rem > 0.0:
					bm.albedo_color = base_c
					bm.emission = base_c
					bm.emission_energy_multiplier = 1.75
				elif open_now and bi == active_b:
					var fl := 0.5 + 0.5 * sin(_pulse_t * 10.0)
					bm.albedo_color = base_c
					bm.emission = base_c
					bm.emission_energy_multiplier = 1.35 + 0.75 * fl
				elif open_now and lit_blades.has(bi):
					bm.albedo_color = base_c
					bm.emission = base_c
					bm.emission_energy_multiplier = 1.50
				else:
					bm.albedo_color = off_c
					bm.emission = off_c
					bm.emission_energy_multiplier = 0.0

			if rune_pads.has(tk):
				var pmat: StandardMaterial3D = rune_pads[tk].get("mat")
				if pmat != null:
					if buff_rem > 0.0:
						pmat.emission_energy_multiplier = 1.8
					elif lit_count > 0 or str(rs.get("activating_robot", "")) != "":
						pmat.emission_energy_multiplier = 1.5 + 1.0 * (0.5 + 0.5 * sin(_pulse_t * 12.0))
					elif open_now:
						pmat.emission_energy_multiplier = 0.85 + 0.55 * (0.5 + 0.5 * sin(_pulse_t * 4.5))
					else:
						pmat.emission_energy_multiplier = 0.25
		# Official RMUC speed curves: Small Rune = 1.047 rad/s (10 RPM), Large Rune = 0.785*sin(1.884*t) + 1.305 rad/s!
		var omega := (0.785 * sin(1.884 * _pulse_t) + 1.305) if any_large else 1.047
		MatchRules.rune_rotor_omega = omega
		rune_rotor.rotate_z(omega * delta)

func toggle_node_debug() -> void:
	show_node_debug = not show_node_debug
	if is_instance_valid(node_debug_root):
		node_debug_root.visible = show_node_debug

func build_arena() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var nav_region := NavigationRegion3D.new()
	nav_region.name = "ArenaNavRegion"
	add_child(nav_region)
	var geo := Node3D.new()
	geo.name = "Geometry"
	nav_region.add_child(geo)
	var terrain := Terrain.new()
	terrain.build(geo)
	set_meta("map_shapes", terrain.shapes)
	if DisplayServer.get_name() != "headless":
		preload("res://scripts/venue.gd").new().build(geo)
	rune_rotor = Centerpiece.new().build(geo)
	if is_instance_valid(rune_rotor):
		MatchRules.register_rune_mechanism(rune_rotor)
	for team in ["red", "blue"]:
		var prefix := "R_" if team == "red" else "B_"
		_build_outpost(geo, team, GameConfig.get_node_godot_pos(prefix+"OUTPOST") + Vector3.UP*0.05)
		_build_base(geo, team, GameConfig.get_node_godot_pos(prefix+"BASE") + Vector3.UP*0.09)
	if DisplayServer.get_name() != "headless":
		_build_territory_zone_rings(geo)
	_build_central_highland_solid_core(geo)
	_build_tunnel_cliff_guardrails(geo)
	_build_tech_core_nav_exclusion(geo)
	_build_node_debug_overlay()

	# Retain the 250 mm soffits and 200 mm steps through rasterization.
	# agent_max_climb = 0.045 (< 50mm highland curb) + geometry_collision_mask = 1|16|32 ensures
	# Layer-1 wheeled/tunnel NavMesh never steps off highland curbs or into Tech Core forbidden zone!
	var nav_mesh := NavigationMesh.new()
	nav_mesh.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	nav_mesh.geometry_collision_mask = 1 | 16 | 32
	nav_mesh.cell_size = 0.05
	nav_mesh.cell_height = 0.025
	nav_mesh.agent_radius = 0.25
	nav_mesh.agent_height = 0.225
	nav_mesh.agent_max_climb = 0.025
	nav_mesh.agent_max_slope = 28.0
	nav_mesh.region_min_size = 1.0
	var map := get_world_3d().navigation_map
	NavigationServer3D.map_set_cell_size(map, nav_mesh.cell_size)
	NavigationServer3D.map_set_cell_height(map, nav_mesh.cell_height)
	nav_region.navigation_mesh = nav_mesh
	nav_region.bake_navigation_mesh(false)
	_build_wheel_leg_jump_links(nav_region)

func _build_outpost(parent: Node3D, team: String, pos: Vector3) -> void:
	## 1:1 Official RoboMaster Outpost Tower (matched to Daedalus OUTPOST.glb):
	##   - Armored titanium-slate octagonal base + brushed-steel structural ribs + tapered mast (height 1.38m)
	##   - 3-spoke rotor hub at y = 0.96m, radius = 0.2765m, speed = 0.8*PI rad/s (Red CW / Blue CCW)
	##   - 3 official 1:1 Outpost small armor modules (15 deg downward tilt preserved!)
	var root := Node3D.new()
	root.name = "Outpost_" + team
	root.position = pos
	parent.add_child(root)

	var col := Color(1.0, 0.18, 0.20) if team == "red" else Color(0.16, 0.58, 1.0)
	var dark_steel := _make_mat(Color("2f3946"), 0.42, 0.30)
	var mast_steel := _make_mat(Color("455364"), 0.35, 0.36)
	var trim_alloy := _make_mat(Color("7d8b99"), 0.28, 0.42)
	var glow_mat := _make_emissive_mat(col, 1.15)

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = 0.22
	cyl.height = 1.38
	cs.shape = cyl
	cs.position.y = 0.69
	body.add_child(cs)

	# 1. Lower armored octagonal skirt + brushed alloy corner ribs + chamfered slip-ring collar + central pylon
	var skirt := MeshInstance3D.new()
	var sm := CylinderMesh.new()
	sm.radial_segments = 8
	sm.rings = 1
	sm.top_radius = 0.26
	sm.bottom_radius = 0.36
	sm.height = 0.56
	skirt.mesh = sm
	skirt.position.y = 0.28
	skirt.material_override = dark_steel
	body.add_child(skirt)

	var strips: Array = []
	for ri in range(4):
		var r_ang := float(ri) * PI * 0.5 + PI * 0.25
		var rib := MeshInstance3D.new()
		var rbm := BoxMesh.new()
		rbm.size = Vector3(0.036, 0.54, 0.045)
		rib.mesh = rbm
		rib.position = Vector3(cos(r_ang) * 0.305, 0.29, sin(r_ang) * 0.305)
		rib.rotation = Vector3(deg_to_rad(-10.0), PI * 0.5 - r_ang, 0.0)
		rib.material_override = trim_alloy
		body.add_child(rib)

		var led_strip := MeshInstance3D.new()
		var lsm := BoxMesh.new()
		lsm.size = Vector3(0.016, 0.44, 0.014)
		led_strip.mesh = lsm
		led_strip.position = Vector3(cos(r_ang + PI * 0.25) * 0.308, 0.30, sin(r_ang + PI * 0.25) * 0.308)
		led_strip.rotation = Vector3(deg_to_rad(-10.0), PI * 0.5 - (r_ang + PI * 0.25), 0.0)
		led_strip.material_override = glow_mat
		led_strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		body.add_child(led_strip)
		strips.append(led_strip)

	var collar := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.radial_segments = 12
	cm.rings = 1
	cm.top_radius = 0.205
	cm.bottom_radius = 0.265
	cm.height = 0.14
	collar.mesh = cm
	collar.position.y = 0.63
	collar.material_override = trim_alloy
	body.add_child(collar)

	var mast := MeshInstance3D.new()
	var mm := CylinderMesh.new()
	mm.radial_segments = 16
	mm.rings = 1
	mm.top_radius = 0.145
	mm.bottom_radius = 0.175
	mm.height = 0.72
	mast.mesh = mm
	mast.position.y = 1.02
	mast.material_override = mast_steel
	body.add_child(mast)
	root.add_child(body)

	# 2. 3-Arm Rotating Outpost Armor Assembly (r = 0.2765m, 15-deg downward tilt)
	var rotor := Node3D.new()
	rotor.name = "ArmorRotor"
	rotor.position.y = 0.96
	root.add_child(rotor)
	var hub := MeshInstance3D.new()
	var hm := CylinderMesh.new()
	hm.radial_segments = 16
	hm.rings = 1
	hm.top_radius = 0.180
	hm.bottom_radius = 0.180
	hm.height = 0.145
	hub.mesh = hm
	hub.material_override = dark_steel
	hub.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rotor.add_child(hub)

	var hub_trim := MeshInstance3D.new()
	var htm := CylinderMesh.new()
	htm.radial_segments = 16
	htm.top_radius = 0.185
	htm.bottom_radius = 0.185
	htm.height = 0.022
	hub_trim.mesh = htm
	hub_trim.material_override = trim_alloy
	hub_trim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rotor.add_child(hub_trim)

	var plates: Array = []
	for i in range(3):
		var angle := i * TAU / 3.0
		var spoke := MeshInstance3D.new()
		var spm := BoxMesh.new()
		spm.size = Vector3(0.058, 0.070, OUTPOST_ARMOR_RADIUS * 0.92)
		spoke.mesh = spm
		spoke.position = Vector3(cos(angle) * OUTPOST_ARMOR_RADIUS * 0.46, 0.0, sin(angle) * OUTPOST_ARMOR_RADIUS * 0.46)
		spoke.rotation.y = PI * 0.5 - angle
		spoke.material_override = trim_alloy
		spoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		rotor.add_child(spoke)

		var armor := RobotMesh.build_official_armor_plate(team, "outpost", team + "_outpost", "outpost", i, false)
		armor.position = Vector3(cos(angle) * OUTPOST_ARMOR_RADIUS, 0.0, sin(angle) * OUTPOST_ARMOR_RADIUS)
		armor.rotation = Vector3(deg_to_rad(15.0), PI * 0.5 - angle, 0.0)
		rotor.add_child(armor)
		plates.append(armor)

	# 3. Top team beacon ring & armored dome cap
	var top_ring := MeshInstance3D.new()
	var tm := CylinderMesh.new()
	tm.radial_segments = 16
	tm.rings = 1
	tm.top_radius = 0.225
	tm.bottom_radius = 0.245
	tm.height = 0.070
	top_ring.mesh = tm
	top_ring.position.y = 1.38
	top_ring.material_override = glow_mat
	root.add_child(top_ring)
	_cap(root, 0.255, 1.43, 0.045, 8)
	_cap(root, 0.165, 1.48, 0.040, 8)
	_cap(root, 0.385, 0.05, 0.07, 8)
	outposts[team] = {"root": root, "rotor": rotor, "plates": plates, "beacon": top_ring, "strips": strips}
	MatchRules.outposts[team] = outposts[team]

func _build_base(parent: Node3D, team: String, pos: Vector3) -> void:
	## Authentic RMUC 2027 Hexagonal Armored Energy Tower Base (batched for zero FPS cost):
	## - Stepped dark-carbon hexagonal plinth + 6 titanium structural buttress columns
	## - 3 lower recessed large armor bays + articulated blast-shield petals (fold 74 deg open on breach/dart!)
	## - Open mid energy core chamber with glowing hexagonal crystal column & 6 steel cage ribs
	## - Cantilevered hexagonal upper canopy + 3 angled wing fins + top RMUC green dart-guidance beacon!
	var root := Node3D.new()
	root.name = "Base_" + team
	root.position = pos
	parent.add_child(root)

	var col := Color("ff1e28") if team == "red" else Color("1876ff")
	var dark_hull := _make_mat(Color("1c222b"), 0.48, 0.24)
	var shroud_mat := _make_mat(Color("2b3440"), 0.38, 0.38)
	var alloy_trim := _make_mat(Color("9aa8b8"), 0.26, 0.58)
	var glow_mat := _make_emissive_mat(col, 0.85)
	var accent_strip_mat := _make_emissive_mat(col, 1.45)
	var dart_green_mat := _make_emissive_mat(Color("1ef268"), 1.65)

	# 1. Core physics collider (Layer 1) + robot-only anti-climb barrier (Layer 32)
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = 0.66
	cyl.height = 1.28
	cs.shape = cyl
	cs.position.y = 0.64
	body.add_child(cs)
	root.add_child(body)

	var base_barrier := StaticBody3D.new()
	base_barrier.name = "BaseAntiClimbBarrier"
	base_barrier.collision_layer = 32
	base_barrier.collision_mask = 0
	var bb_cs := CollisionShape3D.new()
	var bb_cyl := CylinderShape3D.new()
	bb_cyl.radius = 1.02
	bb_cyl.height = 2.40
	bb_cs.shape = bb_cyl
	bb_cs.position.y = 1.15
	base_barrier.add_child(bb_cs)
	root.add_child(base_barrier)

	# 2. Batched Multi-Tier Architectural Tower Meshes (dark carbon, gunmetal shroud, brushed alloy, LED accents)
	if DisplayServer.get_name() != "headless":
		var st_dark := SurfaceTool.new(); st_dark.begin(Mesh.PRIMITIVE_TRIANGLES)
		var st_shroud := SurfaceTool.new(); st_shroud.begin(Mesh.PRIMITIVE_TRIANGLES)
		var st_alloy := SurfaceTool.new(); st_alloy.begin(Mesh.PRIMITIVE_TRIANGLES)
		var st_led := SurfaceTool.new(); st_led.begin(Mesh.PRIMITIVE_TRIANGLES)
		var st_green := SurfaceTool.new(); st_green.begin(Mesh.PRIMITIVE_TRIANGLES)

		var add_cyl := func(st: SurfaceTool, rt: float, rb: float, h: float, segs: int, p: Vector3, r: Vector3 = Vector3.ZERO) -> void:
			var m := CylinderMesh.new()
			m.top_radius = rt; m.bottom_radius = rb; m.height = h; m.radial_segments = segs; m.rings = 1
			st.append_from(m, 0, Transform3D(Basis.from_euler(r), p))
		var add_box := func(st: SurfaceTool, sz: Vector3, p: Vector3, r: Vector3 = Vector3.ZERO) -> void:
			var m := BoxMesh.new(); m.size = sz
			st.append_from(m, 0, Transform3D(Basis.from_euler(r), p))

		# Stepped hexagonal base plinth + CNC beveled skirt collar
		add_cyl.call(st_dark, 0.78, 0.86, 0.14, 6, Vector3(0.0, 0.07, 0.0))
		add_cyl.call(st_alloy, 0.74, 0.79, 0.05, 6, Vector3(0.0, 0.16, 0.0))
		# Lower armored hexagonal core (y=0.18..0.72)
		add_cyl.call(st_shroud, 0.56, 0.68, 0.54, 6, Vector3(0.0, 0.45, 0.0))
		# Mid armored waist deck separating lower armor bays from upper energy core chamber
		add_cyl.call(st_dark, 0.64, 0.60, 0.08, 6, Vector3(0.0, 0.74, 0.0))
		add_cyl.call(st_alloy, 0.66, 0.66, 0.025, 6, Vector3(0.0, 0.78, 0.0))
		# Glowing central energy core crystal column (y=0.78..1.08) + 6 steel protective cage ribs
		add_cyl.call(st_led, 0.30, 0.34, 0.30, 6, Vector3(0.0, 0.93, 0.0))
		for ci in range(6):
			var a := float(ci) * TAU / 6.0 + PI / 6.0
			var rib_rot := Vector3(0.0, -a, 0.0)
			# Lower corner buttress pillars + glowing vertical energy slits on the 3 non-armor faces
			add_box.call(st_dark, Vector3(0.11, 0.58, 0.14), Vector3(cos(a) * 0.64, 0.45, sin(a) * 0.64), Vector3(0.0, PI * 0.5 - a, 0.0))
			add_box.call(st_alloy, Vector3(0.036, 0.54, 0.15), Vector3(cos(a) * 0.65, 0.45, sin(a) * 0.65), Vector3(0.0, PI * 0.5 - a, 0.0))
			# Upper energy chamber cage struts
			add_box.call(st_shroud, Vector3(0.055, 0.34, 0.075), Vector3(cos(a) * 0.46, 0.94, sin(a) * 0.46), rib_rot)
			if ci % 2 == 1:
				var mid_a := float(ci) * TAU / 6.0
				add_box.call(st_led, Vector3(0.024, 0.42, 0.018), Vector3(cos(mid_a) * 0.65, 0.46, sin(mid_a) * 0.65), Vector3(deg_to_rad(-12.0), PI * 0.5 - mid_a, 0.0))
		# Cantilevered RMUC upper hexagonal canopy/crown (y=1.08..1.30) + 3 sloped armor wings
		add_cyl.call(st_dark, 0.56, 0.74, 0.14, 6, Vector3(0.0, 1.15, 0.0))
		add_cyl.call(st_shroud, 0.38, 0.54, 0.10, 6, Vector3(0.0, 1.26, 0.0))
		add_cyl.call(st_alloy, 0.40, 0.42, 0.026, 6, Vector3(0.0, 1.31, 0.0))
		for wi in range(3):
			var wa := float(wi) * TAU / 3.0 + PI / 3.0
			var w_yaw := PI * 0.5 - wa
			add_box.call(st_shroud, Vector3(0.46, 0.06, 0.24), Vector3(cos(wa) * 0.66, 1.14, sin(wa) * 0.66), Vector3(deg_to_rad(22.0), w_yaw, 0.0))
			add_box.call(st_alloy, Vector3(0.48, 0.022, 0.04), Vector3(cos(wa) * 0.76, 1.10, sin(wa) * 0.76), Vector3(deg_to_rad(22.0), w_yaw, 0.0))
		# Official RMUC top aerial Dart-guidance green optical beacon ring (y=1.35m)
		add_cyl.call(st_dark, 0.22, 0.26, 0.05, 8, Vector3(0.0, 1.34, 0.0))
		add_cyl.call(st_green, 0.17, 0.17, 0.024, 16, Vector3(0.0, 1.372, 0.0))

		for pair in [[st_dark, dark_hull, true], [st_shroud, shroud_mat, true], [st_alloy, alloy_trim, false], [st_led, accent_strip_mat, false], [st_green, dart_green_mat, false]]:
			var mi_b := MeshInstance3D.new()
			mi_b.mesh = (pair[0] as SurfaceTool).commit()
			mi_b.material_override = pair[1]
			if not bool(pair[2]):
				mi_b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(mi_b)

	# 3. Lower 3 Large Base Armor Bays + Articulated Mechanical Blast-Shield Petals (fold open 74 deg on breach/dart!)
	var base_plates: Array = []
	var shield_petals: Array = []
	var petal_mat := _make_mat(Color("262e39"), 0.36, 0.42)
	for i in range(3):
		var angle := i * TAU / 3.0
		var bay_yaw := PI * 0.5 - angle

		# Recessed armored bay housing connecting core flush to armor plate at r=0.73m
		var bay_mi := MeshInstance3D.new()
		var bay_bm := BoxMesh.new()
		bay_bm.size = Vector3(0.42, 0.34, 0.15)
		bay_mi.mesh = bay_bm
		bay_mi.position = Vector3(cos(angle) * 0.64, 0.40, sin(angle) * 0.64)
		bay_mi.rotation = Vector3(deg_to_rad(-14.0), bay_yaw, 0.0)
		bay_mi.material_override = dark_hull
		bay_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(bay_mi)

		var armor := RobotMesh.build_official_armor_plate(team, "base", team + "_base", "base", i, true)
		armor.position = Vector3(cos(angle) * 0.74, 0.42, sin(angle) * 0.74)
		armor.rotation = Vector3(deg_to_rad(-15.0), bay_yaw, 0.0)
		armor.visible = false
		RobotMesh.set_armor_plate_team(armor, team, false)
		root.add_child(armor)
		base_plates.append(armor)

		# Multi-part armored blast shield petal pivoted at bottom hinge (y=0.22m)
		var petal_holder := Node3D.new()
		petal_holder.position = Vector3(cos(angle) * 0.755, 0.22, sin(angle) * 0.755)
		petal_holder.rotation.y = bay_yaw
		root.add_child(petal_holder)

		var hinge_mi := MeshInstance3D.new()
		var hm := CylinderMesh.new()
		hm.radial_segments = 10
		hm.top_radius = 0.022
		hm.bottom_radius = 0.022
		hm.height = 0.44
		hinge_mi.mesh = hm
		hinge_mi.rotation.z = PI * 0.5
		hinge_mi.material_override = alloy_trim
		hinge_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		petal_holder.add_child(hinge_mi)

		var petal_pivot := Node3D.new()
		petal_pivot.rotation.x = deg_to_rad(-14.0)
		petal_holder.add_child(petal_pivot)

		var petal_mi := MeshInstance3D.new()
		var pm := BoxMesh.new()
		pm.size = Vector3(0.46, 0.40, 0.034)
		petal_mi.mesh = pm
		petal_mi.position = Vector3(0.0, 0.20, 0.022)
		petal_mi.material_override = petal_mat
		petal_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		petal_pivot.add_child(petal_mi)

		var rib_mi := MeshInstance3D.new()
		var rbm := BoxMesh.new()
		rbm.size = Vector3(0.48, 0.034, 0.046)
		rib_mi.mesh = rbm
		rib_mi.position = Vector3(0.0, 0.38, 0.024)
		rib_mi.material_override = alloy_trim
		rib_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		petal_pivot.add_child(rib_mi)

		var p_strip := MeshInstance3D.new()
		var psm := BoxMesh.new()
		psm.size = Vector3(0.36, 0.014, 0.044)
		p_strip.mesh = psm
		p_strip.position = Vector3(0.0, 0.21, 0.024)
		p_strip.material_override = accent_strip_mat
		p_strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		petal_pivot.add_child(p_strip)
		shield_petals.append(petal_pivot)

	# 4. Dynamic status halo ring under upper canopy (brightens dramatically when Base armor opens!)
	var ring := MeshInstance3D.new()
	var rm := CylinderMesh.new()
	rm.top_radius = 0.66
	rm.bottom_radius = 0.68
	rm.height = 0.048
	rm.radial_segments = 6
	rm.rings = 1
	ring.mesh = rm
	ring.position.y = 1.07
	ring.material_override = glow_mat
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(ring)

	bases[team] = {"root": root, "plates": base_plates, "petals": shield_petals, "ring": ring, "_vis_armor_open": false}
	MatchRules.bases[team] = bases[team]

func _build_territory_zone_rings(parent: Node3D) -> void:
	## Embedded LED territory status collars mounted flush on Outpost plinths (r=0.45m) & Fortress crowns (r=0.61m) — zero cliff overhang!
	zone_rings.clear()
	var defs := [
		{"key": "r_out", "node": "R_OUTPOST", "tid": "red_outpost", "rad": 0.45, "dy": 0.055},
		{"key": "b_out", "node": "B_OUTPOST", "tid": "blue_outpost", "rad": 0.45, "dy": 0.055},
		{"key": "r_fort", "node": "R_FORTRESS", "tid": "red_base", "rad": 0.61, "dy": 0.008},
		{"key": "b_fort", "node": "B_FORTRESS", "tid": "blue_base", "rad": 0.61, "dy": 0.008},
	]
	for d in defs:
		var torus := TorusMesh.new()
		var rad := float(d["rad"])
		torus.inner_radius = rad - 0.026
		torus.outer_radius = rad + 0.026
		torus.rings = 24
		torus.ring_segments = 8
		var rmat := StandardMaterial3D.new()
		var is_red := str(d["tid"]).begins_with("red_")
		var col := Color(1.0, 0.22, 0.26) if is_red else Color(0.20, 0.62, 1.0)
		rmat.albedo_color = col
		rmat.emission_enabled = true
		rmat.emission = col
		rmat.emission_energy_multiplier = 0.75
		rmat.roughness = 0.25
		var mi := MeshInstance3D.new()
		mi.name = "ZoneRing_" + str(d["key"])
		mi.mesh = torus
		mi.material_override = rmat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.position = GameConfig.get_node_godot_pos(str(d["node"])) + Vector3(0.0, float(d["dy"]), 0.0)
		mi.scale.y = 0.22
		parent.add_child(mi)
		zone_rings[str(d["key"])] = {"mesh": mi, "mat": rmat, "tid": str(d["tid"])}

	# Official RMUC 2027 Energy Mechanism Activation Pads (Red & Blue deck positions facing the central 5-blade rotor!)
	rune_pads.clear()
	for tk in ["red", "blue"]:
		var pad_pos: Vector3 = MatchRules.get_rune_pad_godot_pos(tk) + Vector3(0.0, 0.012, 0.0)
		var pcol := Color(1.0, 0.24, 0.28) if tk == "red" else Color(0.22, 0.64, 1.0)
		var pmat := _make_emissive_mat(pcol, 0.75)
		var pring := TorusMesh.new()
		pring.inner_radius = 0.62
		pring.outer_radius = 0.68
		pring.rings = 28
		pring.ring_segments = 8
		var pmi := MeshInstance3D.new()
		pmi.name = "RunePad_" + tk
		pmi.mesh = pring
		pmi.material_override = pmat
		pmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pmi.position = pad_pos
		pmi.scale.y = 0.18
		parent.add_child(pmi)
		# Inner directional crosshair chevron pointing directly toward central Energy Mechanism (14.0, 7.5)
		var center_g := GameConfig.rm_to_godot(14.0, 7.5, 0.35)
		var dir_v := Vector3(center_g.x - pad_pos.x, 0.0, center_g.z - pad_pos.z).normalized()
		var bar := MeshInstance3D.new()
		var bmesh := BoxMesh.new()
		bmesh.size = Vector3(0.08, 0.012, 0.56)
		bar.mesh = bmesh
		bar.material_override = pmat
		bar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		bar.position = pad_pos + dir_v * 0.22
		bar.rotation.y = atan2(dir_v.x, dir_v.z)
		parent.add_child(bar)
		rune_pads[tk] = {"mesh": pmi, "mat": pmat}

	# Supply Zone & Central Buff recessed floor perimeter LED strips for instant spatial readability
	var floor_frames := [
		{"pos": GameConfig.get_node_godot_pos("R_SUPPLY"), "sz": Vector2(3.6, 2.8), "col": Color(1.0, 0.24, 0.28)},
		{"pos": GameConfig.get_node_godot_pos("B_SUPPLY"), "sz": Vector2(3.6, 2.8), "col": Color(0.22, 0.64, 1.0)},
		{"pos": GameConfig.get_node_godot_pos("R_CENTRAL_BUFF"), "sz": Vector2(1.85, 1.85), "col": Color(1.0, 0.72, 0.20)},
		{"pos": GameConfig.get_node_godot_pos("B_CENTRAL_BUFF"), "sz": Vector2(1.85, 1.85), "col": Color(1.0, 0.72, 0.20)},
	]
	for ff in floor_frames:
		var fpos: Vector3 = ff["pos"] + Vector3(0.0, 0.012, 0.0)
		var fsz: Vector2 = ff["sz"]
		var fmat := _make_emissive_mat(ff["col"], 0.48)
		for edge_i in range(4):
			var emi := MeshInstance3D.new()
			var eb := BoxMesh.new()
			var is_x := (edge_i < 2)
			eb.size = Vector3(fsz.x if is_x else 0.045, 0.010, 0.045 if is_x else fsz.y)
			emi.mesh = eb
			emi.material_override = fmat
			emi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var off := Vector3(0.0, 0.0, (fsz.y * 0.5) * (-1.0 if edge_i == 0 else 1.0)) if is_x else Vector3((fsz.x * 0.5) * (-1.0 if edge_i == 2 else 1.0), 0.0, 0.0)
			emi.position = fpos + off
			parent.add_child(emi)

func _cap(root: Node3D, radius: float, h: float, depth: float, facets: int) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var mi := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.radial_segments = facets
	mesh.top_radius = radius*0.91
	mesh.bottom_radius = radius
	mesh.height = depth
	mesh.material = _make_mat(Color("526173"), 0.36, 0.36)
	mi.mesh = mesh
	mi.position.y = h
	root.add_child(mi)

func _create_armor_plate(team: String, glyph: String, owner_id: String, target_type: String, plate_idx: int, is_large: bool = false) -> Area3D:
	var area := Area3D.new()
	area.name = "ArmorPlate_%d" % plate_idx
	area.set_meta("team", team)
	area.set_meta("owner_id", owner_id)
	area.set_meta("target_type", target_type)
	area.set_meta("plate_idx", plate_idx)
	area.collision_layer = 4
	area.collision_mask = 0

	var w := 0.225 if is_large else 0.135
	var h := 0.125
	area.set_meta("plate_w", w)
	area.set_meta("plate_h", h)
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(w, h, 0.025)
	cs.shape = bs
	area.add_child(cs)

	var plate_mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(w, h, 0.016)
	plate_mi.mesh = bm
	var mat := StandardMaterial3D.new()
	var tex_path := "res://assets/textures/armor_%s.png" % glyph
	if ResourceLoader.exists(tex_path):
		mat.albedo_texture = load(tex_path)
	else:
		mat.albedo_color = Color(0.08, 0.09, 0.11)
	mat.roughness = 0.75
	plate_mi.material_override = mat
	area.add_child(plate_mi)

	var led_col := Color(1.0, 0.12, 0.12) if team == "red" else Color(0.12, 0.55, 1.0)
	var led_mat := _make_emissive_mat(led_col, 4.8)
	for side in [-1.0, 1.0]:
		var bar := MeshInstance3D.new()
		var bar_m := BoxMesh.new()
		bar_m.size = Vector3(0.011, 0.056, 0.022)
		bar.mesh = bar_m
		bar.position = Vector3(side * (w * 0.5 - 0.008), 0.0, 0.004)
		bar.material_override = led_mat
		area.add_child(bar)
	return area

func _build_node_debug_overlay() -> void:
	node_debug_root = Node3D.new()
	node_debug_root.name = "NodeDebugOverlay"
	node_debug_root.visible = show_node_debug
	add_child(node_debug_root)
	var mat_r := _make_emissive_mat(Color(1.0, 0.35, 0.25), 1.6)
	var mat_b := _make_emissive_mat(Color(0.25, 0.65, 1.0), 1.6)
	var sm := SphereMesh.new()
	sm.radius = 0.10
	sm.height = 0.20
	for n in GameConfig.nodes:
		var mi := MeshInstance3D.new()
		mi.mesh = sm
		mi.position = GameConfig.rm_to_godot(float(n["x"]), float(n["y"]), float(n["z"]) + 0.12)
		mi.material_override = mat_r if n.get("team", "red") == "red" else mat_b
		node_debug_root.add_child(mi)

func _build_wheel_leg_jump_links(parent: Node3D) -> void:
	## Layer-2 NavigationLink3D jump-links exclusively for Wheel-Leg Infantry (navigation_layers = 2).
	## Connects 2-tier Central Highland steps (including intermediate 1st-tier shelf so it is NEVER an orphan NavMesh island!),
	## 200mm Highway step, and 3-tier High Vantage steps (exact 180-deg mirror!).
	var pairs := [
		# Red 2-tier Central Highland steps (direct + intermediate 1st-tier step in/out bridges)
		[Vector3(9.05, 7.50, 0.00), Vector3(11.15, 7.50, 0.35)],
		[Vector3(8.90, 7.50, 0.00), Vector3(9.60, 7.50, 0.20)],
		[Vector3(9.60, 7.50, 0.20), Vector3(10.65, 7.50, 0.35)],
		# Red 200mm Highway step & 3-tier Vantage steps
		[Vector3(8.45, 2.55, 0.00), Vector3(8.45, 1.65, 0.20)],
		[Vector3(4.10, 12.20, 0.20), Vector3(1.55, 12.20, 0.80)],
		# Exact 180-deg Blue mirrors
		[Vector3(18.95, 7.50, 0.00), Vector3(16.85, 7.50, 0.35)],
		[Vector3(19.10, 7.50, 0.00), Vector3(18.40, 7.50, 0.20)],
		[Vector3(18.40, 7.50, 0.20), Vector3(17.35, 7.50, 0.35)],
		[Vector3(19.55, 12.45, 0.00), Vector3(19.55, 13.35, 0.20)],
		[Vector3(23.90, 2.80, 0.20), Vector3(26.45, 2.80, 0.80)],
	]
	for i in range(pairs.size()):
		var link := NavigationLink3D.new()
		link.name = "WheelLegJumpLink_%d" % i
		link.bidirectional = true
		link.navigation_layers = 2 # Layer 2: ONLY leg_infantry (layers=3) traverses; tunnel cars (layers=1) ignore!
		link.travel_cost = 1.15
		link.enter_cost = 0.25
		var a: Vector3 = pairs[i][0]
		var b: Vector3 = pairs[i][1]
		link.start_position = GameConfig.rm_to_godot(a.x, a.y, a.z)
		link.end_position = GameConfig.rm_to_godot(b.x, b.y, b.z)
		parent.add_child(link)

func _build_central_highland_solid_core(parent: Node3D) -> void:
	## Solid interior ConvexPolygonShape3D volumes (Layer 1) filling BOTH the Central Highland deck cavity
	## (z=-0.05..0.345m) AND the Central Ramp underside cavity (y=DECK_EDGE..DECK_START) so NO CharacterBody3D
	## can ever clip or get sandwiched beneath the ConcavePolygonShape3D shell!
	var a := 14.0 - GameConfig.Field.HALF_DECK + 0.03
	var b := 14.0 + GameConfig.Field.HALF_DECK - 0.03
	var y_s := GameConfig.Field.DECK_START + 0.02
	var y_e := GameConfig.Field.DECK_EDGE + 0.02
	var south_poly := [
		Vector2(a, 7.50), Vector2(a, 5.20), Vector2(10.59, 4.02),
		Vector2(10.59, 3.29), Vector2(10.66, y_s), Vector2(15.80, y_s),
		Vector2(b, 5.50), Vector2(b, 7.50),
	]
	var ramp_poly := [
		[Vector2(10.16, y_e), 0.19],
		[Vector2(15.32, y_e), 0.19],
		[Vector2(15.80, y_s), 0.345],
		[Vector2(10.66, y_s), 0.345],
	]
	var body := StaticBody3D.new()
	body.name = "CentralHighlandSolidCore"
	body.collision_layer = 1
	body.collision_mask = 0
	for is_blue in [false, true]:
		var pts := PackedVector3Array()
		for p: Vector2 in south_poly:
			var q := GameConfig.Field.side(p, is_blue)
			pts.append(GameConfig.rm_to_godot(q.x, q.y, -0.05))
			pts.append(GameConfig.rm_to_godot(q.x, q.y, 0.345))
		var shape := ConvexPolygonShape3D.new()
		shape.points = pts
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)

		var rpts := PackedVector3Array()
		for item in ramp_poly:
			var rq := GameConfig.Field.side(item[0] as Vector2, is_blue)
			var rz: float = float(item[1])
			rpts.append(GameConfig.rm_to_godot(rq.x, rq.y, -0.05))
			rpts.append(GameConfig.rm_to_godot(rq.x, rq.y, rz))
		var rshape := ConvexPolygonShape3D.new()
		rshape.points = rpts
		var rcs := CollisionShape3D.new()
		rcs.shape = rshape
		body.add_child(rcs)
	parent.add_child(body)

func _build_tunnel_cliff_guardrails(parent: Node3D) -> void:
	## Invisible Layer-5 (bit 16) cliff guardrails for tunnel-chassis robots (can_jump == false).
	## Physically prevents tunnel cars from sliding/falling off Central Highland curbs or 200mm Highway steps
	## so they MUST enter/exit Central Highland strictly via the tunnel/highway ramps!
	## Wheel-leg infantry (collision_mask omits bit 16) and bullets/LOS (Layer 1) pass straight through!
	var a := 14.0 - GameConfig.Field.HALF_DECK
	var b := 14.0 + GameConfig.Field.HALF_DECK
	var y_deck := GameConfig.Field.DECK_START
	var y_edge := GameConfig.Field.DECK_EDGE
	var hx := GameConfig.Field.HIGHWAY_X
	var road_end := GameConfig.Field.ROAD_X + 3.902

	# Authored on Red side; automatically mirrored 180 deg to Blue side!
	# Each segment is [p0, p1, z_lo, z_hi, thickness]
	var segs := [
		# Central Highland West 2-tier step cliff (x = 10.13)
		[Vector2(a - 0.03, 9.54), Vector2(a - 0.03, 5.18), 0.15, 0.90, 0.10],
		# Central Highland SW diagonal cliff around Red Outpost
		[Vector2(a - 0.03, 5.18), Vector2(10.53, 4.00), 0.15, 0.90, 0.10],
		[Vector2(10.53, 4.00), Vector2(10.53, 3.26), 0.15, 0.90, 0.10],
		[Vector2(10.53, 3.26), Vector2(10.60, y_deck), 0.15, 0.90, 0.10],
		# Central Highland South Ramp left wing (guards drop from ramp edge onto z=0 ground)
		[Vector2(10.58, y_deck), Vector2(10.08, y_edge), 0.15, 0.90, 0.08],
		# Central Highland South Ramp right wing & SE diagonal cliff
		[Vector2(15.39, y_edge), Vector2(15.88, y_deck), 0.15, 0.90, 0.08],
		[Vector2(15.86, y_deck), Vector2(b + 0.03, 5.48), 0.15, 0.90, 0.10],
		# Highway 200mm step drop-off west of Highway tunnel (leaves tunnel mouth [hx-0.4, hx+0.4] 100% open!)
		[Vector2(road_end, y_edge + 0.04), Vector2(hx - 0.44, y_edge + 0.04), 0.12, 0.85, 0.08],
		# Narrow gap between Highway tunnel east pillar (hx+0.4) and Central Ramp corner (a=10.13)
		[Vector2(hx + 0.44, y_edge + 0.04), Vector2(a - 0.02, y_edge + 0.04), 0.12, 0.85, 0.08],
		# Highway west open diagonal 200mm edge (between road apron & ground)
		[Vector2(GameConfig.Field.ROAD_X + 3.125, 3.801), Vector2(road_end, y_edge), 0.12, 0.85, 0.08],
	]

	var body := StaticBody3D.new()
	body.name = "TunnelCliffGuardrails"
	body.collision_layer = 16
	body.collision_mask = 0
	for is_blue in [false, true]:
		for seg in segs:
			var p0: Vector2 = GameConfig.Field.side(seg[0], is_blue)
			var p1: Vector2 = GameConfig.Field.side(seg[1], is_blue)
			var z_lo: float = seg[2]
			var z_hi: float = seg[3]
			var thick: float = seg[4]
			var d := (p1 - p0).normalized().orthogonal() * (thick * 0.5)
			var quad := [p0 + d, p1 + d, p1 - d, p0 - d]
			var pts := PackedVector3Array()
			for q: Vector2 in quad:
				pts.append(GameConfig.rm_to_godot(q.x, q.y, z_lo))
				pts.append(GameConfig.rm_to_godot(q.x, q.y, z_hi))
			var shape := ConvexPolygonShape3D.new()
			shape.points = pts
			var cs := CollisionShape3D.new()
			cs.shape = shape
			body.add_child(cs)
	parent.add_child(body)

func _build_tech_core_nav_exclusion(parent: Node3D) -> void:
	## Hard-block the restricted Heavy-only Tech Core Assembly Island (0.55m central platform) in BOTH NavMesh AND physics!
	## Uses collision_layer=32 (all non-heavy robots include bit 32 in collision_mask; bullets & LOS on Layer 1 pass freely).
	## Expanded +0.12m outward from (14.0, 7.5) and raised to z=1.85m so neither strafing nor wheel-leg jumping can enter!
	var center := Vector2(14.0, 7.5)
	var poly := [
		Vector2(12.00, 7.16), Vector2(11.97, 8.75), Vector2(12.95, 9.72), Vector2(14.82, 9.14),
		Vector2(16.00, 7.84), Vector2(16.03, 6.25), Vector2(15.05, 5.28), Vector2(13.18, 5.86),
	]
	var pts := PackedVector3Array()
	for p: Vector2 in poly:
		var dir := (p - center).normalized()
		var p_pad := p + dir * 0.12
		pts.append(GameConfig.rm_to_godot(p_pad.x, p_pad.y, 0.25))
		pts.append(GameConfig.rm_to_godot(p_pad.x, p_pad.y, 1.85))
	var shape := ConvexPolygonShape3D.new()
	shape.points = pts
	var body := StaticBody3D.new()
	body.name = "TechCoreRestrictedNavBlocker"
	body.collision_layer = 32
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	parent.add_child(body)

func _make_tex_mat(path: String, tint: Color, roughness: float, metallic: float, uv_scale: Vector3) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	if ResourceLoader.exists(path):
		m.albedo_texture = load(path)
	m.albedo_color = tint
	m.roughness = roughness
	m.metallic = metallic
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = uv_scale
	return m

func _make_mat(col: Color, roughness: float = 0.75, metallic: float = 0.1) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = roughness
	m.metallic = metallic
	return m

func _make_emissive_mat(col: Color, energy: float = 2.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.emission_enabled = true
	m.emission = col
	m.emission_energy_multiplier = energy
	m.roughness = 0.2
	return m
