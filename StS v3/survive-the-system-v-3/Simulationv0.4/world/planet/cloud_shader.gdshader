shader_type spatial;
// Fake clouds for the little-planet world.
//  - A flat sheet at cloud height, bent onto the planet with exactly the same sphere as the
//    world (curve(), like the sprites), and cut at the same horizon (planet_limit): never
//    the same clouds twice (the wrapped copy from the far side of the world).
//  - Procedural noise in WORLD coordinates, periodic on the world size: clouds stay put
//    when the camera moves and tile seamlessly across the wrap-around borders.
//  - A clear hole above the player so the top-down views are never blocked.
// Driven by CloudLayer.gd (center, world size, wind drift).
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled;

global uniform float planet_radius;              // the Shader Global you already set (0 = flat)

uniform vec3 wrap_center = vec3(0.0);            // camera.get_wrap_center(), set by the script
// Where the sheet is (view center x / z, cloud height y), set by the script. The node itself
// never moves: placing the sheet here changes in the same frame as wrap_center (no flicker).
uniform vec3 sheet_center = vec3(0.0);
uniform vec2 world_size = vec2(512.0);           // WorldWrap.size (x, z), set by the script
uniform vec2 cloud_offset = vec2(0.0);           // wind drift, set by the script
uniform float view_limit = 0.0;                  // the planet's visible radius (0 = none), set by the script

group_uniforms shape;
uniform float cloud_scale = 60.0;                // size of one cloud (world units)
uniform float coverage : hint_range(0.0, 1.0) = 0.45;   // 0 = clear sky, 1 = overcast
uniform float softness : hint_range(0.01, 0.5) = 0.12;  // edge blur
uniform int octaves : hint_range(1, 6) = 4;      // detail levels (cost)
uniform float detail : hint_range(0.0, 1.0) = 0.5;      // strength of the small details

group_uniforms look;
uniform vec4 light_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 shade_color : source_color = vec4(0.60, 0.64, 0.74, 1.0);
uniform float opacity : hint_range(0.0, 1.0) = 0.85;
uniform vec2 sun_dir = vec2(0.6, 0.4);           // on the ground plane (x, z)
uniform float self_shadow : hint_range(0.0, 2.0) = 1.0; // darker side away from the sun

group_uniforms fade;
uniform float clear_radius = 18.0;               // hole above the player (0 = none)
uniform float fade_start = 130.0;                // far fade (set by the script from its radius)
uniform float fade_end = 220.0;

varying vec2 v_xz;          // world position (before bending): where the noise is read
varying float v_dist;       // horizontal distance to the view center


// Same sphere as the world's curve(): touches the ground (y = 0) at wrap_center,
// heights above the ground stay heights.
vec3 curve(vec3 p) {
	if (planet_radius <= 0.0) return p;
	vec2 d = p.xz - wrap_center.xz;
	float dist = length(d);
	if (dist < 1e-5) return p;
	float a = dist / planet_radius;
	vec2 dir = d / dist;
	vec3 up = vec3(dir.x * sin(a), cos(a), dir.y * sin(a));
	return vec3(wrap_center.x, -planet_radius, wrap_center.z) + up * (planet_radius + p.y);
}


float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

// Value noise that repeats every `period` cells (seamless on the wrapped world)
float vnoise(vec2 p, vec2 period) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash(mod(i, period));
	float b = hash(mod(i + vec2(1.0, 0.0), period));
	float c = hash(mod(i + vec2(0.0, 1.0), period));
	float d = hash(mod(i + vec2(1.0, 1.0), period));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p, vec2 period) {
	float sum = 0.0;
	float amp = 0.5;
	float norm = 0.0;
	for (int k = 0; k < 6; k++) {
		if (k >= octaves) { break; }
		sum += vnoise(p, period) * amp;
		norm += amp;
		p *= 2.0;
		period *= 2.0;            // each octave still tiles on the world size
		amp *= detail;
	}
	return sum / max(norm, 1e-4);
}

// 0 = clear sky, 1 = thick cloud, at a world position
float density(vec2 xz) {
	vec2 period = max(round(world_size / cloud_scale), vec2(1.0));   // whole cells per world
	vec2 p = (xz + cloud_offset) / world_size * period;
	float n = fbm(p, period);
	float edge = 1.0 - coverage;
	return smoothstep(edge - softness, edge + softness, n);
}


void vertex() {
	vec3 wp = VERTEX + sheet_center;          // the plane's vertex, around the view, at cloud height
	v_xz = wp.xz;
	v_dist = length(wp.xz - wrap_center.xz);
	// Same bend as the world (a sphere). The node has no rotation / scale: local = world - its position.
	VERTEX = curve(wp) - MODEL_MATRIX[3].xyz;
}


void fragment() {
	float dens = density(v_xz);
	if (dens < 0.002) { discard; }

	// Fake lighting: the side facing away from the sun is darker
	vec2 toward_sun = normalize(sun_dir + vec2(1e-5)) * cloud_scale * 0.15;
	float occl = clamp(density(v_xz + toward_sun) - dens * 0.6, 0.0, 1.0);
	vec3 col = mix(light_color.rgb, shade_color.rgb, clamp(occl * self_shadow, 0.0, 1.0));
	col = mix(col, shade_color.rgb, (1.0 - dens) * 0.25);   // thin edges a bit greyer

	float a = dens * opacity;
	a *= 1.0 - smoothstep(fade_start, fade_end, v_dist);            // far: fade out
	if (view_limit > 0.0) {
		// Past the planet's horizon: the wrapped copy of nearer clouds, never shown
		a *= 1.0 - smoothstep(view_limit * 0.85, view_limit, v_dist);
	}
	if (clear_radius > 0.0) {
		a *= smoothstep(clear_radius, clear_radius * 2.0, v_dist);   // near: hole above the player
	}

	ALBEDO = col;
	ALPHA = a;
}