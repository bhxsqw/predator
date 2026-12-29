shader_type spatial;
render_mode cull_disabled, unshaded, shadows_disabled, depth_draw_never;

// Fine steel wire between the existing posts. Use world metres so adjacent
// panels and both slopes meet without a texture seam at the centre line.
varying vec2 net;

void vertex() {
	vec3 p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float run = abs(NORMAL.x) > 0.5 ? p.z : p.x;
	net = vec2(run + p.y, run - p.y) / 0.125;
}

void fragment() {
	vec2 d = abs(fract(net + 0.5) - 0.5);
	vec2 pixel = max(fwidth(net), vec2(0.0001));
	vec2 wire = (1.0 - smoothstep(vec2(0.01), vec2(0.01) + pixel, d))
			* min(vec2(1.0), vec2(0.045) / pixel);
	float fade = 1.0 - smoothstep(0.24, 0.95, max(pixel.x, pixel.y));
	ALBEDO = vec3(0.052, 0.058, 0.066);
	ALPHA = max(wire.x, wire.y) * fade * 0.66;
}
