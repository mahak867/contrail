// Feed media sent by the app itself: the small thumbnail it makes on the device, and the photo's main colour.
//
//   PUT /v1/social/uploads/<id>/thumb?exp&sig   the thumbnail (image/jpeg), with the same signature as the photo's
//                                               upload URL; POST /v1/social/uploads returns it as thumbUploadURL
//
// The app resizes, turns upright and strips every photo before it leaves the phone (Contrail/Services/
// FeedMediaPipeline.swift), so it can make the feed-sized thumbnail at the same time for almost nothing. A thumbnail sent this
// way is stored as the photo's existing "thumb" variant (has_thumb = 1), in R2 or D1 like the photo, and any queued
// thumbnail job for the optional background helper is closed, so the helper never does the same work twice. It is
// taken only until the photo is attached to a post or avatar (409 photo_attached after that); attaching a photo that
// has one queues a moderation check of the thumbnail itself (src/jobs.ts), since the feed's small cards show it. Older
// apps that send no thumbnail still get one from the helper when it runs, and the full photo when it doesn't.
//
// The main colour ("#rrggbb", POST /v1/social/uploads {tint}) is shown as the photo's placeholder while it loads.
//
// Also here, for every photo: odd shapes refused when the upload is asked for (before anything is stored), a JPEG
// whose own frame header disagrees with the size it was declared at refused when its bytes arrive, and a strong
// ETag on GET /ph/... so an app that already has the bytes gets a 304 without a D1 read.

import type { Env } from "./env";
import { HttpError, json, readBody } from "./http";
import { ID, MIN_PHOTO_SIDE, looksLike, putBytes, sameHex, signUpload } from "./photos";

/**
 * Largest thumbnail the app may send. The app sends a feed-sized copy, 1,080 pixels on the long side (sharp in a
 * full-width feed cell on a 3x phone) and usually 80-180 KB; the helper's own thumbnails keep MAX_THUMB_BYTES.
 */
export const MAX_CLIENT_THUMB_BYTES = 250_000;
/** Longest side a thumbnail from the app may have. The app sends 1080; the helper makes 640. */
export const MAX_CLIENT_THUMB_SIDE = 1080;
/** Photo states that still take a thumbnail from the app: not yet on a post or avatar. */
export const THUMB_OPEN_STATUSES: readonly string[] = ["pending", "uploaded"];
/** How far a thumbnail's shape may differ from its photo's (rounding to whole pixels moves it a little). */
export const THUMB_ASPECT_TOLERANCE = 0.03;

/**
 * Longest-to-shortest side ratio a photo may have. A phone panorama sized down by the app is about 5:1; anything
 * past 8:1 is a strip that would be a sliver in the feed (the app shows photos between 4:5 and 2:1).
 */
export const MAX_PHOTO_ASPECT = 8;

/** Why a photo of this declared size can't be uploaded (beyond the side and pixel limits), or null when it can. */
export function photoShapeProblem(width: number, height: number): string | null {
  if (width <= 0 || height <= 0) return "bad_dimensions";
  return Math.max(width, height) / Math.min(width, height) > MAX_PHOTO_ASPECT ? "odd_shape" : null;
}

/**
 * Checks a photo's bytes against the size it was declared at. Only a JPEG with a readable frame header is checked
 * (WebP and older uploads pass). Either orientation is accepted, because an older app may declare the size the
 * photo is shown at while the file stores it on its side with an orientation flag.
 */
export function declaredSizeProblem(type: string, bytes: Uint8Array, declared: { width: number; height: number }): string | null {
  if (type !== "image/jpeg") return null;
  const size = jpegSize(bytes);
  if (!size) return null;
  const same = size.width === declared.width && size.height === declared.height;
  const turned = size.width === declared.height && size.height === declared.width;
  return same || turned ? null : "dimensions_mismatch";
}

/**
 * The ETag of a stored photo variant. The bytes behind a photo id and variant are written once and never change
 * (a second upload gets 409), so the id and variant are a strong validator and no hashing is needed.
 */
export function photoETag(photoId: string, variant: string): string {
  return `"${photoId}.${variant}"`;
}

/** True when the request's If-None-Match names this ETag (or "*"). Weak forms match too, as RFC 9110 says for GET. */
export function etagMatches(req: Request, etag: string): boolean {
  const header = req.headers.get("if-none-match");
  if (!header) return false;
  return header.split(",").some((part) => {
    const t = part.trim();
    return t === "*" || t === etag || t === `W/${etag}`;
  });
}

/** A "#rrggbb" colour in lower case, or null for anything else. */
export function photoTint(raw: unknown): string | null {
  if (typeof raw !== "string" || !/^#[0-9a-fA-F]{6}$/.test(raw)) return null;
  return raw.toLowerCase();
}

/**
 * Width and height from a JPEG's frame header, or null when the bytes aren't a JPEG with one. Reads only the
 * segment headers (a few dozen bytes for a normal file), never the image data.
 */
export function jpegSize(b: Uint8Array): { width: number; height: number } | null {
  if (b.length < 4 || b[0] !== 0xff || b[1] !== 0xd8) return null;
  let i = 2;
  while (i + 3 < b.length) {
    if (b[i] !== 0xff) return null;
    const marker = b[i + 1];
    // Fill bytes between segments.
    if (marker === 0xff) {
      i += 1;
      continue;
    }
    // Markers with no length: TEM and RST0-7. SOS (start of scan) or EOI before a frame header means none.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      i += 2;
      continue;
    }
    if (marker === 0xda || marker === 0xd9) return null;
    const length = (b[i + 2] << 8) | b[i + 3];
    if (length < 2) return null;
    // SOF0-SOF15, except DHT (C4), JPG (C8) and DAC (CC), which share the range.
    const isFrame = marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
    if (isFrame) {
      if (i + 8 >= b.length || length < 7) return null;
      const height = (b[i + 5] << 8) | b[i + 6];
      const width = (b[i + 7] << 8) | b[i + 8];
      return width > 0 && height > 0 ? { width, height } : null;
    }
    i += 2 + length;
  }
  return null;
}

