extends Node3D
## High-precision 17mm ballistic projectile modeled after Daedalus Simulator + RK2 sub-stepped air drag,
## authoritative front-facing planar armor hit validation, luminous tracer streak & zero-GC impact spark VFX!

const DIAMETER_M := 0.017
const RADIUS_M := 0.0085
const MASS_KG := 0.0032
const AIR_DENSITY := 1.225
const DRAG_COEFF := 0.22516
const GRAVITY := 9.81
const BODY_ARMOR_PROJECTION_WINDOW_M := 0.16 # Matches Daedalus collision.rs:32
const SUBSTEPS := 3 # At 100 Hz physics (10 ms/tick), 3 substeps = 3.3 ms (8 cm/step @ 25 m/s) -> zero tunneling & 2.5x faster!

var velocity: Vector3 = Vector3.ZERO
var team: String = "red"
var shooter_id: String = ""
var damage: float = 10.0
var lifetime: float = 4.0
var authoritative: bool = true
var consumed: bool = false

static var _tracer_mesh: ArrayMesh = null
static var _shared_mat_red: StandardMaterial3D = null
static var _shared_mat_blue: StandardMaterial3D = null
static var _spark_armor_mesh: ArrayMesh = null
static var _spark_world_mesh: ArrayMesh = null
static var _spark_mat_armor: StandardMaterial3D = null
static var _spark_mat_world: StandardMaterial3D = null

var _visual_node: MeshInstance3D = null

class ImpactSparkVFX extends MeshInstance3D:
	var ttl: float = 0.11
	var max_ttl: float = 0.11

	func _process(delta: float) -> void:
		ttl -= delta
		if ttl <= 0.0:
			queue_free()
			return
		var p := 1.0 - (ttl / maxf(0.01, max_ttl))
		var s := lerpf(0.55, 1.55, p) * lerpf(1.0, 0.25, p * p)
		scale = Vector3(s, s, s)

static func _ensure_shared_vfx() -> void:
	if _tracer_mesh == null:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var core := SphereMesh.new()
		core.radius = 0.014
		core.height = 0.028
		core.radial_segments = 8
		core.rings = 4
		st.append_from(core, 0, Transform3D.IDENTITY)
		var tail := CylinderMesh.new()
		tail.radial_segments = 6
		tail.top_radius = 0.003
		tail.bottom_radius = 0.011
		tail.height = 0.24
		st.append_from(tail, 0, Transform3D(Basis.from_euler(Vector3(PI * 0.5, 0.0, 0.0)), Vector3(0.0, 0.0, 0.12)))
		_tracer_mesh = st.commit()

	if _shared_mat_red == null:
		_shared_mat_red = StandardMaterial3D.new()
		_shared_mat_red.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_shared_mat_red.albedo_color = Color(1.0, 0.56, 0.22)
		_shared_mat_blue = StandardMaterial3D.new()
		_shared_mat_blue.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_shared_mat_blue.albedo_color = Color(0.24, 0.90, 1.0)

	if _spark_armor_mesh == null:
		var st_a := SurfaceTool.new()
		st_a.begin(Mesh.PRIMITIVE_TRIANGLES)
		for rot_v in [Vector3.ZERO, Vector3(0.0, PI / 3.0, 0.25), Vector3(0.35, -PI / 3.0, -0.25)]:
			var bar := BoxMesh.new()
			bar.size = Vector3(0.20, 0.014, 0.014)
			st_a.append_from(bar, 0, Transform3D(Basis.from_euler(rot_v), Vector3.ZERO))
		var flash_s := SphereMesh.new()
		flash_s.radius = 0.036
		flash_s.height = 0.072
		flash_s.radial_segments = 8
		flash_s.rings = 4
		st_a.append_from(flash_s, 0, Transform3D.IDENTITY)
		_spark_armor_mesh = st_a.commit()

		var st_w := SurfaceTool.new()
		st_w.begin(Mesh.PRIMITIVE_TRIANGLES)
		for rot_w in [Vector3(0.2, 0.0, 0.3), Vector3(-0.3, PI * 0.5, -0.2)]:
			var wbar := BoxMesh.new()
			wbar.size = Vector3(0.11, 0.010, 0.010)
			st_w.append_from(wbar, 0, Transform3D(Basis.from_euler(rot_w), Vector3.ZERO))
		_spark_world_mesh = st_w.commit()

		_spark_mat_armor = StandardMaterial3D.new()
		_spark_mat_armor.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_spark_mat_armor.albedo_color = Color(1.0, 0.86, 0.32)

		_spark_mat_world = StandardMaterial3D.new()
		_spark_mat_world.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_spark_mat_world.albedo_color = Color(0.82, 0.90, 1.0)

