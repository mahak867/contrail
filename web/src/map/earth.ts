// The satellite globe: NASA's Blue Marble wrapped round a sphere by the graphics chip. One small picture shows first;
// sharper pieces follow when the view is close enough to need them. Nothing here loads until satellite is opened.
import { subsolarPoint } from "../core/geo";
import type { Camera, Size } from "./logic";

/** As close as the pictures stay clear: about two screen pixels for each of theirs. */
export const CLOSEST = 2_000;
const BASE = 2048, SHARP = { w: 5400, h: 2700, side: 1350, across: 4, down: 2 };
const VERT = `#version 300 es
in vec2 at; void main() { gl_Position = vec4(at, 0.0, 1.0); }`;
const FRAG = `#version 300 es
precision highp float;
uniform vec2 middle; uniform float radius, tall, near; uniform mat3 turn; uniform vec3 sun; uniform sampler2D whole, sharp; uniform float have[8];
out vec4 colour;
const float PI = 3.14159265359;
void main() {
  vec2 p = vec2(gl_FragCoord.x - middle.x, gl_FragCoord.y - (tall - middle.y)) / radius;
  float r = length(p), edge = 1.5 / radius;
  // A thin line of air round the edge, and nothing beyond it.
  float air = r > 1.0 ? exp(-(r - 1.0) * 55.0) * 0.42 : 0.0;
  if (r > 1.0 + edge) { colour = vec4(vec3(0.36, 0.62, 0.95) * air, air); return; }
  float z = sqrt(max(0.0, 1.0 - min(1.0, r * r)));
  vec3 n = turn * vec3(p, z);
  vec2 uv = vec2(atan(n.x, n.z) / (2.0 * PI) + 0.5, 0.5 - asin(clamp(n.y, -1.0, 1.0)) / PI);
  // The level is worked out here, not left to the chip, which would see a jump at the date line and draw a seam.
  float level = max(0.0, log2(${BASE}.0 / (2.0 * PI * radius * max(z, 0.12))));
  vec3 c = textureLod(whole, uv, level).rgb;
  int piece = int(min(uv.y * 2.0, 1.0)) * 4 + int(min(uv.x * 4.0, 3.0));
  c = mix(c, textureLod(sharp, uv, 0.0).rgb, near * have[piece] * smoothstep(0.12, 0.3, z));
  float day = smoothstep(-0.12, 0.22, dot(n, sun));
  c *= mix(0.6, 1.06, day);
  c = mix(c, vec3(0.42, 0.66, 0.95), pow(1.0 - z, 4.0) * 0.4);
  float inside = 1.0 - smoothstep(1.0 - edge, 1.0 + edge, r);
  colour = vec4(mix(vec3(0.36, 0.62, 0.95) * 0.42, c, inside), mix(0.42, 1.0, inside));
}`;

const picture = async (name: string): Promise<ImageBitmap> => {
  const r = await fetch(`/data/satellite/${name}.webp`);
  if (!r.ok) throw new Error(name);
  return createImageBitmap(await r.blob());
};
const rad = (d: number) => (d * Math.PI) / 180;

export class Earth {
  private gl: WebGL2RenderingContext;
  private spots: Record<string, WebGLUniformLocation | null> = {};
  private have = new Float32Array(8);
  private asked = new Set<number>();
  private whole: WebGLTexture | null = null;
  private sharp: WebGLTexture | null = null;
  private roomy: boolean;
  gone = false;
  /** The whole Earth has been put on the chip, so there is something to see. */
  get ready(): boolean { return this.whole !== null; }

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
    for (const u of ["middle", "radius", "tall", "near", "turn", "sun", "whole", "sharp", "have"]) this.spots[u] = gl.getUniformLocation(program, u);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    // One triangle larger than the canvas covers it without a seam.
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const at = gl.getAttribLocation(program, "at"); gl.enableVertexAttribArray(at); gl.vertexAttribPointer(at, 2, gl.FLOAT, false, 0, 0);
    gl.uniform1i(this.spots.whole!, 0); gl.uniform1i(this.spots.sharp!, 1);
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
    const s = subsolarPoint(secs), f = rad(s.lat), l = rad(s.lon);
    gl.uniform3f(u.sun!, Math.cos(f) * Math.sin(l), Math.sin(f), Math.cos(f) * Math.cos(l));
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  end(): void { this.gone = true; const gl = this.gl; gl.deleteTexture(this.whole); gl.deleteTexture(this.sharp); gl.getExtension("WEBGL_lose_context")?.loseContext(); }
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
