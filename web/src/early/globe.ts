// The Earth in the logbook scene: NASA's day and night pictures wrapped on a sphere in one small shader, lit from one
// side, with the flights drawn over it as thin great circles. Sources and licences: docs/IMAGE-SOURCES.md.
type Vec = [number, number, number];
const rad = Math.PI / 180;
const at = (lat: number, lon: number): Vec => [Math.cos(lat * rad) * Math.sin(lon * rad), Math.sin(lat * rad), Math.cos(lat * rad) * Math.cos(lon * rad)];
const PLACES: Record<string, [lat: number, lon: number, side?: -1 | 1]> = { BLR: [13.2, 77.71, 1], BOM: [19.09, 72.87, -1], DXB: [25.25, 55.36, -1], LHR: [51.47, -0.45, -1], SIN: [1.36, 103.99], HND: [35.55, 139.78], DEL: [28.56, 77.1], MLE: [4.19, 73.53, -1] };

export interface Leg { from: string; to: string }
interface Drawn extends Leg { line: Vec[]; middle: [lat: number, lon: number] }
const STEPS = 72;
function great(leg: Leg): Drawn {
  const a = at(PLACES[leg.from]![0], PLACES[leg.from]![1]), b = at(PLACES[leg.to]![0], PLACES[leg.to]![1]), w = Math.acos(a[0] * b[0] + a[1] * b[1] + a[2] * b[2]), line: Vec[] = [];
  for (let i = 0; i <= STEPS; i++) { const s = i / STEPS, p = Math.sin((1 - s) * w) / Math.sin(w), q = Math.sin(s * w) / Math.sin(w); line.push([a[0] * p + b[0] * q, a[1] * p + b[1] * q, a[2] * p + b[2] * q]); }
  const m = line[STEPS / 2]!;
  return { ...leg, line, middle: [Math.asin(m[1]) / rad, Math.atan2(m[0], m[2]) / rad] };
}

const VERTEX = `#version 300 es
in vec2 p; void main() { gl_Position = vec4(p, 0.0, 1.0); }`;
const FRAGMENT = `#version 300 es
precision highp float;
uniform vec2 size; uniform vec3 disc; uniform vec2 look; uniform sampler2D day, night; uniform float ready; out vec4 colour;
const vec3 SUN = normalize(vec3(-0.66, 0.36, 0.66)), AIR = vec3(0.36, 0.60, 0.95);
void main() {
  vec2 q = (vec2(gl_FragCoord.x, size.y - gl_FragCoord.y) - disc.xy) / disc.z; q.y = -q.y;
  float r = length(q), z = sqrt(max(0.0, 1.0 - r * r)); vec3 n = vec3(q, z);
  float c = cos(look.x), s = sin(look.x), y = q.y * c + z * s, w = z * c - q.y * s;
  vec2 uv = vec2(atan(q.x, w) / 6.2831853 + look.y + 0.5, 0.5 - asin(clamp(y, -1.0, 1.0)) / 3.14159265);
  // Where the map's two edges meet the slope jumps: take it from a copy that is half a turn round.
  vec2 other = vec2(fract(uv.x + 0.5), uv.y), gx = dFdx(uv), gy = dFdy(uv), hx = dFdx(other), hy = dFdy(other);
  if (abs(hx.x) + abs(hy.x) < abs(gx.x) + abs(gy.x)) { gx = hx; gy = hy; }
  vec3 land = textureGrad(day, uv, gx, gy).rgb; float lamps = textureGrad(night, uv, gx, gy).r;
  float d = dot(n, SUN), sun = smoothstep(-0.10, 0.32, d);
  vec3 lit = land * (0.10 + 1.16 * pow(clamp(d, 0.0, 1.0), 0.8)) * sun;
  vec3 dark = land * vec3(0.02, 0.03, 0.055) + lamps * vec3(1.0, 0.78, 0.50) * (1.0 - sun) * 0.95;
  vec3 air = AIR * pow(1.0 - z, 3.2) * (0.10 + 0.72 * sun);
  float water = clamp((land.b - land.r) * 8.0, 0.0, 1.0), glint = pow(max(0.0, dot(n, normalize(SUN + vec3(0.0, 0.0, 1.0)))), 60.0) * water * 0.18 * sun;
  float side = smoothstep(-0.35, 0.7, dot(q, SUN.xy) / max(r, 0.001)), halo = r < 1.0 ? 0.0 : exp(-(r - 1.0) / 0.014) * (0.02 + 0.30 * side), edge = clamp(0.5 - (r - 1.0) * disc.z, 0.0, 1.0);
  vec3 globe = lit + dark + air + glint;
  colour = vec4(mix(AIR * halo, globe, edge), mix(halo, 1.0, edge)) * ready;
}`;

