import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { MAX_CLIENT_THUMB_BYTES, declaredSizeProblem, etagMatches, jpegSize, photoETag, photoShapeProblem, photoTint, thumbProblem } from "../src/media";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const D1_ONLY: Env = { ...E, PHOTOS: undefined };

let counter = 0x5000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string; body?: unknown; raw?: Uint8Array; type?: string; headers?: Record<string, string>; e?: Env };
function call(method: string, path: string, opts: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": `10.9.${counter % 250}.${Math.floor(Math.random() * 250)}`, ...opts.headers };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: BodyInit | undefined;
  if (opts.raw) {
    body = opts.raw;
    headers["content-type"] = opts.type ?? "image/jpeg";
  } else if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(path.startsWith("http") ? path : BASE + path, { method, headers, body }), opts.e ?? E);
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(e: Env = E): Promise<string> {
  const t = token();
  expect((await call("PUT", "/v1/social/me", { token: t, body: { displayName: "Media Person" }, e })).status).toBe(200);
  return t;
}

/** A JPEG-shaped byte string: SOI, a JFIF APP0 segment, a frame header of the given size, then filler. */
function fakeJpeg(width: number, height: number, size = 3000, frame = 0xc0): Uint8Array {
  const head = [
    0xff, 0xd8,
    0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    // A DHT segment first: its marker sits in the frame range but is not a frame.
    0xff, 0xc4, 0x00, 0x04, 0x00, 0x00,
    0xff, frame, 0x00, 0x11, 0x08, height >> 8, height & 0xff, width >> 8, width & 0xff, 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    0xff, 0xda, 0x00, 0x0c, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3f, 0x00,
  ];
  const b = new Uint8Array(Math.max(size, head.length + 2));
  // getRandomValues fills at most 64 KB at a time.
  for (let i = 0; i < b.length; i += 65536) b.set(crypto.getRandomValues(new Uint8Array(Math.min(65536, b.length - i))), i);
  b.set(head);
  b.set([0xff, 0xd9], b.length - 2);
  return b;
}

async function ticket(t: string, extra: Record<string, unknown> = {}, e: Env = E, width = 2048, height = 1536): Promise<any> {
  const full = fakeJpeg(width, height, 8000);
  const tk = await j(call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: full.length, width, height, ...extra }, e }));
  expect((await call("PUT", tk.uploadURL, { token: t, raw: full, e })).status).toBe(200);
  return tk;
}