/** Why a thumbnail can't go with this photo, or null when it can. */
export function thumbProblem(thumb: { width: number; height: number }, photo: { width: number; height: number }): string | null {
  const long = Math.max(thumb.width, thumb.height);
  if (Math.min(thumb.width, thumb.height) < MIN_PHOTO_SIDE || long > MAX_CLIENT_THUMB_SIDE) return "bad_dimensions";
  if (thumb.width > photo.width || thumb.height > photo.height) return "bad_dimensions";
  const a = thumb.width / thumb.height;
  const b = photo.width / photo.height;
  // Rounding a short side to whole pixels moves the shape by up to one pixel's worth.
  const slack = THUMB_ASPECT_TOLERANCE + 1 / Math.min(thumb.width, thumb.height);
  if (Math.abs(a - b) / b > slack) return "wrong_shape";
  return null;
}

/** Checks a thumbnail upload's headers before D1 is touched: a declared size over the cap, or not a JPEG. */
export function precheckThumb(req: Request): void {
  const declared = req.headers.get("content-length");
  if (declared !== null && (!/^\d+$/.test(declared) || Number(declared) > MAX_CLIENT_THUMB_BYTES)) throw new HttpError(413, "too_large");
  const type = (req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim();
  if (type !== "image/jpeg") throw new HttpError(415, "wrong_type");
}

/** The thumbnail upload URL that goes with a photo upload URL's signature. */
export function thumbUploadURL(origin: string, photoId: string, exp: number, sig: string): string {
  return `${origin}/v1/social/uploads/${photoId}/thumb?exp=${exp}&sig=${sig}`;
}

/**
 * PUT /v1/social/uploads/<id>/thumb. `account` is asked for only after the cheap header checks, so a refused upload
 * costs no D1 read. A photo has one thumbnail: a second one is refused with 409, which the app treats as done.
 */
export async function putClientThumb(
  req: Request,
  env: Env,
  secret: string,
  url: URL,
  id: string,
  account: () => Promise<{ account_id: string }>,
  now: number,
): Promise<Response> {
  precheckThumb(req);
  if (!ID.test(id)) throw new HttpError(404, "not_found");
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  const a = await account();
  if (!sameHex(sig, await signUpload(secret, id, a.account_id, exp))) throw new HttpError(403, "bad_signature");

  const row = await env.DB.prepare("SELECT owner, status, storage, has_thumb, width, height FROM photos WHERE photo_id = ?1")
    .bind(id)
    .first<{ owner: string; status: string; storage: string; has_thumb: number; width: number; height: number }>();
  if (!row || row.owner !== a.account_id) throw new HttpError(404, "not_found");
  if (row.has_thumb) throw new HttpError(409, "already_uploaded");
  // Only before the photo is on a post or avatar: attaching it queues a check of the thumbnail it has then, so one
  // sent later would never be checked.
  if (!THUMB_OPEN_STATUSES.includes(row.status)) throw new HttpError(409, "photo_attached");

  // Streams at most MAX_CLIENT_THUMB_BYTES and stops there, whatever Content-Length said.
  const bytes = await readBody(req, MAX_CLIENT_THUMB_BYTES);
  if (!looksLike("image/jpeg", bytes)) throw new HttpError(400, "not_an_image");
  const size = jpegSize(bytes);
  if (!size) throw new HttpError(400, "not_an_image");
  const problem = thumbProblem(size, row);
  if (problem) throw new HttpError(400, problem);

  // Claimed in one statement before the bytes are written: only while the photo is still unattached and has no
  // thumbnail, so of two uploads at once only one writes, and none writes once a post or avatar has taken the photo.
  const [claimed] = await env.DB.batch([
    env.DB.prepare(
      `UPDATE photos SET has_thumb = 1 WHERE photo_id = ?1 AND has_thumb = 0 AND status IN (${THUMB_OPEN_STATUSES.map((x) => `'${x}'`).join(", ")})
       RETURNING 1 AS ok`,
    ).bind(id),
    // The helper has nothing left to do for this photo. A job it holds right now finds itself gone and moves on.
    env.DB.prepare(
      `UPDATE jobs SET status = 'done', result = '{"skipped":"client_thumb"}'
       WHERE target = ?1 AND kind = 'thumbnail' AND status IN ('queued', 'leased') AND changes() = 1`,
    ).bind(id),
  ]);
  if (claimed.results.length === 0) throw new HttpError(409, "photo_attached");
  try {
    await putBytes(env, row.storage, id, "thumb", "image/jpeg", bytes);
  } catch (e) {
    await env.DB.prepare("UPDATE photos SET has_thumb = 0 WHERE photo_id = ?1").bind(id).run().catch(() => undefined);
    throw e;
  }
  return json({ photoId: id, thumbBytes: bytes.byteLength, width: size.width, height: size.height });
}