export interface Look { x: number; y: number; r: number; lat: number; lon: number }
export class Globe {
  cost = 0; ready = false;
  private gl: WebGL2RenderingContext | null; private g: CanvasRenderingContext2D; private at: Record<string, WebGLUniformLocation | null> = {}; private legs: Drawn[]; private w = 1; private h = 1; private dpr = 1; private limit = 2;
  constructor(private earth: HTMLCanvasElement, private lines: HTMLCanvasElement, legs: Leg[]) {
    this.legs = legs.map(great); this.g = lines.getContext("2d")!;
    this.gl = earth.getContext("webgl2", { alpha: true, premultipliedAlpha: true, antialias: false, powerPreference: "low-power" });
    if (this.gl) this.program(this.gl);
    earth.addEventListener("webglcontextlost", () => { this.ready = false; earth.hidden = true; });
  }
  get works(): boolean { return this.gl !== null; }
  middle(i: number): [number, number] { return this.legs[Math.min(this.legs.length - 1, Math.max(0, i))]!.middle; }
  private program(gl: WebGL2RenderingContext): void {
    const p = gl.createProgram()!;
    for (const [kind, text] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]] as const) { const s = gl.createShader(kind)!; gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(p, s); }
    gl.linkProgram(p); if (!gl.getProgramParameter(p, gl.LINK_STATUS)) { this.gl = null; return; }
    gl.useProgram(p); gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const a = gl.getAttribLocation(p, "p"); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    for (const n of ["size", "disc", "look", "day", "night", "ready"]) this.at[n] = gl.getUniformLocation(p, n);
    gl.uniform1i(this.at.day!, 0); gl.uniform1i(this.at.night!, 1);
  }
  /** The pictures, fetched only when the scene is near. */
  async load(day: string, night: string): Promise<void> {
    const gl = this.gl; if (!gl) return;
    const pictures = await Promise.all([day, night].map(async (src) => { const i = new Image(); i.src = src; await i.decode(); return i; }));
    pictures.forEach((i, unit) => {
      gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB, gl.RGB, gl.UNSIGNED_BYTE, i); gl.generateMipmap(gl.TEXTURE_2D);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      const fine = gl.getExtension("EXT_texture_filter_anisotropic"); if (fine) gl.texParameteri(gl.TEXTURE_2D, fine.TEXTURE_MAX_ANISOTROPY_EXT, 4);
    });
    this.ready = true;
  }
  size(w: number, h: number): void {
    this.w = w; this.h = h; this.dpr = Math.min(devicePixelRatio || 1, this.limit);
    for (const c of [this.earth, this.lines]) { c.width = Math.round(w * this.dpr); c.height = Math.round(h * this.dpr); }
  }
  /** Fewer dots when a phone can't keep up. */
  ease(): boolean { if (this.limit <= 1) return false; this.limit -= 0.5; this.size(this.w, this.h); return true; }
  /** `flown` runs from 0 to the number of flights. */
  draw(v: Look, flown: number): void {
    const began = performance.now(), { dpr } = this, gl = this.gl;
    if (gl && this.ready) {
      gl.viewport(0, 0, this.earth.width, this.earth.height); gl.uniform2f(this.at.size!, this.earth.width, this.earth.height); gl.uniform3f(this.at.disc!, v.x * dpr, v.y * dpr, v.r * dpr);
      gl.uniform2f(this.at.look!, v.lat * rad, v.lon / 360); gl.uniform1f(this.at.ready!, 1); gl.drawArrays(gl.TRIANGLES, 0, 3);
    }
    this.routes(v, flown); this.cost = performance.now() - began;
  }
  private routes(v: Look, flown: number): void {
    const { g, dpr } = this, cl = Math.cos(v.lon * rad), sl = Math.sin(v.lon * rad), cb = Math.cos(v.lat * rad), sb = Math.sin(v.lat * rad);
    g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, this.w, this.h);
    // On the surface, or null round the back.
    const see = ([x, y, z]: Vec): [number, number] | null => { const a = x * cl - z * sl, c = x * sl + z * cl; return y * sb + c * cb > 0.02 ? [v.x + v.r * a, v.y - v.r * (y * cb - c * sb)] : null; };
    g.lineCap = "round"; g.lineJoin = "round";
    const shown = new Map<string, boolean>(); let head: [number, number] | null = null;
    this.legs.forEach((l, i) => {
      const f = Math.min(1, flown - i); if (f <= 0) return;
      const now = flown < i + 1 || (i === this.legs.length - 1 && f === 1), last = f * STEPS, n = Math.floor(last), pts = l.line.slice(0, n + 1);
      if (n < STEPS) { const a = l.line[n]!, b = l.line[n + 1]!, s = last - n; pts.push([a[0] + (b[0] - a[0]) * s, a[1] + (b[1] - a[1]) * s, a[2] + (b[2] - a[2]) * s]); }
      g.beginPath(); let pen = false;
      for (const p of pts) { const s = see(p); if (!s) { pen = false; continue; } if (pen) g.lineTo(s[0], s[1]); else g.moveTo(s[0], s[1]); pen = true; }
      g.strokeStyle = "#05060880"; g.lineWidth = 3.2; g.stroke(); g.strokeStyle = now ? "#ff5cb8" : "#ffffffc7"; g.lineWidth = now ? 1.8 : 1.2; g.stroke();
      if (now) head = see(pts.at(-1)!);
      shown.set(l.from, shown.get(l.from) ?? false); if (f === 1) shown.set(l.to, shown.get(l.to) ?? false);
      if (now) { shown.set(l.from, true); if (f === 1) shown.set(l.to, true); }
    });
    g.font = '550 11.5px "Inter Variable", system-ui, sans-serif'; g.textBaseline = "middle";
    for (const [code, on] of shown) {
      const [lat, lon, side = 1] = PLACES[code]!, s = see(at(lat, lon)); if (!s) continue;
      g.beginPath(); g.arc(s[0], s[1], 2.6, 0, 7); g.fillStyle = "#fff"; g.fill(); g.lineWidth = 1.5; g.strokeStyle = "#050608"; g.stroke();
      g.textAlign = side === 1 ? "left" : "right"; g.lineWidth = 3; g.strokeStyle = "#050608b3"; g.strokeText(code, s[0] + side * 8, s[1]); g.fillStyle = on ? "#fff" : "#ffffffd9"; g.fillText(code, s[0] + side * 8, s[1]);
    }
    if (head && flown < this.legs.length) { g.beginPath(); g.arc(head[0], head[1], 3, 0, 7); g.fillStyle = "#ff5cb8"; g.fill(); }
  }
}