describe("thumbnail helpers", () => {
  it("reads a JPEG's size from its frame header", () => {
    expect(jpegSize(fakeJpeg(480, 360))).toEqual({ width: 480, height: 360 });
    // Progressive JPEGs too.
    expect(jpegSize(fakeJpeg(300, 480, 500, 0xc2))).toEqual({ width: 300, height: 480 });
    expect(jpegSize(new Uint8Array([0xff, 0xd8, 0xff, 0xd9]))).toBeNull();
    expect(jpegSize(new Uint8Array(200))).toBeNull();
    // Cut off in the middle of the frame header.
    expect(jpegSize(fakeJpeg(480, 360).slice(0, 30))).toBeNull();
  });

  it("checks a thumbnail against its photo", () => {
    const photo = { width: 2048, height: 1536 };
    expect(thumbProblem({ width: 480, height: 360 }, photo)).toBeNull();
    expect(thumbProblem({ width: 1080, height: 810 }, photo)).toBeNull();
    expect(thumbProblem({ width: 1200, height: 900 }, photo)).toBe("bad_dimensions");
    expect(thumbProblem({ width: 360, height: 480 }, photo)).toBe("wrong_shape");
    expect(thumbProblem({ width: 480, height: 10 }, photo)).toBe("bad_dimensions");
    // Never bigger than the photo itself.
    expect(thumbProblem({ width: 480, height: 360 }, { width: 400, height: 300 })).toBe("bad_dimensions");
    // A pixel of rounding on a narrow panorama is fine.
    expect(thumbProblem({ width: 480, height: 61 }, { width: 2048, height: 256 })).toBeNull();
  });

  it("refuses strips and photos that aren't the size they said", () => {
    expect(photoShapeProblem(2048, 1536)).toBeNull();
    expect(photoShapeProblem(2048, 384)).toBeNull();
    expect(photoShapeProblem(256, 2048)).toBeNull();
    expect(photoShapeProblem(4096, 16)).toBe("odd_shape");
    expect(photoShapeProblem(0, 100)).toBe("bad_dimensions");
    expect(declaredSizeProblem("image/jpeg", fakeJpeg(2048, 1536), { width: 2048, height: 1536 })).toBeNull();
    // Stored on its side with an orientation flag, from an older app.
    expect(declaredSizeProblem("image/jpeg", fakeJpeg(1536, 2048), { width: 2048, height: 1536 })).toBeNull();
    expect(declaredSizeProblem("image/jpeg", fakeJpeg(4000, 3000), { width: 2048, height: 1536 })).toBe("dimensions_mismatch");
    // Nothing to check against: no frame header, or not a JPEG.
    expect(declaredSizeProblem("image/jpeg", new Uint8Array([0xff, 0xd8, 0xff, 0xd9]), { width: 2048, height: 1536 })).toBeNull();
    expect(declaredSizeProblem("image/webp", fakeJpeg(10, 10), { width: 2048, height: 1536 })).toBeNull();
  });

  it("matches ETags the way caches send them", () => {
    const tag = photoETag("abc", "thumb");
    expect(tag).toBe('"abc.thumb"');
    const req = (v?: string) => new Request(BASE, { headers: v ? { "if-none-match": v } : {} });
    expect(etagMatches(req(tag), tag)).toBe(true);
    expect(etagMatches(req(`"other", W/${tag}`), tag)).toBe(true);
    expect(etagMatches(req("*"), tag)).toBe(true);
    expect(etagMatches(req('"abc.full"'), tag)).toBe(false);
    expect(etagMatches(req(), tag)).toBe(false);
  });

  it("keeps only plain colours", () => {
    expect(photoTint("#1A2b3C")).toBe("#1a2b3c");
    for (const bad of ["red", "#12345", "#1234567", "1a2b3c", 0x1a2b3c, null, "#12345g"]) expect(photoTint(bad)).toBeNull();
  });
});

describe("thumbnails from the app", () => {
  it("stores the app's thumbnail and colour and serves both with the post", async () => {
    const t = await person();
    const tk = await ticket(t, { tint: "#3A5F8C" });
    expect(tk.thumbUploadURL).toBe(tk.uploadURL.replace("?", "/thumb?"));
    const thumb = fakeJpeg(480, 360, 4000);
    const put = await call("PUT", tk.thumbUploadURL, { token: t, raw: thumb });
    expect(put.status).toBe(200);
    expect(await put.json()).toMatchObject({ photoId: tk.photoId, width: 480, height: 360 });
    const post = (await j(call("POST", "/v1/social/posts", { token: t, body: { caption: "", photoId: tk.photoId } }))).post;
    expect(post.photo).toMatchObject({ width: 2048, height: 1536, tint: "#3a5f8c" });
    expect(post.photo.thumbURL).toContain("/thumb?");
    const got = await call("GET", post.photo.thumbURL);
    expect(got.status).toBe(200);
    expect(got.headers.get("content-type")).toBe("image/jpeg");
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(thumb);
    // One thumbnail per photo.
    expect((await call("PUT", tk.thumbUploadURL, { token: t, raw: thumb })).status).toBe(409);
  });

  it("closes the helper's thumbnail job", async () => {
    const t = await person();
    const tk = await ticket(t);
    const before = await E.DB.prepare("SELECT status FROM jobs WHERE target = ?1 AND kind = 'thumbnail'").bind(tk.photoId).first<{ status: string }>();
    expect(before?.status).toBe("queued");
    expect((await call("PUT", tk.thumbUploadURL, { token: t, raw: fakeJpeg(480, 360) })).status).toBe(200);
    const after = await E.DB.prepare("SELECT status, result FROM jobs WHERE target = ?1 AND kind = 'thumbnail'").bind(tk.photoId).first<{ status: string; result: string }>();
    expect(after).toEqual({ status: "done", result: '{"skipped":"client_thumb"}' });
  });

  it("works without R2", async () => {
    const t = await person(D1_ONLY);
    const tk = await ticket(t, {}, D1_ONLY, 1536, 2048);
    const thumb = fakeJpeg(360, 480);
    expect((await call("PUT", tk.thumbUploadURL, { token: t, raw: thumb, e: D1_ONLY })).status).toBe(200);
    const row = await E.DB.prepare("SELECT data FROM photo_blobs WHERE photo_id = ?1 AND variant = 'thumb'").bind(tk.photoId).first<{ data: ArrayBuffer }>();
    expect(row).not.toBeNull();
    const post = (await j(call("POST", "/v1/social/posts", { token: t, body: { photoId: tk.photoId }, e: D1_ONLY }))).post;
    expect(post.photo.tint).toBeNull();
    expect(new Uint8Array(await (await call("GET", post.photo.thumbURL, { e: D1_ONLY })).arrayBuffer())).toEqual(thumb);
  });

  it("refuses thumbnails that don't fit", async () => {
    const t = await person();
    const other = await person();
    const tk = await ticket(t);
    const url: string = tk.thumbUploadURL;
    // Someone else, a bad signature, the wrong type, a declared size over the cap.
    expect((await call("PUT", url, { token: other, raw: fakeJpeg(480, 360) })).status).toBe(403);
    expect((await call("PUT", url.replace(/sig=(.)/, (_: string, c: string) => `sig=${c === "0" ? "1" : "0"}`), { token: t, raw: fakeJpeg(480, 360) })).status).toBe(403);
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(480, 360), type: "image/webp" })).status).toBe(415);
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(480, 360), headers: { "content-length": String(MAX_CLIENT_THUMB_BYTES + 1) } })).status).toBe(413);
    // Too big, the wrong shape, not a JPEG.
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(480, 360, MAX_CLIENT_THUMB_BYTES + 10) })).status).toBe(413);
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(1600, 1200) })).status).toBe(400);
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(360, 480) })).status).toBe(400);
    expect((await call("PUT", url, { token: t, raw: new Uint8Array(600).fill(7) })).status).toBe(400);
    // Still none stored, so a good one goes in.
    expect((await call("PUT", url, { token: t, raw: fakeJpeg(480, 360) })).status).toBe(200);
  });
});

