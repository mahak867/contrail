// What the helper does with each job. Image work uses sharp (libvips), which has ready-made builds for ARM64 Linux.

import { THUMB_LONG_SIDE, THUMB_MAX_BYTES, captionLabels, verdictFor } from "./checks.mjs";

let sharpModule;
/** Loaded on first use, so the pure checks and their tests don't need the native library. */
async function sharp() {
  sharpModule ??= (await import("sharp")).default;
  return sharpModule;
}

/** A JPEG thumbnail: turned upright, long side at most 640 px, no metadata (sharp drops EXIF and GPS by default). */
export async function makeThumbnail(input) {
  const s = await sharp();
  for (const quality of [72, 60, 45]) {
    const out = await s(input, { failOn: "error", limitInputPixels: 40_000_000 })
      .rotate()
      .resize({ width: THUMB_LONG_SIDE, height: THUMB_LONG_SIDE, fit: "inside", withoutEnlargement: true })
      .jpeg({ quality, mozjpeg: true })
      .toBuffer();
    if (out.length <= THUMB_MAX_BYTES) return out;
  }
  throw new Error("thumbnail_too_large");
}

/** Labels about the photo itself. For now only whether it decodes; see the note in checks.mjs. */
export async function imageLabels(input) {
  try {
    const s = await sharp();
    const meta = await s(input, { failOn: "error", limitInputPixels: 40_000_000 }).metadata();
    return meta.width && meta.height ? [] : ["unreadable_image"];
  } catch {
    return ["unreadable_image"];
  }
}

/** Runs one job against the Worker. Throws on failure; the caller reports it so the job is retried. */
export async function runJob(client, job, log = console) {
  if (job.kind === "thumbnail") {
    const original = await client.photo(job.id);
    const thumb = await makeThumbnail(original);
    await client.putThumb(job.id, thumb);
    log.info?.(`thumbnail ${job.id}: ${original.length} → ${thumb.length} bytes`);
    return;
  }
  if (job.kind === "moderate") {
    const labels = captionLabels(job.input?.caption ?? "");
    if (job.input?.hasPhoto) {
      try {
        labels.push(...(await imageLabels(await client.photo(job.id))));
      } catch (e) {
        // The photo was deleted meanwhile (404): judge the caption alone.
        if (e.status !== 404) throw e;
      }
    }
    const verdict = verdictFor(labels);
    await client.result(job.id, verdict, labels);
    log.info?.(`check ${job.id}: ${verdict}${labels.length ? ` (${labels.join(", ")})` : ""}`);
    return;
  }
  throw new Error(`unknown job kind ${job.kind}`);
}
