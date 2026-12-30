extends Node3D
## Cosmetic motion after a shot has spent its one scoring hit. All positions
## are in world metres. Only the existing arena surfaces (layer 1) are queried.

const Ballistics := preload("res://scripts/pellet_physics.gd")
const DIAMETER_M := Ballistics.DIAMETER_M
const RADIUS_M := Ballistics.RADIUS_M
const BALL_SHADER := preload("res://scripts/pellet.gdshader")
const FIRST_PAGE := 64
const MAX_PAGE := 512
const STEP := 0.020
const GAP := 0.0001
const STOP_SPEED := 0.035
const ROLL_SPEED := 0.32
# Estimated restitution, friction and rolling resistance. Shore
# hardness alone does not specify how a TPU ball rebounds from these surfaces.
const ARMOR_BOUNCE := 0.36
const FLOOR_BOUNCE := 0.39
const ARMOR_FRICTION := 0.30
const FLOOR_FRICTION := 0.42
const ROLL_DECEL := 0.70 # m/s²
const ROLL_DAMPING := 0.60 # 1/s

class Pellet:
	var pos: Vector3
	var velocity: Vector3
	var support := Vector3.ZERO
	var age := 0.0
	var rest_anchor := Vector3.ZERO
	var still_time := 0.0

var _moving: Array[Pellet] = []
var _air: MultiMesh
var _rolling_shadows: MultiMesh
var _page: MultiMesh
var _rest_mesh: QuadMesh
var _ray := PhysicsRayQueryParameters3D.new()
var _scatter := RandomNumberGenerator.new()
var _elapsed := 0.0
var _time_left := 0.0
var _last_drop := 0.0
var settled_count := 0

static func sphere() -> SphereMesh:
	var mesh := SphereMesh.new()
	mesh.radius = RADIUS_M
	mesh.height = DIAMETER_M
	mesh.radial_segments = 24
	mesh.rings = 12
	var mat := ShaderMaterial.new()
	mat.shader = BALL_SHADER
	mesh.material = mat
	return mesh

func _ready() -> void:
	top_level = true
	global_transform = Transform3D.IDENTITY
	_ray.collision_mask = 1
	_scatter.seed = 170032
	set_physics_process(false)
	set_process(false)
	if DisplayServer.get_name() == "headless":
		return
	var ball := sphere()
	ball.material.set_shader_parameter("bouncing", true)
	_air = _batch(ball, 32)
	# Resting balls only need two triangles each. Their shader reconstructs
	# the round surface and shading even when viewed from ground level.
	_rest_mesh = QuadMesh.new()
	_rest_mesh.size = Vector2.ONE * DIAMETER_M
	var mat := ShaderMaterial.new()
	mat.shader = BALL_SHADER
	mat.set_shader_parameter("resting", true)
	var contact := ShaderMaterial.new()
	contact.shader = preload("res://scripts/pellet_contact.gdshader")
	mat.next_pass = contact
	_rest_mesh.material = mat
	var patch := QuadMesh.new()
	patch.size = _rest_mesh.size
	patch.material = contact.duplicate()
	patch.material.set_shader_parameter("rolling", true)
	_rolling_shadows = _batch(patch, _air.instance_count)

func _batch(mesh: Mesh, capacity: int) -> MultiMesh:
	var data := MultiMesh.new()
	data.transform_format = MultiMesh.TRANSFORM_3D
	data.use_custom_data = true
	data.mesh = mesh
	data.instance_count = capacity
	data.visible_instance_count = 0
	var batch := MultiMeshInstance3D.new()
	batch.multimesh = data
	batch.layers = 2
	batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	batch.extra_cull_margin = 0.5
	add_child(batch)
	return data

func impact(point: Vector3, normal: Vector3, incoming: Vector3, armor: bool) -> void:
	var p := Pellet.new()
	p.velocity = incoming
	_bounce(p, point, normal, armor)
	_moving.append(p)
	if _air:
		var i := _moving.size() - 1
		if i >= _air.instance_count:
			# Resizing a MultiMesh clears its buffer. Refill only on growth.
			_air.instance_count *= 2
			_rolling_shadows.instance_count = _air.instance_count
			_rolling_shadows.visible_instance_count = 0
			for j in i:
				_air.set_instance_transform(j, Transform3D(Basis.IDENTITY, _moving[j].pos))
				_air.set_instance_custom_data(j, Color(0, 0, 0, _moving[j].age))
		_air.set_instance_transform(i, Transform3D(Basis.IDENTITY, p.pos))
		_air.set_instance_custom_data(i, Color(0, 0, 0, 0))
		_air.visible_instance_count = i + 1
	set_physics_process(true)
	set_process(true)

