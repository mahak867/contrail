// The satellite globe: NASA's Blue Marble wrapped round a sphere by the graphics chip, in the sunlight of this moment.
// Where it is day, twilight or night comes from the sun's real place over the Earth; where it is dark, NASA's picture of
// the lights at night shows through. One small picture shows first; sharper pieces follow when the view is close enough
// to need them. Nothing here loads until satellite is opened.
import { subsolarPoint, type Coord } from "../core/geo";
import type { Camera, Size } from "./logic";

/** As close as the pictures stay clear: about two screen pixels for each of theirs. */
export const CLOSEST = 2_000;
const BASE = 2048, SHARP = { w: 5400, h: 2700, side: 1350, across: 4, down: 2 };
/** How far off, in Earth's radii, the viewer stands for the sun to come out from behind the edge: it does when the middle
 *  of the night is about 15 degrees from the middle of the view. */
const AWAY = Math.sqrt(4 * 4 - 1);
const VERT = `#version 300 es
in vec2 at; void main() { gl_Position = vec4(at, 0.0, 1.0); }`;
// In here the height of the sun is its sine: 0 on the horizon, 1 overhead, -0.1 at six degrees below, when lamps are on.
const FRAG = `#version 300 es
precision highp float;
uniform vec2 middle; uniform float radius, tall, near, lit; uniform mat3 turn; uniform vec3 sun, star; uniform sampler2D whole, sharp, lamps; uniform float have[8];
out vec4 colour;
const float PI = 3.14159265359;
const vec3 SKY = vec3(0.42, 0.68, 1.0), DUSK = vec3(0.98, 0.58, 0.36);
vec3 airAt(float up) { return mix(DUSK, SKY, smoothstep(-0.08, 0.2, up)); }
// Smooth between the picture's points: seen close, the chip's own way shows as small diamonds round every town.
float lampsNear(vec2 uv) {
  vec2 size = vec2(textureSize(lamps, 0)), p = uv * size - 0.5, f = fract(p), at = floor(p);
  vec2 a = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0, b = (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0, d = f * f * f / 6.0, c = 1.0 - a - b - d;
  vec2 g = a + b, h = c + d, lo = (at + b / g - 0.5) / size, hi = (at + 1.5 + d / h) / size;
  return g.y * (g.x * textureLod(lamps, lo, 0.0).r + h.x * textureLod(lamps, vec2(hi.x, lo.y), 0.0).r) + h.y * (g.x * textureLod(lamps, vec2(lo.x, hi.y), 0.0).r + h.x * textureLod(lamps, hi, 0.0).r);
}
void main() {
  vec2 p = vec2(gl_FragCoord.x - middle.x, gl_FragCoord.y - (tall - middle.y)) / radius;
  float r = length(p), edge = 1.5 / radius, inside = 1.0 - smoothstep(1.0 - edge, 1.0 + edge, r);
  vec3 here = transpose(turn) * sun, c = vec3(0.0), beyond = vec3(0.0);
  if (inside < 1.0) {
    // A thin line of air round the edge, bright where the sun reaches it.
    float up = dot(p, here.xy) / r;
    beyond = airAt(up) * exp(-max(r - 1.0, 0.0) * 42.0) * (0.05 + 0.55 * smoothstep(-0.22, 0.25, up));
  }
  if (inside > 0.0) {
    float z = sqrt(max(0.0, 1.0 - min(1.0, r * r))), rim = max(0.0, 1.0 - z);
    vec3 seen = vec3(p, z), n = turn * seen;
    vec2 uv = vec2(atan(n.x, n.z) / (2.0 * PI) + 0.5, 0.5 - asin(clamp(n.y, -1.0, 1.0)) / PI);
    // The level is worked out here, not left to the chip, which would see a jump at the date line and draw a seam.
    float exact = log2(${BASE}.0 / (2.0 * PI * radius * max(z, 0.12))), level = max(0.0, exact);
    c = textureLod(whole, uv, level).rgb;
    int piece = int(min(uv.y * 2.0, 1.0)) * 4 + int(min(uv.x * 4.0, 3.0));
    c = mix(c, textureLod(sharp, uv, 0.0).rgb, near * have[piece] * smoothstep(0.12, 0.3, z));
    float up = dot(n, sun), water = smoothstep(0.02, 0.05, c.b - c.r) * (1.0 - smoothstep(0.2, 0.3, c.r));
    // Brightest under the sun and dimmer towards evening, a little warm as it sets, then a blue dark with the land just showing.
    float low = (up - 0.04) / 0.075;
    vec3 day = c * (0.6 + 0.5 * pow(max(up, 0.0), 0.7)) * (1.0 + vec3(0.12, -0.03, -0.16) * exp(-low * low));
    vec3 night = c * vec3(0.075, 0.1, 0.17) + vec3(0.004, 0.008, 0.02);
    c = mix(night, day, smoothstep(-0.07, 0.2, up));
    // Lamps come on through twilight.
    float dark = (1.0 - smoothstep(-0.12, -0.01, up)) * smoothstep(0.05, 0.3, z) * lit;
    if (dark > 0.0) {
      // Eased from one way of reading the picture to the other, or the change would show as a ring. Close in, towns stay small.
      float lamp = exact > -1.0 ? textureLod(lamps, uv, max(exact - 0.7, 0.0)).r : 0.0;
      if (exact < 0.0) { float town = lampsNear(uv); lamp = mix(lamp, town * (0.6 + 0.55 * town), smoothstep(0.0, 1.0, -exact)); }
      lamp = min(1.1, lamp * 1.35) * dark;
      c += lamp * vec3(1.0, 0.72, 0.4) + lamp * lamp * lamp * vec3(0.0, 0.18, 0.32);
    }
    // The sun on the sea: a small soft glint, and a wide faint one round it.
    float shine = max(dot(seen, normalize(here + vec3(0.0, 0.0, 1.0001))), 0.0);
    c += vec3(1.0, 0.93, 0.8) * water * smoothstep(-0.02, 0.25, up) * (0.34 * pow(shine, 90.0) + 0.13 * pow(shine, 14.0));
    // Towards the edge there is more air to look through.
    c = mix(c, airAt(up), pow(rim, 3.2) * 0.62 * smoothstep(-0.22, 0.22, up));
    c += vec3(0.04, 0.072, 0.136) * pow(rim, 4.0);
  }
  c = mix(beyond, c, inside);
  float solid = inside;
  // The sun itself, once it is past the edge: star.xy is its place, star.z how much of it shows.
  if (star.z > 0.0) {
    vec2 d = p - star.xy; float far = max(length(d), 0.0001), a = atan(d.y, d.x), rays = 0.72 + 0.28 * cos(a * 6.0 + 1.0) * cos(a * 4.0 - 0.6);
    float glow = min(1.0, 0.00095 / (far * far)) + (0.4 * exp(-far * 5.0) + 0.14 * exp(-far * 1.6)) * rays;
    c += vec3(1.0, 0.94, 0.82) * glow * star.z * (1.0 - 0.65 * inside);
  }
  c = min(c, 1.0);
  colour = vec4(c, max(solid, max(c.r, max(c.g, c.b))));
}`;

