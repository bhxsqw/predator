shader_type spatial;
render_mode cull_disabled;

uniform vec2 radial;
uniform vec3 tint : source_color;
uniform float progress;
uniform bool target;
uniform bool complete;
uniform float phase;
varying vec2 local;

void vertex() {
	local = vec2(dot(VERTEX.xy, vec2(radial.y, -radial.x)), dot(VERTEX.xy, radial));
}

void fragment() {
	// The CAD light diffuser includes the spine, perimeter rails and plate surround.
	float x = abs(local.x);
	float y = local.y;
	float lit = 0.0;
	if (y > 0.535) {
		lit = complete ? 1.0 : 0.0;
	} else if (target && x < 0.031) {
		// Outward chevrons along the spine, independent of rotor direction.
		float wave = (y + 0.6 * x) / 0.039 - phase;
		float aa = min(0.5, max(fwidth(wave) * 0.5, 0.025));
		lit = 1.0 - smoothstep(0.17 - aa, 0.17 + aa, abs(fract(wave) - 0.5));
	} else if (y < 0.151 + 0.39 * progress) {
		lit = 1.0;
	}
	ALBEDO = mix(vec3(0.014, 0.016, 0.020), tint * 0.28, lit);
	ROUGHNESS = 0.65;
	EMISSION = tint * lit * 1.15;
}
