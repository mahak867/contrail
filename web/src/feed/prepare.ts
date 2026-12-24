// Gets a chosen photo ready to post, all in this browser: upright, resized, re-encoded as JPEG (which leaves location
// and camera details behind), with the feed's smaller copy and the colour shown while it loads.
import { averageTint, encodeWithin, isHeic, middleSquare, PHOTO, shapeProblem, THUMB, type Encoded, type Size } from "./photo";

export interface Prepared { photo: Encoded<Blob>; thumb: Encoded<Blob> | null; tint: string }
/** A photo that can't be used; the message says what to do instead. */
export class PhotoError extends Error {}

type Source = { image: CanvasImageSource; size: Size; done: () => void };

async function decode(file: Blob): Promise<Source> {
  try {
    const b = await createImageBitmap(file, { imageOrientation: "from-image" });
    return { image: b, size: { width: b.width, height: b.height }, done: () => b.close() };
  } catch {
    // Some browsers decode more formats (or take fewer options) through <img>, which also turns photos upright.
    const url = URL.createObjectURL(file), img = new Image();
    try {
      img.src = url;
      await img.decode();
      if (!img.naturalWidth || !img.naturalHeight) throw new Error("no size");
      return { image: img, size: { width: img.naturalWidth, height: img.naturalHeight }, done: () => URL.revokeObjectURL(url) };
    } catch (e) { URL.revokeObjectURL(url); throw e; }
  }
}
function canvas(s: Size): [HTMLCanvasElement, CanvasRenderingContext2D] {
  const c = document.createElement("canvas");
  c.width = s.width; c.height = s.height;
  const g = c.getContext("2d");
  if (!g) throw new PhotoError("This browser couldn't open the photo. Close some tabs and try again.");
  g.imageSmoothingEnabled = true; g.imageSmoothingQuality = "high";
  return [c, g];
}
/** Draws at each asked size once and encodes from there. Halving in steps keeps fine detail from shimmering. */
function encoder(image: CanvasImageSource, from: { x: number; y: number } & Size) {
  let last: HTMLCanvasElement | null = null;
  return (s: Size, quality: number): Promise<Blob | null> => {
    if (!last || last.width !== s.width || last.height !== s.height) {
      let src: CanvasImageSource = image, r = { ...from };
      while (r.width > s.width * 2.5 && r.width > 4) {
        const half = { width: Math.round(r.width / 2), height: Math.round(r.height / 2) };
        // Phones cap how large a canvas may be; past that, one direct step is fine.
        if (half.width * half.height > 12_000_000) break;
        const [c, g] = canvas(half);
        g.drawImage(src, r.x, r.y, r.width, r.height, 0, 0, half.width, half.height);
        src = c; r = { x: 0, y: 0, ...half };
      }
      const [c, g] = canvas(s);
      // JPEG has no transparency: without this, clear parts turn black.
      g.fillStyle = "#fff"; g.fillRect(0, 0, s.width, s.height);
      g.drawImage(src, r.x, r.y, r.width, r.height, 0, 0, s.width, s.height);
      last = c;
    }
    const c = last;
    return new Promise((ok) => c.toBlob((b) => ok(b && b.type === "image/jpeg" ? b : null), "image/jpeg", quality));
  };
}

export async function prepare(file: File, square = false): Promise<Prepared> {
  const head = new Uint8Array(await file.slice(0, 16).arrayBuffer().catch(() => new ArrayBuffer(0)));
  let src: Source;
  try { src = await decode(file); } catch {
    throw new PhotoError(isHeic(file.name, file.type, head)
      ? "This browser can't open HEIC photos. Open this page in Safari, or save the photo as JPEG and choose it again."
      : "That file couldn't be opened as a photo. Choose a JPEG, PNG or WebP.");
  }
  try {
    const m = middleSquare(src.size);
    const from = square ? { x: m.x, y: m.y, width: m.side, height: m.side } : { x: 0, y: 0, ...src.size };
    const odd = shapeProblem(from);
    if (odd) throw new PhotoError(odd === "strip" ? "That photo is too long and narrow for the feed. Crop it and try again." : "That photo is too small to post.");
    const encode = encoder(src.image, from);
    const photo = await encodeWithin(from, square ? { ...PHOTO, side: 1024, target: 400_000 } : PHOTO, encode);
    if (!photo) throw new PhotoError("That photo couldn't be made small enough to post. Try another one.");
    const thumb = await encodeWithin(photo, square ? { ...THUMB, side: 256, min: 128 } : THUMB, encode);
    const [, g] = canvas({ width: 16, height: 16 });
    g.drawImage(src.image, from.x, from.y, from.width, from.height, 0, 0, 16, 16);
    return { photo, thumb, tint: averageTint(g.getImageData(0, 0, 16, 16).data) };
  } finally { src.done(); }
}
