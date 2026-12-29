shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

uniform vec4 tint : source_color;
uniform float panel = 1.0;
uniform float grain = 0.1;
uniform float sheen = 0.0;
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
		vec2 span = vec2(panel * 2.0, panel);
		vec2 uv = p / span;
		vec2 dist = abs(fract(uv + 0.5) - 0.5) * span;
		vec2 joint = (1.0 - smoothstep(vec2(0.0004), footprint + 0.0018, dist))
				* min(vec2(1.0), vec2(0.0025) / footprint);
		seam = max(joint.x, joint.y);
		sheet = hash(floor(uv)) - 0.5;
	}

	float patches = filtered_noise(p, 2.4, pitch) - 0.5;
	float flecks = filtered_noise(p, 47.0, pitch) - 0.5;
	float tooth = filtered_noise(p, 164.0, pitch) - 0.5;
	vec2 scuff = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * p;
	float wear = filtered_noise(scuff * vec2(0.18, 1.0), 11.0, pitch) - 0.5;
	float grain_mix = 0.15 * patches + 0.21 * flecks + 0.46 * tooth + 0.08 * wear;
	float variation = 1.0 + grain * (grain_mix + 0.095 * sheet);
	ALBEDO = tint.rgb * variation * (1.0 - 0.24 * seam);
	ROUGHNESS = clamp(0.87 - sheen * 0.45 + grain * (0.065 * patches + 0.09 * wear + 0.06 * tooth), 0.52, 0.98);
	METALLIC = 0.0;
	SPECULAR = 0.17 + sheen * 0.21;
}
