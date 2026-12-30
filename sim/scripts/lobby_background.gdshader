shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled, depth_draw_never;

void vertex() {
	POSITION = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	POSITION.xy = VERTEX.xy * POSITION.w;
}
uniform vec2 center = vec2(0.66, 0.48);
uniform vec2 footprint = vec2(0.315, 0.315);
uniform float overhead = 0.0;

void fragment() {
	// A single blue-black finish. Fine dither keeps the low tones clean
	// on an 8-bit display. All markings are behind the real 3D scene.
	vec2 p = (SCREEN_UV - center) / footprint;
	float r = length(p);
	vec3 base = vec3(0.084, 0.119, 0.150);
	float lift = 1.0 - smoothstep(0.1, 1.55, r);
	base += vec3(0.035, 0.049, 0.060) * lift;
	vec2 ticks = vec2(atan(p.y, p.x) * 38.197186, r);
	float dial = smoothstep(0.951,0.955,r) * (1.0-smoothstep(0.98,0.984,r));
	float marks = (1.0 - smoothstep(0.012,0.073,abs(fract(ticks.x)-0.5))) * dial;
	float rim = 1.0 - smoothstep(0.0004, 0.0025, abs(r - 1.0));
	float ring = 1.0 - smoothstep(0.0003, 0.0024, abs(r - 0.80));
	base += vec3(0.105,0.152,0.180) * (rim * 0.31 + marks * 0.49 + ring * 0.14) * (1.0 - overhead * 0.35);
	float noise = fract(52.982 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
	base += noise * 0.016;
	ALBEDO = OUTPUT_IS_SRGB ? base : pow(base, vec3(1.84));
}