func _bounce(p: Pellet, point: Vector3, normal: Vector3, armor: bool) -> void:
	var n := normal.normalized()
	if n.is_zero_approx():
		n = Vector3.UP if p.velocity.is_zero_approx() else -p.velocity.normalized()
	if armor and p.velocity.dot(n) > 0.0:
		n = -n
	p.pos = point + n * (RADIUS_M + GAP)
	var approach := maxf(0.0, -p.velocity.dot(n))
	var tangent := p.velocity.slide(n)
	var rebound := approach * (ARMOR_BOUNCE if armor else FLOOR_BOUNCE)
	# A grazing impact supplies little normal impulse, so it can only
	# remove a small amount of tangential speed. Never reverse the slip.
	var friction := ARMOR_FRICTION if armor else FLOOR_FRICTION
	var loss := minf(friction * (approach + rebound), tangent.length() * (0.50 if armor else 0.30))
	tangent = tangent.move_toward(Vector3.ZERO, loss)
	if approach > 1.0:
		# Perturb only the direction. Adding random velocity can inject energy.
		tangent = tangent.rotated(n, _scatter.randf_range(-0.06, 0.06))
	p.support = Vector3.ZERO
	p.velocity = tangent
	if not armor and n.y > 0.72 and rebound < ROLL_SPEED:
		p.support = n
	else:
		p.velocity += n * rebound

func _roll(p: Pellet, space: PhysicsDirectSpaceState3D, dt: float) -> bool:
	# Solid sphere rolling down a slope: I = 2mr²/5. A finite rolling
	# resistance also holds a slow ball still on the field's slight crown.
	var downhill := Vector3.DOWN.slide(p.support) * (Ballistics.GRAVITY * 5.0 / 7.0)
	var speed := p.velocity.length()
	var decel := ROLL_DECEL + (ROLL_DAMPING + Ballistics.DRAG_PER_M * speed) * speed
	var v := (p.velocity + downhill * dt).move_toward(Vector3.ZERO, decel * dt)
	var next := p.pos + (v + p.velocity) * (0.5 * dt)
	p.velocity = v
	if speed > STOP_SPEED:
		_ray.from = p.pos
		_ray.to = next
		var edge := space.intersect_ray(_ray)
		if not edge.is_empty():
			_bounce(p, edge.position, edge.normal, false)
			return true
	# Keep the same XZ when projecting onto an incline. A normal offset
	# from a vertical ray would slide even a motionless ball downhill.
	_ray.from = next + Vector3.UP * RADIUS_M
	_ray.to = next - Vector3.UP * (RADIUS_M + 0.006)
	var below := space.intersect_ray(_ray)
	if below.is_empty() or below.normal.y < 0.72:
		p.support = Vector3.ZERO
		p.pos = next
		return true
	p.support = below.normal
	p.pos = below.position + Vector3.UP * ((RADIUS_M + GAP) / p.support.y)
	p.velocity = p.velocity.slide(p.support)
	if p.velocity.length_squared() < STOP_SPEED * STOP_SPEED and downhill.length() <= ROLL_DECEL:
		_settle(p.pos, p.support)
		return false
	return true

