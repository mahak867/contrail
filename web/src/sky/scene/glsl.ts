// The shaders of the 3D sky: air, land, clouds and rain. Kilometres; y is up, north is -z.
const NOISE = /* glsl */ `
uniform sampler2D noise;
/** Soft lumps, big to small, from one small picture that repeats. */
float lumps(vec2 p) { return texture2D(noise, p).r * .55 + texture2D(noise, p * 2.13 + .17).g * .28 + texture2D(noise, p * 4.7 + .41).b * .17; }
`;
const AIR = /* glsl */ `
uniform vec3 zenith, horizon, sunColour, sunAt; uniform float power, rain;
vec3 airTowards(vec3 d) {
  float up = max(d.y, 0.), s = max(dot(d, sunAt), 0.);
  vec3 c = mix(horizon, zenith, 1. - pow(1. - up, 7.));
  c += sunColour * (pow(s, 6.) * .1 + pow(s, 48.) * .22) * min(power, 1.6) * (1. - rain);
  return c;
}
`;
export const dome = {
  vertex: /* glsl */ `varying vec3 way; void main() { way = (modelMatrix * vec4(position, 0.)).xyz; vec4 p = projectionMatrix * viewMatrix * vec4(position * 400. + cameraPosition, 1.); gl_Position = p.xyww; }`,
  fragment: /* glsl */ `varying vec3 way; ${AIR}
void main() {
  vec3 d = normalize(way), c = airTowards(d);
  c += sunColour * smoothstep(.99985, .99997, dot(d, sunAt)) * 30. * (1. - rain);
  gl_FragColor = vec4(c, 1.);
  #include <tonemapping_fragment>
  #include <colorspace_fragment>
}`,
};
export const land = {
  vertex: /* glsl */ `uniform sampler2D high; uniform float top, half_; varying vec3 at;
void main() { vec2 uv = position.xz / (2. * half_) + .5; vec3 p = position; p.y = texture2D(high, vec2(uv.x, 1. - uv.y)).r * top; at = p; gl_Position = projectionMatrix * modelViewMatrix * vec4(p, 1.); }`,
  fragment: /* glsl */ `varying vec3 at; ${NOISE} ${AIR}
uniform sampler2D far_, near_, high; uniform float half_, inner, top, ground, fill, cover, time, dpr; uniform vec2 wind;
void main() {
  vec2 q = vec2(at.x, -at.z);
  vec3 c = texture2D(far_, q / (2. * half_) + .5).rgb;
  float edge = max(abs(q.x), abs(q.y)), close = 1. - smoothstep(inner * .72, inner * .98, edge);
  if (close > 0.) c = mix(c, texture2D(near_, q / (2. * inner) + .5).rgb, close);
  // The pictures are already lit, so hills get only a little more shape.
  vec2 uv = q / (2. * half_) + .5; float e = 1. / 256.;
  float hx = texture2D(high, uv + vec2(e, 0.)).r - texture2D(high, uv - vec2(e, 0.)).r, hy = texture2D(high, uv + vec2(0., e)).r - texture2D(high, uv - vec2(0., e)).r;
  vec3 n = normalize(vec3(-hx * top * 2.4, 2. * e * 2. * half_, hy * top * 2.4));
  float hill = clamp(dot(n, sunAt) / max(sunAt.y, .2), .55, 1.35);
  float dark = dot(c, vec3(.33)), water = smoothstep(.004, .02, c.b - c.r) * (1. - smoothstep(.03, .09, c.r)) * step(texture2D(high, uv).r, .004);
  vec3 look = normalize(at - cameraPosition);
  c *= (sunColour * min(power, 3.2) * .3 * hill + mix(vec3(1.), horizon, .35) * fill * .42) * ground;
  // Wet ground is darker and gives back some of the sky.
  c *= 1. - .2 * rain;
  // Small waves: they move, and break the sun up on the sea.
  vec2 w1 = texture2D(noise, q * .21 + time * vec2(.004, .0025)).rg - .5, w2 = texture2D(noise, q * .83 - time * vec2(.006, -.004)).gb - .5;
  float calmer = 1. / (1. + pow(length(at - cameraPosition) / 70., 3.));   // far off, waves are finer than a pixel
  vec3 wave = normalize(vec3((w1 + w2).x * .22 * calmer, 1., (w1 + w2).y * .22 * calmer));
  float bend = pow(1. - max(dot(-look, wave), 0.), 4.);
  vec3 back = reflect(look, wave);
  float shine = max(dot(back, sunAt), 0.);
  c = mix(c, c * .55 + airTowards(back) * (.1 + .7 * bend), water * .85);
  c += sunColour * water * (pow(shine, 160.) * 1.5 + pow(shine, 22.) * .16) * min(power, 2.);
  float puddle = smoothstep(.52, .7, lumps(q * .11)) * rain * (1. - water);
  c = mix(c, airTowards(back) * .5, puddle * (.12 + .5 * bend) + rain * .06);
  // Clouds put shade on the ground, where the sun would.
  if (cover > 0.) { vec2 s = q + vec2(sunAt.x, -sunAt.z) / max(sunAt.y, .25) * 1.9; float l = lumps((s + wind * time) * .019); c *= 1. - .5 * smoothstep(1. - cover, 1. - cover + .16, l) * (1. - rain * .6) * min(1., power); }
  // Air between here and there. The land ends in it, not at an edge.
  float d = length(at.xz), away = length(at - cameraPosition);
  float haze = 1. - exp(-pow(away / 205., 2.4) * (1. + rain * 2.6));
  haze = max(haze, smoothstep(half_ * .78, half_ * .99, d));
  c = mix(c, airTowards(normalize(vec3(look.x, .0, look.z))), haze);
  gl_FragColor = vec4(c, 1.);
  #include <tonemapping_fragment>
  #include <colorspace_fragment>
}`,
};
/** Clouds are a stack of thin see-through sheets: each is cut a little smaller than the one below, which reads as a round top. */
export const cloud = {
  vertex: /* glsl */ `attribute float layer; varying vec3 at; varying float up; uniform float base, thick; void main() { up = layer; at = vec3(position.x, base + layer * thick, position.z); gl_Position = projectionMatrix * viewMatrix * vec4(at, 1.); }`,
  fragment: /* glsl */ `varying vec3 at; varying float up; ${NOISE} ${AIR}
uniform float cover, time, half_, fill; uniform vec2 wind;
float at_(vec2 q) { return lumps(q * .019) + (texture2D(noise, q * .16).r - .5) * .12 + (texture2D(noise, q * .47).g - .5) * .05; }
void main() {
  vec2 q = vec2(at.x, -at.z) + wind * time;
  float cut = 1. - cover + .3 * pow(up, 1.7) + .05 * (1. - up) * (1. - up), l = at_(q), a = smoothstep(cut, cut + .055, l);
  if (a < .01) discard;
  // Lit where there is less cloud towards the sun.
  float to = at_(q + normalize(vec2(sunAt.x, -sunAt.z) + 1e-4) * .9), lit = clamp(.62 + (l - to) * 3.6 + up * .5, 0., 1.);
  vec3 c = mix(mix(zenith, horizon, .55) * .62 * fill, sunColour * (.34 + .2 * power) + horizon * .25, lit);
  c = mix(c, horizon * mix(.55, 1.5, up), rain * .85);
  float d = length(at.xz), away = length(at - cameraPosition);
  a *= (1. - smoothstep(half_ * .55, half_ * .95, d)) * .42;
  c = mix(c, airTowards(normalize(vec3(at.x - cameraPosition.x, 0., at.z - cameraPosition.z))), 1. - exp(-pow(away / 205., 2.4)));
  gl_FragColor = vec4(c, a);
  #include <tonemapping_fragment>
  #include <colorspace_fragment>
}`,
};
/** Rain seen from outside: grey curtains hanging under the cloud, blown a little sideways. */
export const curtain = {
  vertex: /* glsl */ `varying vec2 v; varying vec3 at; void main() { v = uv; vec4 p = modelMatrix * instanceMatrix * vec4(position, 1.); at = p.xyz; gl_Position = projectionMatrix * viewMatrix * p; }`,
  fragment: /* glsl */ `varying vec2 v; varying vec3 at; ${NOISE} ${AIR} uniform float time, half_;
void main() {
  float s = texture2D(noise, vec2(v.x * 1.3 + at.x * .013 + v.y * .12, v.y * .05 + time * .05)).r * .6 + texture2D(noise, vec2(v.x * 4.1 + v.y * .3, v.y * .09 + time * .11)).g * .4;
  float a = smoothstep(.38, .78, s) * smoothstep(0., .3, v.x) * smoothstep(1., .7, v.x) * smoothstep(1., .82, v.y) * smoothstep(-.05, .35, v.y) * rain * .62;
  a *= 1. - smoothstep(half_ * .5, half_ * .85, length(at.xz));
  gl_FragColor = vec4(horizon * .95, a);
  #include <tonemapping_fragment>
  #include <colorspace_fragment>
}`,
};
/** A line in the air that keeps its width on the screen: trails and height lines. */
export const ribbon = {
  vertex: /* glsl */ `attribute vec3 next; attribute vec2 edge; attribute float shade; uniform vec2 screen; uniform float width; varying float a; varying float side;
void main() {
  vec4 p = projectionMatrix * modelViewMatrix * vec4(position, 1.), n = projectionMatrix * modelViewMatrix * vec4(next, 1.);
  vec2 d = normalize((n.xy / n.w - p.xy / p.w) * screen + 1e-5) * edge.y; p.xy += vec2(-d.y, d.x) * edge.x * width / screen * p.w; a = shade; side = edge.x; gl_Position = p;
}`,
  fragment: /* glsl */ `uniform vec3 colour; uniform float strength; varying float a; varying float side; void main() { gl_FragColor = vec4(colour, a * strength * (1. - side * side)); }`,
};
export const shadow = {
  vertex: /* glsl */ `varying vec2 v; void main() { v = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }`,
  /** The higher the plane, the softer its shadow. */
  fragment: /* glsl */ `varying vec2 v; uniform sampler2D shape; uniform float soft, strength; void main() { float a = 0.; for (int x = -1; x < 2; x++) for (int y = -1; y < 2; y++) a += texture2DLodEXT(shape, v + vec2(x, y) * exp2(soft) / 256., soft).a; gl_FragColor = vec4(0., .01, .03, a / 9. * strength); }`,
};
/** The last step in rain: the picture is seen through wet glass, with rain falling in front of it. */
export const glass = {
  vertex: /* glsl */ `varying vec2 v; void main() { v = uv; gl_Position = vec4(position.xy, 0., 1.); }`,
  fragment: /* glsl */ `varying vec2 v; uniform sampler2D scene, drops, mist; uniform vec2 screen, lean; uniform float time, rain, still; uniform vec3 tint;
float hash(float n) { return fract(sin(n) * 43758.5453); }
/** One depth of falling rain: thin streaks, each column on its own beat. */
float fall(vec2 p, float cells, float pace, float len) {
  p.x += p.y * lean.x; p.x *= cells; float id = floor(p.x), f = fract(p.x) - .5, r = hash(id + cells);
  float y = fract(p.y * (.55 + r * .35) + time * pace * (.8 + r * .5) + r * 7.), t = smoothstep(1. - len, 1., y) * step(.42, hash(id * 1.7 + floor(p.y * (.55 + r * .35) + time * pace * (.8 + r * .5) + r * 7.)));
  return t * smoothstep(.5, .0, abs(f - (r - .5) * .4) * (screen.x / cells) / 1.1);
}
void main() {
  vec4 d = texture2D(drops, v); vec2 n = d.a > .01 ? (d.rg / max(d.a, .01) - .5) * 2. : vec2(0.);
  float wet = smoothstep(.25, .6, d.a);
  float fog = texture2D(mist, v).r * (1. - wet);
  vec2 at = v - n * wet * vec2(.085, .085 * screen.x / screen.y);
  vec3 c = texture2D(scene, at).rgb;
  if (fog > .02) { vec2 r = fog * 5. / screen; c = mix(c, (texture2D(scene, v + r).rgb + texture2D(scene, v - r).rgb + texture2D(scene, v + vec2(r.x, -r.y)).rgb + texture2D(scene, v + vec2(-r.x, r.y)).rgb) * .25, min(1., fog * 2.)); c = mix(c, tint, fog * .45); }
  float s = 0.; vec2 p = vec2(v.x * screen.x / 420., v.y * screen.y / 420.);
  if (still < .5) s = fall(p, 26., 1.5, .16) * .34 + fall(p + 3.1, 52., 1.15, .12) * .2 + fall(p + 7.7, 96., .85, .09) * .12;
  c = mix(c, tint * 1.2 + .16, s * rain * 1.25);
  // A bright spot up and to the left and a dark lower edge make a drop round.
  c += wet * (pow(max(dot(normalize(vec3(n, .75)), normalize(vec3(-.45, .6, .65))), 0.), 34.) * .75);
  c *= 1. - wet * smoothstep(.45, 1.1, length(n)) * .38;
  gl_FragColor = vec4(c, 1.);
}`,
};
