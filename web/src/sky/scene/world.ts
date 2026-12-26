// The sky over a place as you would see it from high up: real satellite land, and each plane at its true height above it,
// lit by the real sun. Drawn only when something changes.
import {
  NeutralToneMapping, AmbientLight, BufferAttribute, BufferGeometry, ClampToEdgeWrapping, Color, DataTexture, DirectionalLight, DoubleSide, DynamicDrawUsage, FrontSide, Group, HemisphereLight, InstancedBufferAttribute, InstancedBufferGeometry, InstancedMesh, LinearFilter, LinearMipmapLinearFilter,
  LinearSRGBColorSpace, Matrix4, Mesh, MeshBasicMaterial, OrthographicCamera, PerspectiveCamera, PlaneGeometry, PMREMGenerator, RepeatWrapping, RGBAFormat, RedFormat, Scene, ShaderMaterial, SphereGeometry, SRGBColorSpace, TextureLoader, UnsignedByteType, Vector2, Vector3, WebGLRenderer, WebGLRenderTarget, type Object3D, type Texture,
} from "three";
import { cloud, curtain, dome, glass, land, ribbon, shadow } from "./glsl";
import { lightFor } from "./light";
import { loadModel, paintedCopy } from "./planes";
import { Wet } from "./wet";

export interface Craft { id: string; model: string | null; accent: number; /** Kilometres east, up and north of you. */ x: number; y: number; z: number; track: number | null; /** Degrees nose up. */ pitch: number; trail: [number, number, number][]; chosen: boolean }
export interface Pack { far: string; near: string; high: string; /** Highest ground, km. */ top: number }
export interface Shot { sun: { bearing: number; up: number }; /** 0 to 1. */ rain: number; cloud: number; wind: { from: number; kmh: number } }
export interface Seen { id: string; x: number; y: number; /** Half its size on the screen. */ r: number; behind: boolean }
/** Kilometres from the middle to the edge of the wide land, of the sharp land, and of the clouds. */
const HALF = 110, INNER = 26, CLOUDS = 80, DEG = Math.PI / 180;
const pixel = (t: Texture, srgb: boolean) => { t.colorSpace = srgb ? SRGBColorSpace : LinearSRGBColorSpace; t.wrapS = t.wrapT = ClampToEdgeWrapping; t.anisotropy = 8; t.generateMipmaps = true; t.minFilter = LinearMipmapLinearFilter; return t; };

/** A small picture of soft noise that repeats, made here so nothing has to be downloaded. */
function noisePicture(n = 256): DataTexture {
  let seed = 7; const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647, out = new Uint8Array(n * n * 4);
  for (let c = 0; c < 4; c++) {
    const sum = new Float32Array(n * n);
    for (let o = 0, cells = 4, amp = 1; o < 6; o++, cells *= 2, amp *= 0.52) {
      const g = Array.from({ length: cells * cells }, rnd), s = (t: number) => t * t * (3 - 2 * t);
      for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
        const fx = (x / n) * cells, fy = (y / n) * cells, i = Math.floor(fx), j = Math.floor(fy), u = s(fx - i), v = s(fy - j), at = (a: number, b: number) => g[(b % cells) * cells + (a % cells)]!;
        sum[y * n + x]! += amp * ((at(i, j) * (1 - u) + at(i + 1, j) * u) * (1 - v) + (at(i, j + 1) * (1 - u) + at(i + 1, j + 1) * u) * v);
      }
    }
    let lo = Infinity, hi = -Infinity; for (const s of sum) { lo = Math.min(lo, s); hi = Math.max(hi, s); }
    for (let i = 0; i < sum.length; i++) out[i * 4 + c] = ((sum[i]! - lo) / (hi - lo)) * 255;
  }
  const t = new DataTexture(out, n, n, RGBAFormat, UnsignedByteType); t.wrapS = t.wrapT = RepeatWrapping; t.minFilter = LinearMipmapLinearFilter; t.magFilter = LinearFilter; t.generateMipmaps = true; t.needsUpdate = true;
  return t;
}
interface Line { mesh: Mesh; mat: ShaderMaterial }
interface Flying { spec: Craft; body: Group; shade: Mesh; shadeMat: ShaderMaterial; trail: Line; drop: Line; model: string | null; length: number; loaded: boolean }