func _step(p: Pellet, space: PhysicsDirectSpaceState3D) -> bool:
	p.age += STEP
	if p.pos.y < -1.0:
		return false # Missed the field over the top of the perimeter mesh.
	# At a seam between a wall and ramp the contact normal can alternate.
	# Sleep a trapped ball only after it stays within one diameter for half
	# a second, with a real surface immediately underneath.
	if p.pos.distance_squared_to(p.rest_anchor) > DIAMETER_M * DIAMETER_M:
		p.rest_anchor = p.pos
		p.still_time = 0.0
	else:
		p.still_time += STEP
		if p.still_time >= 0.5:
			_ray.from = p.pos + Vector3.UP * RADIUS_M
			_ray.to = p.pos - Vector3.UP * (DIAMETER_M * 2.0)
			var support := space.intersect_ray(_ray)
			if not support.is_empty():
				# A narrow V-shaped crevice can support the sphere on two
				# steep faces. Keep its centre between them in that case.
				if support.normal.y > 0.5:
					_settle(support.position + Vector3.UP * ((RADIUS_M + GAP) / support.normal.y), support.normal)
				else:
					_settle(p.pos, Vector3.UP)
				return false
			p.still_time = 0.0
	var dt := STEP
	# Integrate only up to contact, then spend the remaining time moving
	# away from the surface. Bound the work at corners shared by two meshes.
	for contact in 3:
		if p.support != Vector3.ZERO:
			return _roll(p, space, dt)
		var mid := Ballistics.midpoint(p.velocity, dt)
		var travel := mid * dt
		# Start at the centre. The bottom of the ball can already be just
		# below an adjacent face after a wall hit or a change of slope.
		_ray.from = p.pos
		_ray.to = p.pos + travel
		if travel.y < RADIUS_M:
			_ray.to += Vector3.DOWN * RADIUS_M
		var hit := space.intersect_ray(_ray)
		if hit.is_empty():
			p.pos += travel
			p.velocity += Ballistics.acceleration(mid) * dt
			break
		var n: Vector3 = hit.normal
		var surface: Vector3 = hit.position
		# Solve for centre-to-plane distance = radius with the same
		# within-step acceleration as the RK2 position update.
		var gap := maxf(0.0, (p.pos - surface).dot(n) - RADIUS_M)
		var approaching := -p.velocity.dot(n)
		var closing_accel := -Ballistics.acceleration(p.velocity).dot(n)
		var closing := sqrt(maxf(0.0, approaching * approaching + 2.0 * closing_accel * gap))
		var time := minf(dt, 2.0 * gap / maxf(approaching + closing, 1e-8))
		if approaching < 0.0 and closing_accel > 0.0:
			time = minf(dt, (closing - approaching) / closing_accel)
		var vm := Ballistics.midpoint(p.velocity, time)
		p.velocity += Ballistics.acceleration(vm) * time
		var center := p.pos + vm * time
		var point := center - n * (center - surface).dot(n)
		_bounce(p, point, n, false)
		dt -= time
		if dt < 0.00001:
			break
	return true

func _physics_process(delta: float) -> void:
	_time_left += delta
	while _time_left >= STEP:
		_time_left -= STEP
		var space := get_world_3d().direct_space_state
		var count := 0
		var rolling := 0
		for p in _moving:
			var from := p.pos
			if not _step(p, space):
				continue
			if _air:
				var travel := p.pos - from
				_air.set_instance_transform(count, Transform3D(Basis.IDENTITY, from))
				_air.set_instance_custom_data(count, Color(travel.x, travel.y, travel.z, p.age))
				if p.support != Vector3.ZERO:
					var basis_on_floor := Basis(Quaternion(Vector3.UP, p.support))
					var local := travel * basis_on_floor
					_rolling_shadows.set_instance_transform(rolling, Transform3D(basis_on_floor, from))
					_rolling_shadows.set_instance_custom_data(rolling, Color(local.x, local.y, local.z, 0))
					rolling += 1
			_moving[count] = p
			count += 1
		_moving.resize(count)
		if _air:
			_air.visible_instance_count = count
			_rolling_shadows.visible_instance_count = rolling
		if count == 0:
			set_physics_process(false)
			_time_left = 0.0
			break

func _process(delta: float) -> void:
	_elapsed += delta
	if _air and not _moving.is_empty():
		var alpha := (_time_left + Engine.get_physics_interpolation_fraction() / Engine.physics_ticks_per_second) / STEP
		_air.mesh.material.set_shader_parameter("motion", minf(1.0, alpha))
		if _rolling_shadows.visible_instance_count:
			_rolling_shadows.mesh.material.set_shader_parameter("motion", minf(1.0, alpha))
	if _rest_mesh:
		_rest_mesh.material.set_shader_parameter("clock_s", _elapsed)
	if _moving.is_empty() and _elapsed - _last_drop > 12.0:
		set_process(false)

func _settle(pos: Vector3, normal: Vector3) -> void:
	if _rest_mesh:
		# Show each ball immediately. Allocate another page only when full,
		# leaving previously uploaded transforms untouched for the whole match.
		if not _page:
			_page = _batch(_rest_mesh, FIRST_PAGE)
		elif _page.visible_instance_count == _page.instance_count:
			_page = _batch(_rest_mesh, mini(MAX_PAGE, _page.instance_count * 2))
		var slot := _page.visible_instance_count
		# The printed floor markings sit slightly above the collision sheet.
		_page.set_instance_transform(slot, Transform3D(Basis.IDENTITY, pos + normal * 0.00065))
		_page.set_instance_custom_data(slot, Color(normal.x, normal.y, normal.z, _elapsed))
		_page.visible_instance_count = slot + 1
		_last_drop = _elapsed
	settled_count += 1
