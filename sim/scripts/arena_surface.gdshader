shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

uniform vec4 tint : source_color;
uniform sampler2D grain_map : repeat_enable, filter_linear_mipmap_anisotropic;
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

void fragment() {
	vec3 n = abs(world_normal);
	vec2 p = n.y > 0.65 ? world_pos.xz : vec2(n.x > n.z ? world_pos.z : world_pos.x, world_pos.y);
	// Work in metres so the same print and PVC grain continue across ramps.
	vec2 footprint = max(fwidth(p), vec2(0.00001));
	float seam = 0.0;
	float sheet = 0.0;
	if (panel > 0.0) {
		vec2 span = vec2(panel * (paving ? 1.0 : 2.0), panel);
		vec2 uv = p / span;
		vec2 dist = abs(fract(uv + 0.5) - 0.5) * span;
		// Integrate the joint across the pixel footprint at shallow angles.
		float width = paving ? 0.0035 : 0.002;
		vec2 joint = clamp((0.5 * (width + footprint) - dist) / footprint,
				vec2(0.0), min(vec2(1.0), vec2(width) / footprint));
		seam = max(joint.x, joint.y);
		sheet = (hash(floor(uv)) - 0.5) * (1.0 - smoothstep(0.25, 1.0, max(footprint.x, footprint.y) / panel));
	}

	// Filter each scale independently. Keep the fine roll marks subtle so
	// the ground does not change colour as the smallest details blend away.
	vec2 rotated = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * p;
	float wash = texture(grain_map, rotated / 9.6).r - 0.5;
	float finish = texture(grain_map, p / 2.75).r - 0.5;
	float grain_detail = texture(grain_map, rotated / 0.41).r - 0.5;
	float wear = texture(grain_map, p * vec2(0.31, 1.92)).r - 0.5;
	float variation = 1.0 + grain * (0.23 * wash + 0.21 * finish + 0.19 * grain_detail
			+ 0.09 * wear + 0.15 * sheet);
	if (paving) {
		variation *= mix(0.60, 1.0, smoothstep(0.76, 1.0, n.y));
	} else if (panel > 0.0) {
		variation += 0.10 * smoothstep(0.05, 0.32, wash + 0.6 * wear);
	}
	variation *= 1.0 - 0.37 * seam;
	ALBEDO = tint.rgb * (OUTPUT_IS_SRGB ? sqrt(max(variation, 0.0)) : variation);
	ROUGHNESS = clamp(0.79 - sheen * 0.52 + grain * (0.19 * wash + 0.15 * wear + 0.09 * grain_detail), 0.48, 0.98);
	METALLIC = 0.0;
	SPECULAR = 0.17 + sheen * 0.21;
}
