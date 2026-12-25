// Runs before the page is drawn: the moving version only starts where motion is welcome and there is room for it.
// Everything else, no script included, is the same page laid out as ordinary sections (class "still").
(() => {
  const c = document.documentElement.classList; let off = false;
  try { off = localStorage.getItem("early.motion") === "off"; } catch { /* storage is blocked: motion stays on */ }
  if (off || matchMedia("(prefers-reduced-motion: reduce)").matches || matchMedia("(max-height: 430px)").matches) return;
  c.replace("still", "loading");
  // If the pictures or the 3D phone are too slow, the page opens as an ordinary one instead of making anyone wait.
  setTimeout(() => { if (c.contains("loading") && !window.launch) c.replace("loading", "still"); }, 15000);
})();
