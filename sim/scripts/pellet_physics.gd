extends RefCounted
## SI units. The live shot and its spent visual use the same midpoint step.
## Nominal 90 Shore A TPU ball: 16.8 +/- 0.2 mm, 3.2 +/- 0.1 g.

const DIAMETER_M := 0.0168
const RADIUS_M := DIAMETER_M * 0.5
const MASS_KG := 0.0032
const GRAVITY := 9.81
const AIR_DENSITY := 1.225
# Smooth sphere estimate near Re ~ 3e4, not a measured TPU coefficient.
# NASA NTRS 19750005814, Table 4. Also used by native/rmuc_native.cpp.
const DRAG_COEFF := 0.47
const DRAG_PER_M := 0.5 * AIR_DENSITY * DRAG_COEFF * PI * RADIUS_M * RADIUS_M / MASS_KG

static func acceleration(v: Vector3) -> Vector3:
	return Vector3.DOWN * GRAVITY - v * (DRAG_PER_M * v.length())

static func midpoint(v: Vector3, dt: float) -> Vector3:
	return v + acceleration(v) * (0.5 * dt)

# Low-cost lead for the gimbal. Integrate quadratic drag along the sight
# line, with gravity as a perturbation perpendicular to that line.
static func flight_time(distance: float, speed: float) -> float:
	return (exp(DRAG_PER_M * distance) - 1.0) / (DRAG_PER_M * speed)

static func drop(distance: float, speed: float) -> float:
	var x := 2.0 * DRAG_PER_M * distance
	return GRAVITY * (exp(x) - 1.0 - x) / (4.0 * DRAG_PER_M * DRAG_PER_M * speed * speed)

static func aim_pitch(horizontal: float, height: float, speed: float) -> float:
	var rise := height
	for i in 2:
		rise = height + drop(Vector2(horizontal, rise).length(), speed)
	return atan2(rise, maxf(horizontal, 0.01))
