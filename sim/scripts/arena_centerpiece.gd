extends RefCounted
## Visual assembly only, RMUC 2027 figures 4-28, 4-30 and 4-31.
## Bake the rigid pieces by finish, with one independent rotating subassembly.

const PIVOT_Y := 2.60
const PLATFORM_Y := 0.65
const POST_X := 1.15
const ARM_RADIUS := 0.70

var _batches := {}
var _black := _finish("161b23", 0.56, 0.37)
var _iron := _finish("36404a", 0.54, 0.55)
var _alloy := _finish("879297", 0.46, 0.63)
var _rubber := _finish("101319", 0.91, 0.02)
var _white := _finish("f3f4ed", 0.63, 0.12)
var _red := _finish("f13540", 0.44, 0.14, 1.15)
var _blue := _finish("307eff", 0.44, 0.14, 1.15)

func build(parent: Node3D) -> Node3D:
	var frame := Node3D.new()
	frame.name = "EnergyMechanism"
	frame.position = Vector3(14.0, PLATFORM_Y, 7.5)
	frame.rotation.y = PI / 4.0
	parent.add_child(frame)
	var height := PIVOT_Y - PLATFORM_Y
	_box(Vector3(0, height, 0), Vector3(2.30, 0.18, 0.18), _black)
	_box(Vector3(0, height + 0.09, 0), Vector3(2.14, 0.01, 0.12), _iron)
	_cylinder(Vector3(0, height, 0), 0.095, 0.56, _iron)
	for sign_x: float in [-1.0, 1.0]:
		_support(sign_x, height)
		_hangar(sign_x)
	_flush(frame)

	var rotor := Node3D.new()
	rotor.name = "EnergyMechanismRotor"
	rotor.position.y = height
	frame.add_child(rotor)
	for face: float in [-1.0, 1.0]:
		var face_basis := Basis(Vector3.UP, 0.0 if face > 0.0 else PI)
		var finish := _blue if face > 0.0 else _red
		var center := Vector3(0, 0, face * 0.29)
		_cylinder(center, 0.163, 0.085, _black, 10)
		_cylinder(center + Vector3(0, 0, face * 0.045), 0.122, 0.012, _iron, 10)
		_cylinder(center + Vector3(0, 0, face * 0.057), 0.078, 0.020, _rubber, 8)
		_cylinder(center + Vector3(0, 0, face * 0.069), 0.035, 0.009, finish, 6)
		for i in range(5):
			var angle := i * TAU / 5.0
			_blade(Transform3D(face_basis * Basis(Vector3.BACK, angle), center), finish)
	_flush(rotor)
	rotor.set_meta("red_mat", _red)
	rotor.set_meta("blue_mat", _blue)
	return rotor

func _support(s: float, height: float) -> void:
	var x := POST_X * s
	_box(Vector3(x, 1.10, 0), Vector3(0.16, 2.20, 0.20), _black)
	_box(Vector3(x, 0.055, 0), Vector3(0.24, 0.11, 0.29), _iron)
	_box(Vector3(x, 0.135, 0), Vector3(0.185, 0.05, 0.225), _alloy)
	_box(Vector3(x, 2.185, 0), Vector3(0.17, 0.035, 0.21), _iron)
	for f: float in [-1.0, 1.0]:
		_box(Vector3(x + s * 0.046, 1.16, f * 0.101), Vector3(0.018, 1.95, 0.008), _iron)
		for y: float in [0.15, 1.95, 2.13]:
			_cylinder(Vector3(x, y, f * 0.116), 0.016, 0.014, _alloy, 6)
	_beam(Vector3(x, height - 0.31, 0), Vector3(x - s * 0.21, height, 0), 0.085, 0.155, _iron)
	# Jointed display arms below the two wheels.
	var foot := Vector3(0.86 * s, 0.08, 0)
	var elbow := Vector3(0.76 * s, 0.76, 0)
	var tip := Vector3(0.265 * s, 0.49, 0)
	_box(foot, Vector3(0.23, 0.16, 0.28), _black)
	_beam(foot, elbow, 0.091, 0.102, _iron)
	_beam(elbow, tip, 0.044, 0.058, _alloy)
	for joint in [elbow, tip]:
		_cylinder(joint, 0.077, 0.15, _black, 12)
		_cylinder(joint, 0.036, 0.165, _alloy, 8)
	_cylinder(tip, 0.232, 0.248, _black, 6)
	_cylinder(tip, 0.201, 0.256, _iron, 6)
	_cylinder(tip, 0.163, 0.263, _rubber, 6)
	for f: float in [-1.0, 1.0]:
		_box(tip + Vector3(0, 0, f * 0.135), Vector3(0.022, 0.16, 0.008), _red if f < 0 else _blue)

