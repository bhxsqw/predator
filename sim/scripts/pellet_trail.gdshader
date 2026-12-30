shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;

// Short exposure along the projected flight direction. Looking straight
// down the barrel should show the ball itself, with no tail over its face.
void vertex() {
	vec3 axis = MODELVIEW_MATRIX[2].xyz;
	vec2 across = vec2(-axis.y, axis.x) / max(length(axis.xy), 0.0001);
	vec3 offset = axis * (0.004 + UV.y * 0.064) + vec3(across * (UV.x - 0.5) * 0.014, 0.0);
	POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX[3] + vec4(offset, 0.0));
}

void fragment() {
	float glow = (1.0 - smoothstep(0.0, 0.5, abs(UV.x - 0.5))) * (1.0 - UV.y);
	ALBEDO = vec3(0.24, 0.96, 0.006);
	ALPHA = 0.62 * glow * glow;
}