describe("photo checks and caching", () => {
  it("refuses an odd shape before anything is stored", async () => {
    const t = await person();
    const r = await call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: 5000, width: 4000, height: 300 } });
    expect(r.status).toBe(400);
    expect(await r.json()).toMatchObject({ error: "odd_shape" });
  });

  it("refuses a JPEG that isn't the size it was declared at", async () => {
    const t = await person();
    const tk = await j(call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: 8000, width: 2048, height: 1536 } }));
    const wrong = await call("PUT", tk.uploadURL, { token: t, raw: fakeJpeg(4000, 3000, 8000) });
    expect(wrong.status).toBe(400);
    expect(await wrong.json()).toMatchObject({ error: "dimensions_mismatch" });
    // Still pending, so the right bytes go in.
    expect((await call("PUT", tk.uploadURL, { token: t, raw: fakeJpeg(2048, 1536, 8000) })).status).toBe(200);
  });

  it("serves photos with a strong ETag and answers 304 without reading D1", async () => {
    const t = await person();
    const tk = await ticket(t);
    expect((await call("PUT", tk.thumbUploadURL, { token: t, raw: fakeJpeg(480, 360) })).status).toBe(200);
    const post = (await j(call("POST", "/v1/social/posts", { token: t, body: { photoId: tk.photoId } }))).post;
    for (const [url, variant] of [[post.photo.url, "full"], [post.photo.thumbURL, "thumb"]] as const) {
      const first = await call("GET", url);
      expect(first.status).toBe(200);
      const etag = first.headers.get("etag");
      expect(etag).toBe(`"${tk.photoId}.${variant}"`);
      expect(first.headers.get("cache-control")).toMatch(/^private, max-age=\d+, immutable$/);
      await first.arrayBuffer();
      const again = await call("GET", url, { headers: { "if-none-match": etag! } });
      expect(again.status).toBe(304);
      expect(again.headers.get("etag")).toBe(etag);
      expect(again.headers.get("cache-control")).toMatch(/immutable/);
      expect(await again.text()).toBe("");
    }
    // A bad signature never gets a 304.
    const forged = (post.photo.thumbURL as string).replace(/sig=(.)/, (_: string, c: string) => `sig=${c === "0" ? "1" : "0"}`);
    expect((await call("GET", forged, { headers: { "if-none-match": `"${tk.photoId}.thumb"` } })).status).toBe(403);
  });
});
