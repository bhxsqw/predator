extends Node3D
## High-precision 17mm ballistic projectile modeled after Daedalus Simulator + RK2 sub-stepped air drag
## & authoritative front-facing planar armor hit validation (preventing body-collider swallow & rear-plate leaks).

const DIAMETER_M := 0.017
const RADIUS_M := 0.0085
const MASS_KG := 0.0032
const AIR_DENSITY := 1.225
const DRAG_COEFF := 0.22516
const GRAVITY := 9.81
const BODY_ARMOR_PROJECTION_WINDOW_M := 0.16 # Matches Daedalus collision.rs:32
const SUBSTEPS := 2 # At 250 Hz physics (4 ms/tick), 2 substeps = 2 ms (5 cm/step @ 25 m/s) -> zero tunneling!

var velocity: Vector3 = Vector3.ZERO
var team: String = "red"
var shooter_id: String = ""
var damage: float = 10.0
var lifetime: float = 4.0
var authoritative: bool = true
var consumed: bool = false

static var _shared_mesh: SphereMesh = null
static var _shared_mat_red: StandardMaterial3D = null
static var _shared_mat_blue: StandardMaterial3D = null

func _ready() -> void:
	if _shared_mesh == null:
		_shared_mesh = SphereMesh.new()
		_shared_mesh.radius = 0.014
		_shared_mesh.height = 0.028
		_shared_mesh.radial_segments = 8
		_shared_mesh.rings = 4
	if _shared_mat_red == null:
		_shared_mat_red = StandardMaterial3D.new()
		_shared_mat_red.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_shared_mat_red.albedo_color = Color(0.25, 1.0, 0.35)
		_shared_mat_blue = StandardMaterial3D.new()
		_shared_mat_blue.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_shared_mat_blue.albedo_color = Color(0.28, 0.92, 1.0)
	var mi := MeshInstance3D.new()
	mi.mesh = _shared_mesh
	mi.material_override = _shared_mat_red if team == "red" else _shared_mat_blue
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)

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
		if col is Area3D and _validate_and_score_armor(col, hit_armor["position"], v_dir):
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
					_validate_and_score_armor(pcol, hit_proj["position"], v_dir)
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
				return false # Reject rear-plate pass-through shots
	elif target_type == "outpost" or target_type == "base":
		var plate_n := plate.global_transform.basis.z.normalized()
		if v_dir.length_squared() > 1e-4 and v_dir.normalized().dot(plate_n) > 0.15:
			return false # Reject shots striking back side of building armor plate

	# Planar rectangle bounds check (exact plate width/height + projectile radius)
	var local_hit := plate.to_local(hit_pos)
	var half_w := float(plate.get_meta("plate_w", 0.135)) * 0.5 + RADIUS_M * 1.5
	var half_h := float(plate.get_meta("plate_h", 0.110)) * 0.5 + RADIUS_M * 1.5
	if absf(local_hit.x) > half_w or absf(local_hit.y) > half_h:
		return false

	var target_team: String = str(plate.get_meta("team", ""))
	var plate_idx: int = int(plate.get_meta("plate_idx", 0))
	if authoritative and target_team != team:
		MatchRules.apply_armor_hit(target_owner, target_team, target_type, plate_idx, damage, shooter_id)
	return true