func _spawn_spark(hit_pos: Vector3, is_armor: bool) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var scene := get_tree().current_scene
	if not is_instance_valid(scene):
		return
	_ensure_shared_vfx()
	var fx := ImpactSparkVFX.new()
	fx.mesh = _spark_armor_mesh if is_armor else _spark_world_mesh
	fx.material_override = _spark_mat_armor if is_armor else _spark_mat_world
	fx.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx.max_ttl = 0.11 if is_armor else 0.065
	fx.ttl = fx.max_ttl
	fx.layers = 2 # Layer 2: visible to player/OB cameras, strictly invisible to industrial AimCamera (Layer 1)!
	scene.add_child(fx)
	fx.global_position = hit_pos
	fx.rotation = Vector3(randf() * TAU, randf() * TAU, randf() * TAU)

func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_ensure_shared_vfx()
	_visual_node = MeshInstance3D.new()
	_visual_node.mesh = _tracer_mesh
	_visual_node.material_override = _shared_mat_red if team == "red" else _shared_mat_blue
	_visual_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_visual_node.layers = 2 # Keep bright tracers out of industrial AimCamera vision segmentation!
	add_child(_visual_node)
	_orient_tracer()

func _orient_tracer() -> void:
	if is_instance_valid(_visual_node) and velocity.length_squared() > 0.25:
		var fwd := velocity.normalized()
		var up := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
		_visual_node.global_transform = Transform3D(Basis.looking_at(fwd, up), global_position)

func _accel(v: Vector3) -> Vector3:
	var area := PI * RADIUS_M * RADIUS_M
	var k_over_m := (0.5 * AIR_DENSITY * DRAG_COEFF * area) / MASS_KG
	var speed := v.length()
	var drag := -k_over_m * speed * v if speed > 1e-3 else Vector3.ZERO
	return Vector3(0.0, -GRAVITY, 0.0) + drag

func _physics_process(delta: float) -> void:
	if consumed:
		queue_free()
		return
	lifetime -= delta
	if lifetime <= 0.0:
		queue_free()
		return

	var space := get_world_3d().direct_space_state
	var sub_dt := delta / float(SUBSTEPS)
	var pos := global_position

	for _s in range(SUBSTEPS):
		# RK2 Midpoint integration for gravity + quadratic aerodynamic drag
		var a1 := _accel(velocity)
		var v_mid := velocity + a1 * (sub_dt * 0.5)
		var a2 := _accel(v_mid)
		var next_pos := pos + v_mid * sub_dt
		var next_vel := velocity + a2 * sub_dt

		if space != null and _check_segment_hit(space, pos, next_pos, v_mid):
			consumed = true
			queue_free()
			return

		pos = next_pos
		velocity = next_vel

	global_position = pos
	_orient_tracer()

