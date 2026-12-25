// Runs before the page is drawn: the moving version only starts where motion is welcome and there is room for it.
// Everything else, no script included, is the same page laid out as ordinary sections (class "still").
(() => {
  const c = document.documentElement.classList; let off = false;
  try { off = localStorage.getItem("early.motion") === "off"; } catch { /* storage is blocked: motion stays on */ }
  if (off || matchMedia("(prefers-reduced-motion: reduce)").matches || matchMedia("(max-height: 430px)").matches) return;
  c.replace("still", "loading");
  // If the pictures or the 3D phone are too slow, the page opens as an ordinary one instead of making anyone wait. Only
  // time spent looking at it counts: a tab opened in the background waits for you.
  let waited = 0; const watch = setInterval(() => {
    if (!c.contains("loading") || c.contains("opening")) { clearInterval(watch); return; }
    if (!document.hidden && ++waited > 40) c.replace("loading", "still"); // ten seconds
    else if (waited > 14) c.add("slow"); // the way past it shows
  }, 250);
})();
