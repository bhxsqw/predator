shader_type spatial;

// The local origin is the forward edge of the SM01 lid. Keep the mark
// registered to the shell as it rolls and the operator looks down.
uniform sampler2D sheet : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 badge_uv;
varying vec3 mm;

void vertex() {
	mm = VERTEX * 1000.0;
}

void fragment() {
	// Use the white ink of the client's red badge, excluding its red disc.
	vec2 uv = (mm.xz - vec2(0.0, 32.0)) / vec2(32.0, 40.0) + 0.5;
	vec4 badge = texture(sheet, badge_uv.xy + clamp(uv, 0.0, 1.0) * badge_uv.zw);
	float ink = smoothstep(0.18, 0.88, badge.g) * badge.a;
	bool fastener = mm.y > 0.3 && abs(mm.x) > 8.0;
	// Bevel edges catch more light than the recessed face of the latch.
	vec3 graphite = vec3(0.018, 0.024, 0.029);
	float edge = smoothstep(15.0, 15.6, abs(mm.x));
	graphite *= 1.0 + 0.55 * edge + 0.35 * smoothstep(0.0, 3.4, mm.y);
	ALBEDO = fastener ? vec3(0.51) : mix(graphite, vec3(0.65), ink);
	METALLIC = fastener ? 0.45 : 0.13;
	ROUGHNESS = fastener ? 0.3 : 0.64;
}
