extends Node3D
## A live shot has a single scoring impact. Its reflected ball is
## handed to the match's visual batch and can never trigger a second hit.
const Pellets := preload("res://scripts/pellet_field.gd")
const Ballistics := preload("res://scripts/pellet_physics.gd")
const RADIUS_M := Ballistics.RADIUS_M
const BODY_ARMOR_PROJECTION_WINDOW_M := 0.16 # Matches Daedalus collision.rs:32
const SUBSTEPS := 3 # ~8 cm per swept segment at 25 m/s and 100 Hz.

var velocity: Vector3 = Vector3.ZERO
var team: String = "red"
var shooter_id: String = ""
var damage: float = 20.0
var structure_damage := 0.0
var caliber := 17
var lifetime: float = 8.0 # Allow a high lob to return to the arena.
var authoritative: bool = true
var consumed: bool = false

static var _ball: SphereMesh
static var _trail: QuadMesh
var _visual: MeshInstance3D
var _previous_pos: Vector3
var _armor_ray := PhysicsRayQueryParameters3D.new()
var _world_ray := PhysicsRayQueryParameters3D.new()

func _ready() -> void:
	_armor_ray.collision_mask = 4
	_armor_ray.collide_with_areas = true
	_armor_ray.collide_with_bodies = false
	_armor_ray.hit_from_inside = true
	_world_ray.collision_mask = 3
	if DisplayServer.get_name() == "headless":
		set_process(false)
		return
	if not _ball:
		_ball = Pellets.sphere()
		_trail = QuadMesh.new()
		_trail.size = Vector2.ONE * 0.15
		var mat := ShaderMaterial.new()
		mat.shader = preload("res://scripts/pellet_trail.gdshader")
		_trail.material = mat
	_previous_pos = global_position
	_visual = MeshInstance3D.new()
	_visual.mesh = _ball
	if caliber == 42:
		_visual.mesh = _ball.duplicate()
		_visual.mesh.radius = 0.021
		_visual.mesh.height = 0.042
	_visual.layers = 2 # Exclude all fluorescent effects from the industrial camera.
	_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_visual)
	var trail := MeshInstance3D.new()
	trail.mesh = _trail
	trail.layers = 2
	trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_visual.add_child(trail)
	_orient_trail()

func _process(_delta: float) -> void:
	var alpha := clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0)
	_visual.global_position = _previous_pos.lerp(global_position, alpha)

func _impact(point: Vector3, normal: Vector3, incoming: Vector3, armor: bool) -> void:
	if not _visual or caliber != 17:
		return
	var root := get_parent()
	var pellets := root.get_node_or_null("SpentPellets") as Pellets
	if not pellets:
		pellets = Pellets.new()
		pellets.name = "SpentPellets"
		root.add_child(pellets)
	pellets.impact(point, normal, incoming, armor)

func _physics_process(delta: float) -> void:
	if consumed:
		queue_free()
		return
	lifetime -= delta
	if lifetime <= 0.0 or global_position.y < -1.0:
		queue_free()
		return

	var space := get_world_3d().direct_space_state
	var sub_dt := delta / float(SUBSTEPS)
	var pos := global_position
	_previous_pos = pos

	for _s in range(SUBSTEPS):
		var v_mid := Ballistics.midpoint(velocity, sub_dt)
		var next_pos := pos + v_mid * sub_dt
		var dv := Ballistics.acceleration(v_mid) * sub_dt

		if space != null and _check_segment_hit(space, pos, next_pos, velocity, dv):
			consumed = true
			queue_free()
			return

		pos = next_pos
		velocity += dv

	global_position = pos
	_orient_trail()

func _orient_trail() -> void:
	if _visual and velocity.length_squared() > 0.001:
		var dir := velocity.normalized()
		_visual.basis = Basis.looking_at(dir, Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT)

func _hit_fraction(p0: Vector3, p1: Vector3, point: Vector3) -> float:
	var segment := p1 - p0
	return clampf((point - p0).dot(segment) / maxf(segment.length_squared(), 1e-10), 0.0, 1.0)

