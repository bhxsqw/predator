shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform bool bouncing = false;
uniform bool resting = false;
uniform float motion = 0.0;
uniform float clock_s = 0.0;
varying vec3 support;
varying float charge;

void vertex() {
	charge = 1.0;
	if (resting) {
		// A camera-facing diameter with a spherical normal. The ground normal
		// stays in view space so the dark contact edge follows sloping decks.
		MODELVIEW_MATRIX = mat4(vec4(1.,0.,0.,0.), vec4(0.,1.,0.,0.),
			vec4(0.,0.,1.,0.), MODELVIEW_MATRIX[3]);
		support = mat3(VIEW_MATRIX) * INSTANCE_CUSTOM.xyz;
		charge = 0.17 * exp(-0.52 * max(0., clock_s - INSTANCE_CUSTOM.w));
	} else if (bouncing) {
		VERTEX += INSTANCE_CUSTOM.xyz * motion;
		charge = 0.17 + 0.62 * exp(-3.5 * INSTANCE_CUSTOM.w);
	}
}

void fragment() {
	float contact = 1.0;
	if (resting) {
		vec2 p = (UV - 0.5) * vec2(2.0, -2.0);
		float r2 = dot(p, p);
		if (r2 > 1.0) { discard; }
		NORMAL = vec3(p, sqrt(max(0.0, 1.0 - r2)));
		contact = smoothstep(-1.0, -0.2, dot(NORMAL, support));
	}
	// Satin TPU. A subdued green edge keeps the spherical silhouette
	// visible while the charged yellow-green core blooms at launch.
	float facing = max(0.0, dot(NORMAL, VIEW));
	ALBEDO = mix(vec3(0.09, 0.48, 0.004), vec3(0.34, 0.92, 0.009), facing) * (0.35 + 0.65 * contact);
	ROUGHNESS = 0.39;
	SPECULAR = 0.42;
	EMISSION = vec3(0.12, 1.0, 0.004) * (0.11 + 1.65 * charge) * (0.15 + 0.85 * facing) * contact;
}