export class World {
  readonly camera = new PerspectiveCamera(38, 1, 0.5, 900);
  /** Where the camera stands: which way it faces, how steeply it looks down, and how far off. */
  view = { heading: 0, down: 27, far: 86 };
  /** Followed from close by, when someone picks a plane. */ follow: string | null = null;
  private aim = new Vector3(0, 3, 0); private near = 0;
  onDraw: ((seen: Seen[]) => void) | null = null;
  private gl: WebGLRenderer; private scene = new Scene(); private size = new Vector2(1, 1); private crafts = new Map<string, Flying>(); private shapes = new Map<string, Texture>();
  private u; private sun = new DirectionalLight(0xffffff, 3); private sky = new HemisphereLight(0xffffff, 0x334433, 1); private clouds: Mesh; private curtains: InstancedMesh; private dome: Mesh; private pm: PMREMGenerator; private env: WebGLRenderTarget | null = null; private envFor = "";
  private shot: Shot = { sun: { bearing: 180, up: 45 }, rain: 0, cloud: 0.3, wind: { from: 240, kmh: 18 } }; private frame = 0; private last = 0; private ended = false;
  // Rain only: the picture goes to `whole` first, then through the glass.
  private whole: WebGLRenderTarget | null = null; private dropMap: WebGLRenderTarget | null = null; private wet: Wet | null = null; private mist: DataTexture | null = null; private pane = new Scene(); private paneMat: ShaderMaterial; private beads = new Scene(); private bead: Mesh; private flat = new OrthographicCamera(-1, 1, 1, -1, 0, 1);
  /** Which way is down on the glass. */ lean = { x: 0.05, y: 1 };
  constructor(canvas: HTMLCanvasElement, pack: Pack, private calm: boolean, private ready: () => void) {
    this.gl = new WebGLRenderer({ canvas, antialias: true, powerPreference: "high-performance" });
    this.gl.toneMapping = NeutralToneMapping; this.gl.toneMappingExposure = 1.02; this.pm = new PMREMGenerator(this.gl);
    const noise = noisePicture(), blank = new DataTexture(new Uint8Array([60, 66, 62, 255]), 1, 1); blank.needsUpdate = true; const flat0 = new DataTexture(new Uint8Array([0, 0, 0, 255]), 1, 1); flat0.needsUpdate = true;
    this.u = {
      noise: { value: noise as Texture }, zenith: { value: new Color() }, horizon: { value: new Color() }, sunColour: { value: new Color() }, sunAt: { value: new Vector3(0, 1, 0) }, power: { value: 1 }, rain: { value: 0 }, fill: { value: 1 }, ground: { value: 1 }, cover: { value: 0.3 }, time: { value: 0 }, wind: { value: new Vector2() },
      far_: { value: blank as Texture }, near_: { value: blank as Texture }, high: { value: flat0 as Texture }, half_: { value: HALF }, inner: { value: INNER }, top: { value: pack.top }, dpr: { value: 1 },
    };
    const u = this.u;
    this.dome = new Mesh(new SphereGeometry(1, 40, 24), new ShaderMaterial({ vertexShader: dome.vertex, fragmentShader: dome.fragment, uniforms: u, side: DoubleSide, depthWrite: false })); this.dome.frustumCulled = false; this.dome.renderOrder = -9;
    const floor = new PlaneGeometry(HALF * 2, HALF * 2, 200, 200).rotateX(-Math.PI / 2), ground = new Mesh(floor, new ShaderMaterial({ vertexShader: land.vertex, fragmentShader: land.fragment, uniforms: u })); ground.frustumCulled = false;
    this.clouds = new Mesh(this.sheets(), new ShaderMaterial({ vertexShader: cloud.vertex, fragmentShader: cloud.fragment, uniforms: { ...u, half_: { value: CLOUDS }, base: { value: 1.5 }, thick: { value: 1.9 } }, transparent: true, depthWrite: false, side: DoubleSide })); this.clouds.frustumCulled = false; this.clouds.renderOrder = 4;
    const n = 90, c = new PlaneGeometry(1, 1), cm = new ShaderMaterial({ vertexShader: curtain.vertex, fragmentShader: curtain.fragment, uniforms: { ...u, half_: { value: CLOUDS } }, transparent: true, depthWrite: false, side: DoubleSide });
    this.curtains = new InstancedMesh(c, cm, n); this.curtains.frustumCulled = false; this.curtains.renderOrder = 3; this.curtains.visible = false;
    this.scene.add(this.dome, ground, this.clouds, this.curtains, this.sun, this.sky, new AmbientLight(0xffffff, 0.05));
    this.paneMat = new ShaderMaterial({ vertexShader: glass.vertex, fragmentShader: glass.fragment, uniforms: { scene: { value: null }, drops: { value: null }, mist: { value: null }, screen: { value: this.size }, lean: { value: new Vector2() }, time: u.time, rain: u.rain, still: { value: calm ? 1 : 0 }, tint: { value: new Color() } }, depthTest: false, depthWrite: false, toneMapped: false });
    const quad = new Mesh(new PlaneGeometry(2, 2), this.paneMat); quad.frustumCulled = false; this.pane.add(quad);
    const g = new InstancedBufferGeometry(), q = new PlaneGeometry(2, 2); g.index = q.index; g.setAttribute("position", q.getAttribute("position")); g.setAttribute("drop", new InstancedBufferAttribute(new Float32Array(260 * 4), 4).setUsage(DynamicDrawUsage)); g.instanceCount = 0;
    this.bead = new Mesh(g, new ShaderMaterial({ depthTest: false, depthWrite: false, transparent: true, toneMapped: false, uniforms: { screen: { value: this.size } },
      vertexShader: `attribute vec4 drop; uniform vec2 screen; varying vec2 v; varying float k; void main() { v = position.xy; k = drop.w; vec2 p = drop.xy + position.xy * drop.z * vec2(1., 1.12) * vec2(1., -1.) ; gl_Position = vec4(p.x / screen.x * 2. - 1., 1. - p.y / screen.y * 2., 0., 1.); }`,
      // Not quite round, and flatter in the middle than at the edge.
      fragmentShader: `varying vec2 v; varying float k; void main() { float a = atan(v.y, v.x), r = length(v) * (1. + .1 * sin(a * 2. + k * 20.) + .06 * sin(a * 3. + k * 50.)); if (r > 1.) discard; vec2 n = v * (.35 + .65 * r * r); gl_FragColor = vec4(n * .5 + .5, 0., smoothstep(1., .7, r)); }` }));
    this.bead.frustumCulled = false; this.beads.add(this.bead);
    const load = new TextureLoader(), get = (url: string, put: (t: Texture) => void) => load.loadAsync(url).then((t) => { put(t); this.ask(); });
    void Promise.all([get(pack.far, (t) => { u.far_.value = pixel(t, true); }), get(pack.near, (t) => { u.near_.value = pixel(t, true); }), get(pack.high, (t) => { u.high.value = pixel(t, false); })]).then(() => this.ready(), () => this.ready());
    canvas.addEventListener("webglcontextrestored", () => this.ask());
  }
  private sheets(count = 11): BufferGeometry {
    const at: number[] = [], layer: number[] = [], ix: number[] = [];
    for (let i = 0; i < count; i++) { const o = at.length / 3; for (const [x, z] of [[-1, -1], [1, -1], [1, 1], [-1, 1]] as const) { at.push(x * CLOUDS, 0, z * CLOUDS); layer.push(i / (count - 1)); } ix.push(o, o + 1, o + 2, o, o + 2, o + 3); }
    const g = new BufferGeometry(); g.setAttribute("position", new BufferAttribute(new Float32Array(at), 3)); g.setAttribute("layer", new BufferAttribute(new Float32Array(layer), 1)); g.setIndex(ix); return g;
  }
  private line(colour: number, width: number, order: number): Line {
    const mat = new ShaderMaterial({ vertexShader: ribbon.vertex, fragmentShader: ribbon.fragment, uniforms: { colour: { value: new Color(colour) }, strength: { value: 1 }, width: { value: width }, screen: { value: this.size } }, transparent: true, depthWrite: false, side: DoubleSide });
    const mesh = new Mesh(new BufferGeometry(), mat); mesh.frustumCulled = false; mesh.renderOrder = order; this.scene.add(mesh); return { mesh, mat };
  }
  private draw(l: Line, pts: [number, number, number][], shade: (t: number) => number): void {
    const n = pts.length, g = l.mesh.geometry; l.mesh.visible = n > 1; if (n < 2) return;
    const p = new Float32Array(n * 6), x = new Float32Array(n * 6), e = new Float32Array(n * 4), s = new Float32Array(n * 2), ix: number[] = [];
    for (let i = 0; i < n; i++) { const a = pts[i]!, last = i === n - 1, b = last ? pts[i - 1]! : pts[i + 1]!; for (const k of [0, 1]) { p.set(a, (i * 2 + k) * 3); x.set(b, (i * 2 + k) * 3); e.set([k ? 1 : -1, last ? -1 : 1], (i * 2 + k) * 2); s[i * 2 + k] = shade(i / (n - 1)); } if (!last) ix.push(i * 2, i * 2 + 1, i * 2 + 2, i * 2 + 1, i * 2 + 3, i * 2 + 2); }
    g.setAttribute("position", new BufferAttribute(p, 3)); g.setAttribute("next", new BufferAttribute(x, 3)); g.setAttribute("edge", new BufferAttribute(e, 2)); g.setAttribute("shade", new BufferAttribute(s, 1)); g.setIndex(ix);
  }
  resize(w: number, h: number): void {
    if (!w || !h) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1); this.gl.setPixelRatio(dpr); this.gl.setSize(w, h, false); this.size.set(w, h); this.u.dpr.value = dpr;
    this.camera.aspect = w / h; this.camera.fov = w < h ? 46 : 34; this.whole?.dispose(); this.dropMap?.dispose(); this.whole = this.dropMap = null; this.wet = null; this.now();
  }
  set(shot: Shot): void {
    const s = this.shot = shot, a = s.sun.bearing * DEG, e = Math.max(s.sun.up, 1.5) * DEG, l = lightFor(s.sun.up, s.rain), u = this.u;
    u.sunAt.value.set(Math.sin(a) * Math.cos(e), Math.sin(e), -Math.cos(a) * Math.cos(e));
    u.zenith.value.setRGB(...l.zenith); u.horizon.value.setRGB(...l.horizon); u.sunColour.value.setRGB(...l.sun); u.power.value = l.power; u.fill.value = l.fill; u.ground.value = l.ground; u.rain.value = s.rain;
    u.cover.value = Math.max(s.cloud * 0.52, s.rain * 0.66); this.clouds.visible = u.cover.value > 0.08; this.curtains.visible = s.rain > 0.05;
    const to = (s.wind.from + 180) * DEG, k = s.wind.kmh / 3600; u.wind.value.set(-Math.sin(to) * k, -Math.cos(to) * k);
    this.sun.position.copy(u.sunAt.value).multiplyScalar(100); this.sun.color.setRGB(...l.sun); this.sun.intensity = l.power; this.sky.color.setRGB(...l.zenith).lerp(new Color().setRGB(...l.horizon), 0.6); this.sky.groundColor.set(0x3b3a30); this.sky.intensity = l.fill * 0.9;
    const t = this.paneMat.uniforms; (t["tint"]!.value as Color).setRGB(...l.horizon).multiplyScalar(0.75).convertLinearToSRGB(); (t["lean"]!.value as Vector2).set(Math.max(-0.5, Math.min(0.5, 0.08 + s.wind.kmh / 220)), 1);
    this.hang(); const key = `${Math.round(s.sun.up)}|${Math.round(s.sun.bearing / 4)}|${s.rain.toFixed(1)}`;
    if (key !== this.envFor) { this.envFor = key; const air = new Scene(), d = new Mesh(this.dome.geometry, this.dome.material); d.frustumCulled = false; air.add(d); this.env?.dispose(); this.env = this.pm.fromScene(air, 0.01, 0.1, 900); this.scene.environment = this.env.texture; this.scene.environmentIntensity = 0.9 + 0.5 * l.fill; }
    this.ask();
  }
  /** Hangs the rain under the thickest cloud. */
  private hang(): void {
    if (!this.curtains.visible) return;
    let s = 11; const r = () => (s = (s * 48271) % 2147483647) / 2147483647, m = new Matrix4(), turn = new Matrix4();
    for (let i = 0; i < this.curtains.count; i++) { const a = r() * Math.PI * 2, d = Math.sqrt(r()) * CLOUDS * 0.7; m.makeTranslation(Math.cos(a) * d, 0.9, Math.sin(a) * d); turn.makeRotationY(this.view.heading * -DEG + (r() - 0.5) * 1.2); m.multiply(turn).multiply(new Matrix4().makeScale(9 + r() * 13, 2.1, 1)); this.curtains.setMatrixAt(i, m); }
    this.curtains.instanceMatrix.needsUpdate = true;
  }
  fly(list: Craft[]): void {
    const seen = new Set(list.map((c) => c.id));
    for (const [id, f] of this.crafts) if (!seen.has(id)) { this.scene.remove(f.body, f.shade, f.trail.mesh, f.drop.mesh); this.crafts.delete(id); }
    for (const c of list) {
      let f = this.crafts.get(c.id);
      if (!f) {
        const shadeMat = new ShaderMaterial({ vertexShader: shadow.vertex, fragmentShader: shadow.fragment, uniforms: { shape: { value: null }, soft: { value: 0 }, strength: { value: 0 } }, transparent: true, depthWrite: false, polygonOffset: true, polygonOffsetFactor: -8, polygonOffsetUnits: -8 });
        const shade = new Mesh(new PlaneGeometry(1, 1).rotateX(-Math.PI / 2), shadeMat); shade.visible = false; shade.renderOrder = 1;
        f = { spec: c, body: new Group(), shade, shadeMat, trail: this.line(0xffffff, 1.5, 6), drop: this.line(0xffffff, 0.8, 5), model: null, length: 60, loaded: false };
        this.crafts.set(c.id, f); this.scene.add(f.body, shade);
      }
      f.spec = c;
      if (c.model && f.model !== c.model) {
        const mine = f; mine.model = c.model;
        void loadModel(c.model).then((m) => { if (mine.model !== c.model || this.ended) return; const o = paintedCopy(m, c.accent); mine.body.clear(); mine.body.add(o); mine.length = m.length; mine.loaded = true; mine.shadeMat.uniforms["shape"]!.value = this.shapeOf(c.model!, m.root); this.ask(); }, () => undefined);
      }
      f.body.rotation.set(0, 0, 0); f.body.rotation.order = "YXZ"; const a = (c.track ?? 0) * DEG; f.body.rotation.y = Math.atan2(-Math.cos(a), -Math.sin(a)); f.body.rotation.z = -c.pitch * DEG;
      this.draw(f.trail, [...c.trail.map(([x, y, z]): [number, number, number] => [x, y, -z]), [c.x, c.y, -c.z]], (t) => t * t * 0.9);
      (f.trail.mat.uniforms["width"]!.value as number) = c.chosen ? 2.6 : c.y > 7.5 ? 2.2 : 1.3; f.trail.mat.uniforms["strength"]!.value = c.chosen ? 1 : 0.62;
      (f.trail.mat.uniforms["colour"]!.value as Color).set(c.chosen ? 0x8fd0ff : 0xffffff);
      this.draw(f.drop, [[c.x, 0, -c.z], [c.x, c.y, -c.z]], () => 1); f.drop.mat.uniforms["strength"]!.value = c.chosen ? 0.85 : 0.2;
    }
    this.ask();
  }
  /** The plane's outline from above, for its shadow. */
  private shapeOf(id: string, root: Object3D): Texture {
    const old = this.shapes.get(id); if (old) return old;
    const t = new WebGLRenderTarget(256, 256, { generateMipmaps: true, minFilter: LinearMipmapLinearFilter }), s = new Scene(), o = root.clone(true), r = 44, cam = new OrthographicCamera(-r, r, r, -r, 0, 200);
    s.overrideMaterial = new MeshBasicMaterial({ color: 0, side: DoubleSide }); s.add(o); cam.position.set(0, 100, 0); cam.up.set(0, 0, -1); cam.lookAt(0, 0, 0);
    const was = this.gl.getClearAlpha(); this.gl.setClearAlpha(0); this.gl.setRenderTarget(t); this.gl.clear(); this.gl.render(s, cam); this.gl.setRenderTarget(null); this.gl.setClearAlpha(was);
    this.shapes.set(id, t.texture); return t.texture;
  }
  ask(): void { if (!this.ended) this.frame ||= requestAnimationFrame(this.now); }
  wipe(x: number, y: number): void { this.wet?.wipe(x, y); this.ask(); }
  private now = (): void => {
    this.frame = 0; if (this.ended) return;
    const t = performance.now(), dt = Math.min(0.06, (t - this.last) / 1000 || 0); this.last = t;
    if (!this.calm) this.u.time.value += dt;
    this.look(dt); const seen = this.place(), rain = this.shot.rain > 0.02;
    if (rain) this.throughGlass(this.calm ? 0 : dt); else this.gl.render(this.scene, this.camera);
    this.onDraw?.(seen);
    if (!this.calm && !document.hidden) this.ask();
  };
  private look(dt: number): void {
    const portrait = this.size.x < this.size.y, f = this.follow ? this.crafts.get(this.follow)?.spec : undefined, to = f ? new Vector3(f.x, f.y - 0.6, -f.z) : new Vector3(0, portrait ? 3 : 5, 0), by = this.calm ? 1 : 1 - Math.exp(-dt * 2.6);
    // It glides to a picked plane and back.
    this.aim.lerp(to, by); this.near += ((f ? 1 : 0) - this.near) * by;
    const { heading, down } = this.view, far = this.view.far * (1 - 0.68 * this.near), a = heading * DEG, d = (down - 6 * this.near) * DEG, c = this.camera;
    c.position.set(this.aim.x - Math.sin(a) * Math.cos(d) * far, this.aim.y + Math.sin(d) * far, this.aim.z + Math.cos(a) * Math.cos(d) * far); c.up.set(0, 1, 0); c.lookAt(this.aim); c.updateProjectionMatrix(); c.updateMatrixWorld();
  }
  /** Puts each plane and its shadow in place. A plane keeps its size on the screen, and big types stay bigger than small ones. */
  private place(): Seen[] {
    const out: Seen[] = [], v = new Vector3(), s = this.u.sunAt.value, perPixel = (2 * Math.tan((this.camera.fov * DEG) / 2)) / this.size.y, big = Math.min(this.size.x, 620) / 390;
    for (const [id, f] of this.crafts) {
      const c = f.spec; f.body.position.set(c.x, c.y, -c.z);
      const away = f.body.position.distanceTo(this.camera.position), px = (28 + f.length * 0.78) * (0.8 + 0.2 * big) * (c.chosen ? 1 + 1.1 * this.near : 1) * Math.max(0.72, Math.min(1.25, 80 / away)), k = (px * perPixel * away) / f.length;
      f.body.scale.setScalar(k);
      const lift = c.y / Math.max(s.y, 0.34), day = Math.min(1, this.u.power.value / 2); f.shade.visible = f.loaded && day > 0.05;
      f.shade.position.set(c.x - s.x * lift, 0.05, -c.z - s.z * lift); f.shade.scale.setScalar(k * 88); f.shade.rotation.y = f.body.rotation.y; f.shade.renderOrder = 1;
      f.shadeMat.uniforms["soft"]!.value = Math.min(4, 1 + c.y * 0.28); f.shadeMat.uniforms["strength"]!.value = 0.46 * day;
      v.copy(f.body.position).project(this.camera); out.push({ id, x: (v.x * 0.5 + 0.5) * this.size.x, y: (0.5 - v.y * 0.5) * this.size.y, r: px / 2, behind: v.z > 1 });
    }
    return out;
  }
  /** Where a place on the ground is on the screen; for the compass letters and you. */
  spot(x: number, north: number, up = 0): { x: number; y: number } | null { const v = new Vector3(x, up, -north).project(this.camera); return v.z > 1 ? null : { x: (v.x * 0.5 + 0.5) * this.size.x, y: (0.5 - v.y * 0.5) * this.size.y }; }
  private throughGlass(dt: number): void {
    const { x: w, y: h } = this.size, dpr = this.gl.getPixelRatio();
    if (!this.whole || !this.dropMap || !this.wet) {
      this.whole = new WebGLRenderTarget(w * dpr, h * dpr, { samples: 4 }); this.whole.texture.colorSpace = SRGBColorSpace; this.dropMap = new WebGLRenderTarget(w, h);
      this.wet = new Wet(w, h); this.wet.soak(this.shot.rain); this.mist?.dispose(); const t = new Uint8Array(this.wet.cols * this.wet.rows); this.mist = new DataTexture(t, this.wet.cols, this.wet.rows, RedFormat, UnsignedByteType); this.mist.minFilter = this.mist.magFilter = LinearFilter; this.mist.unpackAlignment = 1;
    }
    const wet = this.wet, u = this.paneMat.uniforms; if (dt) wet.step(dt, this.shot.rain, this.lean);
    const g = this.bead.geometry as InstancedBufferGeometry, at = g.getAttribute("drop") as InstancedBufferAttribute; wet.drops.slice(0, 260).forEach((d, i) => at.setXYZW(i, d.x, d.y, d.r, d.seed)); at.needsUpdate = true; g.instanceCount = Math.min(260, wet.drops.length);
    const m = this.mist!.image.data as Uint8Array; for (let j = 0; j < wet.rows; j++) for (let i = 0; i < wet.cols; i++) m[(wet.rows - 1 - j) * wet.cols + i] = wet.mist[j * wet.cols + i]! * 255; this.mist!.needsUpdate = true;
    this.gl.setRenderTarget(this.whole); this.gl.render(this.scene, this.camera);
    this.gl.setRenderTarget(this.dropMap); this.gl.setClearColor(0, 0); this.gl.clear(); this.gl.render(this.beads, this.flat); this.gl.setRenderTarget(null);
    u["scene"]!.value = this.whole.texture; u["drops"]!.value = this.dropMap.texture; u["mist"]!.value = this.mist; this.gl.render(this.pane, this.flat);
  }
  end(): void { this.ended = true; cancelAnimationFrame(this.frame); this.whole?.dispose(); this.dropMap?.dispose(); this.env?.dispose(); this.pm.dispose(); this.scene.traverse((o) => { if (o instanceof Mesh) { o.geometry.dispose(); } }); this.gl.dispose(); }
}
void FrontSide;
