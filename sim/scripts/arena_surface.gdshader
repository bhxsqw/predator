shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

uniform vec4 tint : source_color;
uniform float panel = 1.0;
uniform float grain = 0.1;
uniform float sheen = 0.0;
uniform bool paving = false;
varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = mat3(MODEL_MATRIX) * NORMAL;
}

float hash(vec2 p) {
	vec3 a = fract(p.xyx * vec3(0.1031,0.11369,0.13787));
	a += dot(a, a.yzx + 19.19);
	return fract((a.x + a.y) * a.z);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 u = smoothstep(vec2(0.0), vec2(1.0), fract(p));
	return mix(mix(hash(i), hash(i + vec2(1.,0.)), u.x),
		mix(hash(i + vec2(0.,1.)), hash(i + vec2(1.,1.)), u.x), u.y);
}

// Fade detail to its mean when a pixel covers a whole noise cell. This keeps
// distant panels stable when the player drives or turns at grazing angles.
float filtered_noise(vec2 p, float frequency, float pixel_size) {
	float coverage = pixel_size * frequency;
	if (coverage >= 1.0) {
		return 0.5;
	}
	return mix(noise(p * frequency), 0.5, smoothstep(0.3, 1.0, coverage));
}

void fragment() {
	vec3 n = abs(world_normal);
	vec2 p = n.y > 0.65 ? world_pos.xz : vec2(n.x > n.z ? world_pos.z : world_pos.x, world_pos.y);
	// Work in metres so the same print and PVC grain continue across ramps.
	vec2 footprint = max(fwidth(p), vec2(0.00001));
	float pitch = max(footprint.x, footprint.y);
	float seam = 0.0;
	float sheet = 0.0;
	if (panel > 0.0) {
		vec2 span = vec2(panel * (paving ? 1.0 : 2.0), panel);
		vec2 uv = p / span;
		vec2 dist = abs(fract(uv + 0.5) - 0.5) * span;
		float width = paving ? 0.004 : 0.002;
		vec2 joint = (1.0 - smoothstep(vec2(0.0), footprint + width, dist))
				* min(vec2(1.0), vec2(width) / footprint);
		seam = max(joint.x, joint.y);
		sheet = hash(floor(uv)) - 0.5;
	}

	// Medium-scale wear stays visible in the overview after the finer
	// aggregate has faded. Rotate the octaves away from the panel grid.
	vec2 rotated = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * p;
	float patches = filtered_noise(rotated, 1.6, pitch) - 0.5;
	float mottling = filtered_noise(p, 5.7, pitch) - 0.5;
	float flecks = filtered_noise(rotated, 22.0, pitch) - 0.5;
	float tooth = filtered_noise(p, 103.0, pitch) - 0.5;
	float wear = filtered_noise(rotated * vec2(0.14, 1.0), 15.0, pitch) - 0.5;
	float surface = patches + 0.65 * mottling + 0.39 * flecks + 0.26 * tooth;
	float grain_mix = 0.10 * patches + 0.09 * mottling + 0.13 * flecks + 0.23 * tooth + 0.06 * wear;
	float variation = 1.0 + grain * (grain_mix + 0.22 * sheet);
	if (paving) {
		// Dark flecks in the aggregate and darker risers on the same CAD mesh.
		float scuffs = smoothstep(0.26, 0.54, -surface);
		float pits = smoothstep(0.30, 0.53, -tooth - 0.48 * flecks);
		variation -= grain * (0.13 * scuffs + 0.29 * pits);
		variation *= mix(0.60, 1.0, smoothstep(0.76, 1.0, n.y));
	} else if (panel > 0.0) {
		// The smooth vinyl picks up lighter rub marks from the wheels.
		variation += 0.16 * smoothstep(0.29, 0.45, surface);
	}
	variation *= 1.0 - 0.56 * seam;
	// Approximate the same linear contrast in the compatibility renderer.
	ALBEDO = tint.rgb * (OUTPUT_IS_SRGB ? sqrt(max(variation, 0.0)) : variation);
	ROUGHNESS = clamp(0.87 - sheen * 0.56 + grain * (0.14 * patches + 0.12 * wear + 0.08 * tooth), 0.48, 0.98);
	METALLIC = 0.0;
	SPECULAR = 0.17 + sheen * 0.21;
}
