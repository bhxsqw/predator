shader_type spatial;
render_mode unshaded, cull_back;
uniform float span = 44.0;
uniform int side = 0;

float band(float v, float centre, float half_width) {
	return 1.0 - smoothstep(half_width, half_width + max(fwidth(v),0.001), abs(v-centre));
}

void fragment() {
	float x = UV.x * span;
	float y = (1.0-UV.y)*14.0 - 1.0;
	float v = abs(fract(x/3.2) - 0.5);
	vec3 red = vec3(0.53,0.12,0.11);
	vec3 blue = vec3(0.08,0.25,0.53);
	vec3 accent = side == 1 ? red : (side == 3 ? blue : mix(red,blue,side == 0 ? UV.x : 1.0-UV.x));
	vec3 steel = vec3(0.10,0.108,0.128);
	vec3 light = vec3(0.73,0.77,0.84);
	vec3 col = steel * (0.62 + 0.38*cos(0.58*y) + 0.28*v);
	// Recessed vertical panels, ribbon boards, gantry and banks of fixtures.
	col *= 1.0 - 0.55*band(v,0.49,0.018);
	col += steel * (0.38*band(v,0.45,0.01) + 0.7*band(y,5.1,0.08));
	col = mix(col,vec3(0.067,0.075,0.093),band(y,3.56,0.63));
	// Neutral LED ribbon over the fascia. Keep the saturated team colours
	// below it so the upper part of the hall stays clear behind the targets.
	float ribbon = band(y,4.22,0.065) * (1.0 - band(v,0.49,0.013));
	vec3 strip = mix(vec3(0.21,0.23,0.32),vec3(0.68,0.66,0.64),band(v,0.13,0.13));
	col += strip * (ribbon + 0.21 * exp(-4.8 * abs(y-4.22)));
	col += accent * 0.50 * band(y,2.91,0.023);
	col += steel * band(y,6.3,0.5) * (0.3 + 0.4*band(fract(x+y),0.5,0.06));
	float lamps = band(v,0.20,0.16) * band(y,6.3,0.07) * band(fract(x*4.0),0.5,0.36);
	float spill = exp(-2.7 * abs(y-6.3)) * (1.0 - smoothstep(0.12,0.32,abs(v-0.20)));
	col += light * (lamps + 0.24 * spill + 0.08 * exp(-0.72 * abs(y-6.3)));
	col += accent * (0.55 * band(y,1.1,0.036)+0.10*exp(-2.0*abs(y-1.1)));
	col += light*0.25*band(v,0.0,0.012)*band(y,1.84,0.52);
	col = mix(col,vec3(0.079,0.087,0.11),smoothstep(7.0,13.0,y));
	ALBEDO = OUTPUT_IS_SRGB ? col : pow(col,vec3(2.2));
}
