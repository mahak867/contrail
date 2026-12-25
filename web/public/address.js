// The site moved from contrail.mahakf.xyz (its old name) to keepsky.mahakf.xyz. An old link or bookmark opens the same
// page there, and that page fetches what the browser kept here (src/move). It has its own file, loaded before anything
// else, because a browser that still runs the old version offline would otherwise use its saved copy of the page.
if (location.origin === "https://contrail.mahakf.xyz") location.replace("https://keepsky.mahakf.xyz" + location.pathname + location.search + location.hash);
