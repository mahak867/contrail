// The small 3D planes: which model stands for which type code, and loading them. tools/planes/build.py makes the files.
import { Box3, Mesh, MeshStandardMaterial, type Object3D } from "three";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";

/** Only true matches: a type that has no model of its own isn't shown as another. */
const SAME: Record<string, string> = { B789: "B789", A21N: "A21N", A321: "A321", B739: "B739", A359: "A359", B77W: "B77W", B38M: "B38M", E75L: "E75L", E75S: "E75L" };
export const modelFor = (type: string | null | undefined): string | null => (type ? (SAME[type] ?? null) : null);
/** Metres from nose to tail, as the files have it. */
export interface Model { root: Object3D; length: number }
const loading = new Map<string, Promise<Model>>();
export function loadModel(id: string): Promise<Model> {
  let p = loading.get(id);
  if (!p) {
    p = new GLTFLoader().loadAsync(`/planes/${id}.glb`).then((g) => { const b = new Box3().setFromObject(g.scene); return { root: g.scene, length: b.max.x - b.min.x }; });
    p.catch(() => loading.delete(id));
    loading.set(id, p);
  }
  return p;
}
/** A copy with its own tail and engine colour. */
export function paintedCopy(m: Model, accent: number): Object3D {
  const o = m.root.clone(true);
  o.traverse((x) => {
    if (!(x instanceof Mesh)) return;
    const mat = x.material as MeshStandardMaterial;
    if (mat.name === "livery") { const own = mat.clone(); own.color.setHex(accent); x.material = own; }
  });
  return o;
}