const picture = async (name: string): Promise<ImageBitmap> => {
  const r = await fetch(`/data/satellite/${name}.webp`);
  if (!r.ok) throw new Error(name);
  return createImageBitmap(await r.blob());
};
const rad = (d: number) => (d * Math.PI) / 180;
/** A place as a point on a ball of radius 1: x to 90 east, y to the north pole, z to where the equator meets longitude 0. */
const pointOf = (p: Coord): [number, number, number] => { const f = rad(p.lat), l = rad(p.lon); return [Math.cos(f) * Math.sin(l), Math.sin(f), Math.cos(f) * Math.cos(l)]; };
/** Where the sun shows beside the globe, in the globe's radii from its middle (x right, y up), and how much of it: 0 while
 *  it is behind the Earth, behind the viewer or too far to the side. */
export function starAt(c: Camera, sun: Coord): { x: number; y: number; shows: number } {
  const t = turnOf(c), s = pointOf(sun), seen = (i: number) => t[i]! * s[0] + t[i + 1]! * s[1] + t[i + 2]! * s[2], x = seen(0), y = seen(3), z = seen(6);
  if (z >= -0.05) return { x: 0, y: 0, shows: 0 };
  const side = (a: number, b: number, v: number) => { const u = Math.min(1, Math.max(0, (v - a) / (b - a))); return u * u * (3 - 2 * u); }, out = AWAY / -z, far = Math.hypot(x, y) * out;
  return { x: x * out, y: y * out, shows: side(0.985, 1.03, far) * (1 - side(2.6, 4, far)) };
}

