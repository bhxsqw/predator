shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never, shadows_disabled;

uniform bool rolling = false;
uniform float motion = 0.0;

// Project a soft contact patch along the actual supporting plane. Reuse
// the ball's instance buffer and avoid per-pellet lights or shadow maps.
void vertex() {
	vec3 up = rolling ? vec3(0., 1., 0.) : INSTANCE_CUSTOM.xyz;
	vec3 across = normalize(cross(up, vec3(0.0, 0.0, 1.0)));
	vec3 along = cross(up, across);
	float near = 1.0 - smoothstep(3.0, 6.0, -MODELVIEW_MATRIX[3].z);
	VERTEX = 1.75 * near * (across * VERTEX.x + along * VERTEX.y) - up * 0.00765;
	if (rolling) {
		VERTEX += INSTANCE_CUSTOM.xyz * motion;
	}
}

void fragment() {
	vec2 d = UV * 2.0 - 1.0;
	ALBEDO = vec3(0.002, 0.004, 0.001);
	ALPHA = 0.80 * (1.0 - smoothstep(0.0, 0.87, dot(d, d)));
}