func _hangar(s: float) -> void:
	var center := Vector3(1.48 * s, 1.50 - PLATFORM_Y, 0)
	var trim := _blue if s > 0 else _red
	_beam(Vector3(POST_X * s, center.y - 0.15, 0), center + Vector3(0.12 * s, -0.04, 0), 0.065, 0.15, _iron)
	_box(center + Vector3(-0.14 * s, -0.046, 0), Vector3(0.31, 0.068, 0.32), _black)
	_box(center + Vector3(0, -0.024, 0), Vector3(0.4, 0.04, 0.4), _iron)
	_box(center, Vector3(0.36, 0.01, 0.36), _rubber)
	for edge: float in [-1.0, 1.0]:
		_box(center + Vector3(0.16 * edge, 0.007, 0), Vector3(0.012, 0.006, 0.332), trim)
		_box(center + Vector3(0, 0.007, 0.16 * edge), Vector3(0.31, 0.006, 0.012), trim)
		_box(center + Vector3(0.067 * edge, 0.008, 0), Vector3(0.038, 0.006, 0.22), _white)
	_box(center + Vector3(0, 0.008, 0), Vector3(0.10, 0.006, 0.038), _white)

func _blade(pose: Transform3D, trim: Material) -> void:
	var tip := Vector3(0, ARM_RADIUS, 0)
	_box(Vector3(0, 0.33, 0), Vector3(0.071, 0.44, 0.046), _black, pose)
	_box(Vector3(0, 0.34, 0.025), Vector3(0.033, 0.35, 0.008), trim, pose)
	for s: float in [-1.0, 1.0]:
		var a := Vector3(0.073 * s, 0.102, 0)
		var b := Vector3(0.177 * s, 0.322, 0)
		var c := Vector3(0.163 * s, 0.56, 0)
		_beam(a, b, 0.047, 0.052, _iron, pose)
		_beam(b, c, 0.044, 0.052, _black, pose)
		var lift := Vector3(0, 0, 0.028)
		_beam(a + lift, b + lift, 0.015, 0.007, trim, pose)
		_beam(b + lift, c + lift, 0.015, 0.007, trim, pose)
	# Faceted bezel, recessed dark insert and two fine concentric ridges.
	_cylinder(tip, 0.195, 0.074, _black, 10, pose)
	_cylinder(tip + Vector3(0, 0, 0.038), 0.182, 0.011, trim, 10, pose)
	_cylinder(tip + Vector3(0, 0, 0.045), 0.153, 0.012, _rubber, 28, pose)
	_cylinder(tip + Vector3(0, 0, 0.052), 0.133, 0.004, _iron, 28, pose)
	_cylinder(tip + Vector3(0, 0, 0.055), 0.128, 0.005, _rubber, 28, pose)
	_cylinder(tip + Vector3(0, 0, 0.058), 0.085, 0.004, _iron, 20, pose)
	_cylinder(tip + Vector3(0, 0, 0.061), 0.078, 0.004, _rubber, 20, pose)

func _finish(hex: String, rough: float, metal: float, glow := 0.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(hex)
	mat.roughness = rough
	mat.metallic = metal
	if glow > 0:
		mat.emission_enabled = true
		mat.emission = mat.albedo_color
		mat.emission_energy_multiplier = glow
	return mat

func _box(pos: Vector3, size: Vector3, mat: Material, pose := Transform3D.IDENTITY) -> void:
	var mesh := BoxMesh.new()
	mesh.size = size
	_append(mesh, pose * Transform3D(Basis.IDENTITY, pos), mat)

func _beam(a: Vector3, b: Vector3, width: float, depth: float, mat: Material, pose := Transform3D.IDENTITY) -> void:
	var path := b - a
	var rot := Basis(Vector3.BACK, atan2(-path.x, path.y))
	_box(Vector3.ZERO, Vector3(width, path.length(), depth), mat, pose * Transform3D(rot, (a + b) * 0.5))

func _cylinder(pos: Vector3, radius: float, depth: float, mat: Material, sides := 16, pose := Transform3D.IDENTITY) -> void:
	var mesh := CylinderMesh.new()
	mesh.height = depth
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.radial_segments = sides
	mesh.rings = 0
	_append(mesh, pose * Transform3D(Basis(Vector3.RIGHT, PI / 2.0), pos), mat)

func _append(mesh: PrimitiveMesh, pose: Transform3D, mat: Material) -> void:
	if not _batches.has(mat):
		var batch := SurfaceTool.new()
		batch.begin(Mesh.PRIMITIVE_TRIANGLES)
		_batches[mat] = batch
	_batches[mat].append_from(mesh, 0, pose)

func _flush(parent: Node3D) -> void:
	var merged := ArrayMesh.new()
	for mat in _batches:
		var batch: SurfaceTool = _batches[mat]
		batch.set_material(mat)
		batch.commit(merged)
	var instance := MeshInstance3D.new()
	instance.mesh = merged
	parent.add_child(instance)
	_batches.clear()
