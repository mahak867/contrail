// The flight's own plane, small and solid, above the map: turned along its track, lit by the real sun where it is, with
// its shadow on the ground. It has a little canvas of its own that follows the plane's place on the map.
import { Color, DirectionalLight, Group, HemisphereLight, LinearMipmapLinearFilter, Mesh, MeshBasicMaterial, DoubleSide, NeutralToneMapping, OrthographicCamera, PlaneGeometry, PMREMGenerator, Scene, ShaderMaterial, SphereGeometry, Vector3, WebGLRenderer, WebGLRenderTarget, BackSide } from "three";
import { bearing, sunAltitude, subsolarPoint, type Coord } from "../core/geo";
import { shadow } from "../sky/scene/glsl";
import { lightFor } from "../sky/scene/light";
import { loadModel, modelFor, paintedCopy } from "../sky/scene/planes";

export const hasModel = (type?: string | null): boolean => modelFor(type) !== null;
const DEG = Math.PI / 180, BOX = 260, /** How far the camera leans back from straight above. */ LEAN = 40;
export class Plane3D {
  private gl: WebGLRenderer; private scene = new Scene(); private cam = new OrthographicCamera(-1, 1, 1, -1, 0.1, 1000); private body = new Group(); private shade: Mesh; private shadeMat: ShaderMaterial; private sun = new DirectionalLight(0xffffff, 3); private sky = new HemisphereLight(0xffffff, 0x50505a, 1); private air: Mesh; private airMat: ShaderMaterial; private pm: PMREMGenerator; private env: WebGLRenderTarget | null = null;
  private type = ""; private length = 60; private last = ""; loaded = false; private ended = false;
  constructor(private canvas: HTMLCanvasElement, private changed: () => void) {
    this.gl = new WebGLRenderer({ canvas, antialias: true, alpha: true }); this.gl.setPixelRatio(Math.min(3, devicePixelRatio || 1)); this.gl.setSize(BOX, BOX, false); this.gl.toneMapping = NeutralToneMapping; this.gl.toneMappingExposure = 1.05; this.pm = new PMREMGenerator(this.gl);
    this.shadeMat = new ShaderMaterial({ vertexShader: shadow.vertex, fragmentShader: shadow.fragment, uniforms: { shape: { value: null }, soft: { value: 2 }, strength: { value: 0.5 } }, transparent: true, depthWrite: false });
    this.shade = new Mesh(new PlaneGeometry(88, 88).rotateX(-Math.PI / 2), this.shadeMat); this.shade.renderOrder = -1; this.shade.visible = false;
    // What the paint and glass reflect: the sky above, the ground's own colour below, and a soft sun.
    this.airMat = new ShaderMaterial({ side: BackSide, uniforms: { zenith: { value: new Color() }, horizon: { value: new Color() }, sunAt: { value: new Vector3(0, 1, 0) }, power: { value: 1 } }, vertexShader: "varying vec3 d; void main() { d = position; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }", fragmentShader: "varying vec3 d; uniform vec3 zenith, horizon, sunAt; uniform float power; void main() { vec3 n = normalize(d); vec3 c = n.y > 0. ? mix(horizon, zenith, 1. - pow(1. - n.y, 4.)) : mix(horizon, vec3(.07, .09, .1) * (.2 + power * .4), 1. - pow(1. + n.y, 6.)); c += vec3(1., .95, .85) * pow(max(dot(n, sunAt), 0.), 60.) * power * 1.4; gl_FragColor = vec4(c, 1.); }" });
    this.air = new Mesh(new SphereGeometry(10, 32, 16), this.airMat); this.scene.add(this.body, this.shade, this.sun, this.sky);
    this.cam.position.set(0, Math.cos(LEAN * DEG) * 300, Math.sin(LEAN * DEG) * 300); this.cam.lookAt(0, 0, 0);
  }
  /** `turn`: the way it flies on the screen, clockwise from up. `px`: how long it looks from above. */
  show(o: { x: number; y: number; turn: number; track: number; at: Coord; type: string; accent: number; px: number; secs: number; rain?: number; alpha?: number }): void {
    this.canvas.style.transform = `translate(${o.x - BOX / 2}px, ${o.y - BOX / 2}px)`; this.canvas.style.opacity = String(o.alpha ?? 1);
    const id = modelFor(o.type); if (!id) return;
    if (this.type !== id) { this.type = id; this.loaded = false; void loadModel(id).then((m) => { if (this.ended || this.type !== id) return; this.body.clear(); this.body.add(paintedCopy(m, o.accent)); this.length = m.length; this.shape(m.root); this.loaded = true; this.last = ""; this.changed(); }, () => undefined); return; }
    if (!this.loaded) return;
    const up = sunAltitude(o.at, o.secs), key = [Math.round(o.turn * 200), Math.round(o.px), Math.round(up), o.rain ?? 0].join(); if (key === this.last) return; this.last = key;
    // Where the sun is on the screen: its bearing, turned as the map has turned the plane's.
    const l = lightFor(up, o.rain), a = bearing(o.at, subsolarPoint(o.secs)) * DEG - o.track * DEG + o.turn, e = Math.max(up, 12) * DEG, s = new Vector3(Math.sin(a) * Math.cos(e), Math.sin(e), -Math.cos(a) * Math.cos(e));
    this.sun.position.copy(s).multiplyScalar(200); this.sun.color.setRGB(...l.sun); this.sun.intensity = l.power * 1.05; this.sky.color.setRGB(...l.zenith).lerp(new Color(1, 1, 1), 0.35); this.sky.intensity = 0.35 + l.fill * 0.8;
    const u = this.airMat.uniforms; (u["zenith"]!.value as Color).setRGB(...l.zenith); (u["horizon"]!.value as Color).setRGB(...l.horizon); (u["sunAt"]!.value as Vector3).copy(s); u["power"]!.value = l.power / 3;
    const air = new Scene(); air.add(this.air); this.env?.dispose(); this.env = this.pm.fromScene(air, 0, 0.1, 100); this.scene.environment = this.env.texture; this.scene.environmentIntensity = 1.25;
    const half = (this.length / o.px) * (BOX / 2); Object.assign(this.cam, { left: -half, right: half, top: half, bottom: -half }); this.cam.updateProjectionMatrix();
    this.body.rotation.order = "YXZ"; this.body.rotation.y = Math.atan2(-Math.cos(o.turn), -Math.sin(o.turn));
    // The ground is one plane-length down: near enough to belong to it, far enough to look like flying.
    const down = this.length * 0.62, day = Math.min(1, l.power / 2); this.shade.visible = day > 0.05; this.shade.position.set(-(s.x / Math.max(s.y, 0.5)) * down, -down, -(s.z / Math.max(s.y, 0.5)) * down); this.shade.rotation.y = this.body.rotation.y; this.shadeMat.uniforms["strength"]!.value = 0.55 * day; this.shadeMat.uniforms["soft"]!.value = 2.3;
    this.gl.setClearColor(0, 0); this.gl.render(this.scene, this.cam);
  }
  private shape(root: Group["children"][number]): void {
    const t = new WebGLRenderTarget(256, 256, { generateMipmaps: true, minFilter: LinearMipmapLinearFilter }), s = new Scene(), r = 44, c = new OrthographicCamera(-r, r, r, -r, 0, 200);
    s.overrideMaterial = new MeshBasicMaterial({ color: 0, side: DoubleSide }); s.add(root.clone(true)); c.position.set(0, 100, 0); c.up.set(0, 0, -1); c.lookAt(0, 0, 0);
    this.gl.setClearColor(0, 0); this.gl.setRenderTarget(t); this.gl.clear(); this.gl.render(s, c); this.gl.setRenderTarget(null); this.shadeMat.uniforms["shape"]!.value = t.texture;
  }
  end(): void { this.ended = true; this.env?.dispose(); this.pm.dispose(); this.gl.dispose(); }
}