func _check_segment_hit(space: PhysicsDirectSpaceState3D, p0: Vector3, p1: Vector3, v_dir: Vector3) -> bool:
	# 1. Check authoritative armor plates first (Layer 4)
	var q_armor := PhysicsRayQueryParameters3D.create(p0, p1, 4)
	q_armor.collide_with_areas = true
	q_armor.collide_with_bodies = false
	q_armor.hit_from_inside = true
	q_armor.hit_back_faces = true
	var hit_armor := space.intersect_ray(q_armor)
	if not hit_armor.is_empty():
		var col: Object = hit_armor["collider"]
		# Moving shield panels can cross the same substep as a newly exposed base plate.
		if col is Area3D and col.get_meta("target_type", "") == "base":
			var q_cover := PhysicsRayQueryParameters3D.create(p0, hit_armor.position, 1)
			q_cover.hit_from_inside = true
			var cover := space.intersect_ray(q_cover)
			if not cover.is_empty():
				_spawn_spark(cover.position, false)
				return true
		if col is Area3D and _validate_and_score_armor(col, hit_armor["position"], v_dir):
			_spawn_spark(hit_armor["position"], true)
			return true

	# 2. Check solid world & robot chassis bodies (Layer 1 + Layer 2)
	var q_world := PhysicsRayQueryParameters3D.create(p0, p1, 3)
	q_world.collide_with_areas = false
	q_world.collide_with_bodies = true
	var hit_world := space.intersect_ray(q_world)
	if not hit_world.is_empty():
		var body: Object = hit_world["collider"]
		if body is Node and body.name == shooter_id:
			return false
		var scored_proj := false
		# Daedalus-inspired projection window: if hitting a robot chassis body, project 0.16m forward
		# to test if the shot cleanly enters a front-facing armor plate near the hull edge.
		if body is CharacterBody3D and body.has_method("apply_damage"):
			var impact_pt: Vector3 = hit_world["position"]
			var ext_end := impact_pt + v_dir.normalized() * BODY_ARMOR_PROJECTION_WINDOW_M
			var q_proj := PhysicsRayQueryParameters3D.create(impact_pt - v_dir.normalized() * 0.04, ext_end, 4)
			q_proj.collide_with_areas = true
			q_proj.collide_with_bodies = false
			q_proj.hit_from_inside = true
			q_proj.hit_back_faces = true
			var hit_proj := space.intersect_ray(q_proj)
			if not hit_proj.is_empty():
				var pcol: Object = hit_proj["collider"]
				if pcol is Area3D and str(pcol.get_meta("owner_id", "")) == body.name:
					scored_proj = _validate_and_score_armor(pcol, hit_proj["position"], v_dir)
		_spawn_spark(hit_world["position"], scored_proj)
		return true

	return false

func _validate_and_score_armor(plate: Area3D, hit_pos: Vector3, v_dir: Vector3) -> bool:
	var target_owner: String = str(plate.get_meta("owner_id", ""))
	if target_owner == shooter_id:
		return false

	# Authoritative front-face outward check (prevents rear-plate pass-through shots on robots, outposts & bases!)
	var target_type: String = str(plate.get_meta("target_type", "robot"))
	if target_type == "robot" and MatchRules.robots.has(target_owner):
		var r_node: Node3D = MatchRules.robots[target_owner]
		var outward := plate.global_position - r_node.global_position
		outward.y = 0.0
		if outward.length_squared() > 1e-4:
			var v_horiz := Vector3(v_dir.x, 0.0, v_dir.z).normalized()
			if v_horiz.dot(outward.normalized()) > 0.15:
				return false
	elif target_type == "outpost" or target_type == "base":
		if target_type == "base" and (not plate.visible or plate.collision_layer != 4):
			return false
		var plate_n := plate.global_transform.basis.z.normalized()
		if v_dir.length_squared() > 1e-4 and v_dir.normalized().dot(plate_n) > 0.15:
			return false
	elif target_type == "rune_blade":
		# Official RMUC: Rune blade can ONLY be hit from the front facing side (never edge-on/perpendicular or from behind!)
		var blade_n := plate.global_transform.basis.z.normalized()
		if v_dir.length_squared() > 1e-4 and v_dir.normalized().dot(blade_n) > -0.25:
			return false

	var local_hit := plate.to_local(hit_pos)
	var half_w := float(plate.get_meta("plate_w", 0.135)) * 0.5 + RADIUS_M * 1.5
	var half_h := float(plate.get_meta("plate_h", 0.110)) * 0.5 + RADIUS_M * 1.5
	if absf(local_hit.x) > half_w or absf(local_hit.y) > half_h:
		return false

	var target_team: String = str(plate.get_meta("team", ""))
	var plate_idx: int = int(plate.get_meta("plate_idx", 0))
	if target_type == "rune_blade":
		# Official RMUC Energy Mechanism: only OWN team infantry standing on the Rune Activation Pad can light own blades!
		if authoritative and target_team == team:
			MatchRules.apply_rune_blade_hit(target_team, plate_idx, shooter_id)
		return true
	if authoritative and target_team != team:
		MatchRules.apply_armor_hit(target_owner, target_team, target_type, plate_idx, damage, shooter_id)
	return true
