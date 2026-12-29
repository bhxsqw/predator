shader_type sky;

// A dark indoor ceiling for the camera and broad banks of luminaires in the
// reflection probe. The banks are baked into the sky once, never shadow maps.
void sky() {
	vec3 d = EYEDIR;
	float elevation = max(d.y, 0.0);
	vec3 room = mix(vec3(0.004, 0.005, 0.008), vec3(0.012, 0.014, 0.019), elevation);
	if (AT_CUBEMAP_PASS) {
		vec2 ceiling = d.xz / max(d.y, 0.15);
		vec2 row = abs(fract(ceiling * vec2(0.75, 1.25) + vec2(0.5, 0.0)) - 0.5);
		float lights = (1.0 - smoothstep(0.035, 0.125, row.y))
				* (1.0 - smoothstep(0.35, 0.47, row.x)) * smoothstep(0.24, 0.68, elevation);
		room += vec3(0.94, 0.97, 1.0) * (0.022 + 0.085 * elevation + 1.1 * lights);
	}
	COLOR = room;
}
