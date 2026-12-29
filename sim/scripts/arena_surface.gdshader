shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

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
	vec2 tile = p / panel;
	vec2 dist = abs(fract(tile + 0.5) - 0.5);
	vec2 footprint = max(fwidth(tile), vec2(0.0001));
	vec2 seam = (1.0 - smoothstep(vec2(0.0), footprint + 0.002, dist)) * min(vec2(1.0), vec2(0.005) / footprint);
	float pixel_size = max(footprint.x, footprint.y) * panel;
	float brushed = 0.48 * filtered_noise(p, 3.5, pixel_size)
		+ 0.34 * filtered_noise(p, 14.0, pixel_size)
		+ 0.18 * filtered_noise(p, 82.0, pixel_size);
	float variation = 1.0 + grain * (brushed - 0.5 + 0.4 * (hash(floor(tile)) - 0.5));
	ALBEDO = tint.rgb * variation * (1.0 - 0.28 * max(seam.x, seam.y));
	ROUGHNESS = 0.88 - sheen * 0.37 + 0.09 * (brushed - 0.5);
	METALLIC = sheen * 0.42;
	SPECULAR = 0.26;
}