export class Earth {
  private gl: WebGL2RenderingContext;
  private spots: Record<string, WebGLUniformLocation | null> = {};
  private have = new Float32Array(8);
  private asked = new Set<number>();
  private whole: WebGLTexture | null = null;
  private sharp: WebGLTexture | null = null;
  private lamps: WebGLTexture | null = null;
  private roomy: boolean;
  gone = false;

  /** Throws where the browser has no WebGL 2. `drawn` is called when there is more to show, `lost` when it can't go on. */
  constructor(canvas: HTMLCanvasElement, private drawn: () => void, lost: () => void) {
    const gl = canvas.getContext("webgl2", { alpha: true, antialias: false, depth: false, powerPreference: "low-power" });
    if (!gl) throw new Error("webgl2");
    this.gl = gl;
    canvas.addEventListener("webglcontextlost", () => { if (!this.gone) { this.gone = true; lost(); } }, { once: true });
    const program = gl.createProgram();
    for (const [kind, text] of [[gl.VERTEX_SHADER, VERT], [gl.FRAGMENT_SHADER, FRAG]] as const) { const s = gl.createShader(kind)!; gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(program, s); }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(`shader ${gl.getProgramInfoLog(program) ?? ""}`);
    gl.useProgram(program);
    for (const u of ["middle", "radius", "tall", "near", "turn", "sun", "star", "whole", "sharp", "lamps", "lit", "have"]) this.spots[u] = gl.getUniformLocation(program, u);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    // One triangle larger than the canvas covers it without a seam.
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const at = gl.getAttribLocation(program, "at"); gl.enableVertexAttribArray(at); gl.vertexAttribPointer(at, 2, gl.FLOAT, false, 0, 0);
    gl.uniform1i(this.spots.whole!, 0); gl.uniform1i(this.spots.sharp!, 1); gl.uniform1i(this.spots.lamps!, 2);
    const n = navigator as { connection?: { saveData?: boolean }; deviceMemory?: number };
    // The sharp picture takes about 60 MB on the graphics chip: not on a phone short of memory, nor when saving data.
    this.roomy = gl.getParameter(gl.MAX_TEXTURE_SIZE) >= SHARP.w && !n.connection?.saveData && (n.deviceMemory ?? 8) >= 3;
  }
  /** The small picture of the whole Earth. Rejects when it can't be had. */
  async start(): Promise<void> {
    const image = await picture("base"), gl = this.gl;
    if (this.gone) return;
    this.whole = this.texture(0, gl.LINEAR_MIPMAP_LINEAR);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, image);
    gl.generateMipmap(gl.TEXTURE_2D); image.close();
    this.drawn();
    void this.light();
  }
  /** The lights at night. Without them the dark side is only dark, so a failure is tried again later and never said. */
  private async light(tries = 3): Promise<void> {
    try {
      const image = await picture("lights"), gl = this.gl;
      if (this.gone) return;
      const t = this.texture(2, gl.LINEAR_MIPMAP_LINEAR);
      // One number a point is enough, and a quarter of the memory.
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, gl.RED, gl.UNSIGNED_BYTE, image);
      gl.generateMipmap(gl.TEXTURE_2D); image.close();
      this.lamps = t; this.drawn();
    } catch { if (tries > 1 && !this.gone) setTimeout(() => { if (!this.gone) void this.light(tries - 1); }, 20_000); }
  }
  private texture(unit: number, small: number): WebGLTexture {
    const gl = this.gl, t = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, small); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    return t;
  }
  private sharpen(cam: Camera): void {
    const gl = this.gl;
    if (!this.sharp) { this.sharp = this.texture(1, gl.LINEAR); gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, SHARP.w, SHARP.h); }
    for (const i of piecesIn(cam)) {
      if (this.asked.has(i)) continue;
      this.asked.add(i);
      const x = i % SHARP.across, y = Math.floor(i / SHARP.across);
      picture(`${x}-${y}`).then((image) => {
        if (this.gone) return;
        gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, this.sharp);
        gl.texSubImage2D(gl.TEXTURE_2D, 0, x * SHARP.side, y * SHARP.side, gl.RGBA, gl.UNSIGNED_BYTE, image);
        image.close(); this.have[i] = 1; this.drawn();
      }, () => { setTimeout(() => this.asked.delete(i), 20_000); });
    }
  }
  draw(size: Size, dpr: number, cx: number, cy: number, cam: Camera, secs: number, moving: boolean): void {
    const gl = this.gl, u = this.spots;
    if (this.gone || !this.whole) return;
    const radius = cam.k * dpr, near = this.roomy && radius > BASE / (2 * Math.PI);
    if (near && !moving) this.sharpen(cam);
    gl.viewport(0, 0, Math.round(size.w * dpr), Math.round(size.h * dpr));
    gl.uniform2f(u.middle!, cx * dpr, cy * dpr); gl.uniform1f(u.radius!, radius); gl.uniform1f(u.tall!, size.h * dpr);
    gl.uniform1f(u.near!, near ? 1 : 0); gl.uniform1fv(u.have!, this.have); gl.uniformMatrix3fv(u.turn!, false, turnOf(cam));
    const sun = subsolarPoint(secs), star = starAt(cam, sun);
    gl.uniform3f(u.sun!, ...pointOf(sun)); gl.uniform3f(u.star!, star.x, star.y, star.shows); gl.uniform1f(u.lit!, this.lamps ? 1 : 0);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  end(): void { this.gone = true; const gl = this.gl; gl.deleteTexture(this.whole); gl.deleteTexture(this.sharp); gl.deleteTexture(this.lamps); gl.getExtension("WEBGL_lose_context")?.loseContext(); }
}

