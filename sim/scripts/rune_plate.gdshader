shader_type spatial;
render_mode unshaded;

uniform vec3 tint : source_color;
// 0 idle, 1 target, 2 small rune hit, 3 activated
uniform int mode;

void fragment() {
	// Millimetres in the moving plate plane. RMUC 2027 figures 5-19 to 5-22.
	vec2 p = abs(UV - vec2(0.5)) * 308.0;
	float r = length(p);
	float aa = max(0.35, fwidth(r) * 0.5);
	if (r > 154.0) {
		discard;
	}
	float lit = 0.0;
	if (mode == 1) {
		float band = min(min(abs(r - 25.0), abs(r - 65.0)), abs(r - 125.0)) - 10.0;
		float along = max(p.x, p.y);
		float half_width = 17.5 - (150.0 - along) * 0.1228;
		float tick = max(min(p.x, p.y) - half_width, max(50.0 - along, r - 150.0));
		lit = 1.0 - smoothstep(-aa, aa, min(tick, band));
	} else if (mode >= 2) {
		float edge = mode == 2 ? 146.0 : 36.0;
		lit = 1.0 - smoothstep(4.5 - aa, 4.5 + aa, abs(r - edge));
	}
	float grooves = 0.5 + 0.5 * cos(6.283185 * r / 15.0);
	float dark = 0.021 + 0.020 * grooves * (1.0 - smoothstep(1.0, 5.0, aa));
	ALBEDO = mix(vec3(dark), tint * 1.25, lit);
}