func _check_segment_hit(space: PhysicsDirectSpaceState3D, p0: Vector3, p1: Vector3, v0: Vector3, dv := Vector3.ZERO) -> bool:
	# 1. Check authoritative armor plates first (Layer 4)
	_armor_ray.from = p0
	_armor_ray.to = p1
	var hit_armor := space.intersect_ray(_armor_ray)
	if not hit_armor.is_empty():
		var col: Object = hit_armor["collider"]
		# Moving shield panels can cross the same substep as a newly exposed base plate.
		if col is Area3D and col.get_meta("target_type", "") == "base":
			var q_cover := PhysicsRayQueryParameters3D.create(p0, hit_armor.position, 1)
			q_cover.hit_from_inside = true
			var cover := space.intersect_ray(q_cover)
			if not cover.is_empty():
				_impact(cover.position, cover.normal, v0 + dv * _hit_fraction(p0, p1, cover.position), false)
				return true
		var v_dir := v0 + dv * _hit_fraction(p0, p1, hit_armor.position)
		if col is Area3D and _validate_and_score_armor(col, hit_armor["position"], v_dir):
			_impact(hit_armor.position, col.global_basis.z, v_dir, true)
			return true

	# 2. Check solid world & robot chassis bodies (Layer 1 + Layer 2)
	_world_ray.from = p0
	_world_ray.to = p1
	var hit_world := space.intersect_ray(_world_ray)
	if not hit_world.is_empty():
		var body: Object = hit_world["collider"]
		if body is Node and body.name == shooter_id:
			return false
		var v_dir := v0 + dv * _hit_fraction(p0, p1, hit_world.position)
		# Daedalus-inspired projection window: if hitting a robot chassis body, project 0.16m forward
		# to test if the shot cleanly enters a front-facing armor plate near the hull edge.
		if body is CharacterBody3D and body.has_method("apply_damage"):
			var impact_pt: Vector3 = hit_world["position"]
			var ext_end := impact_pt + v_dir.normalized() * BODY_ARMOR_PROJECTION_WINDOW_M
			_armor_ray.from = impact_pt - v_dir.normalized() * 0.04
			_armor_ray.to = ext_end
			var hit_proj := space.intersect_ray(_armor_ray)
			if not hit_proj.is_empty():
				var pcol: Object = hit_proj["collider"]
				if pcol is Area3D and str(pcol.get_meta("owner_id", "")) == body.name:
					if _validate_and_score_armor(pcol, hit_proj.position, v_dir):
						_impact(hit_proj.position, pcol.global_basis.z, v_dir, true)
						return true
		_impact(hit_world.position, hit_world.normal, v_dir, false)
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

	var local_hit := plate.to_local(hit_pos)
	var half_w := float(plate.get_meta("plate_w", 0.135)) * 0.5 + RADIUS_M * 1.5
	var half_h := float(plate.get_meta("plate_h", 0.110)) * 0.5 + RADIUS_M * 1.5
	if absf(local_hit.x) > half_w or absf(local_hit.y) > half_h:
		return false

	var target_team: String = str(plate.get_meta("team", ""))
	var plate_idx: int = int(plate.get_meta("plate_idx", 0))
	if target_type == "rune_blade":
		if caliber != 17:
			return true
		# The sensor tests impact speed along the
		# front normal, then radial distance in the moving plate's local plane.
		var normal_speed := -v_dir.dot(plate.global_basis.z.normalized())
		if authoritative and target_team == team and normal_speed > MatchRules.Rune.MIN_NORMAL_SPEED:
			var radius := Vector2(local_hit.x, local_hit.y).length()
			MatchRules.apply_rune_blade_hit(target_team, plate_idx, shooter_id, radius)
		return true
	if authoritative and target_team != team and target_team in ["red", "blue"]:
		var speed := -v_dir.dot(plate.global_basis.z.normalized())
		if MatchRules.armor.accept(plate.get_instance_id(), MatchRules.elapsed_s, speed):
			var size := Vector2(plate.get_meta("plate_w", 0.135), plate.get_meta("plate_h", 0.110))
			var xy := Vector2(local_hit.x, local_hit.y) + size * 0.5
			var factor := MatchRules.armor.score(team, target_team, xy, size)
			var impact := structure_damage if target_type != "robot" and structure_damage > 0.0 else damage
			MatchRules.apply_armor_hit(target_owner, target_team, target_type, plate_idx, impact * factor, shooter_id)
	return true