/** Turns a point seen on the globe (x right, y up, z towards the viewer) into one on the Earth (x to 90 east, y to the
 *  north pole, z to where the equator meets longitude 0). Column by column, as the graphics chip reads it. */
export function turnOf(c: Camera): Float32Array {
  const f = rad(c.lat), l = rad(c.lon), sf = Math.sin(f), cf = Math.cos(f), sl = Math.sin(l), cl = Math.cos(l);
  return new Float32Array([cl, 0, -sl, -sf * sl, cf, -sf * cl, cf * sl, sf, cf * cl]);
}
/** Which of the eight sharp pieces are on the side of the globe that shows. */
export function piecesIn(c: Camera): number[] {
  const out: number[] = [], reach = c.k > 900 ? 50 : 80;
  for (let i = 0; i < 8; i++) {
    const west = -180 + (i % 4) * 90, north = i < 4;
    search: for (let a = 0; a <= 90; a += 15) for (let b = 0; b <= 90; b += 15) {
      const lat = rad(north ? b : -b), lon = rad(west + a - c.lon), f = rad(c.lat);
      if (Math.sin(f) * Math.sin(lat) + Math.cos(f) * Math.cos(lat) * Math.cos(lon) > Math.cos(rad(reach))) { out.push(i); break search; }
    }
  }
  return out;
}
