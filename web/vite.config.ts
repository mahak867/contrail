import react from "@vitejs/plugin-react";
import type { Plugin } from "vite";
import { defineConfig } from "vitest/config";
import { ADDRESS, fill, NAME, EARLY_OFF } from "./src/early/brand";

/**
 * Puts the name and contact email into the early access pages (src/early/brand.ts), and what a post or chat shows
 * beside a link to the launch page. SITE_URL=https://... points those links at another address.
 */
const earlyPages = (): Plugin => ({
  name: "early-pages",
  transformIndexHtml(html) {
    const site = (process.env.SITE_URL || ADDRESS).replace(/\/+$/, "");
    if (!/^https:\/\/[a-z0-9.-]+$/.test(site)) throw new Error("SITE_URL must look like https://site.example");
    const tags = [["og:type", "website"], ["og:title", `${NAME}: a flight tracker for people who pick the window`], ["og:description", `It isn't finished yet. Join early for free, or for ${EARLY_OFF}% off your first year of Premium.`], ["og:url", `${site}/early-access`], ["og:image", `${site}/early/share.jpg`]];
    return fill(html).replace("<!--share-->", [...tags.map(([p, c]) => `<meta property="${p}" content="${c}" />`), '<meta name="twitter:card" content="summary_large_image" />', `<link rel="canonical" href="${site}/early-access" />`].join("\n    "));
  },
});

export default defineConfig({
  plugins: [react(), earlyPages()],
  build: {
    // light-dark() colours need these versions (all from the first half of 2024 or earlier).
    target: ["es2022", "safari17.5", "ios17.5", "chrome123", "firefox120"],
    // Strict CSP (public/_headers): nothing may be inlined as a data: script or style.
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
    // The app, the launch page, the owner's view of its list and the move from the old address.
    rolldownOptions: { input: ["index.html", "early-access.html", "early-access-list.html", "move.html"], output: { comments: { legal: true } } },
    // The launch page's 3D phone brings three.js (200 KB compressed), and only that page loads it.
    chunkSizeWarningLimit: 800,
  },
  server: { proxy: { "/v1": "http://localhost:8787", "/ph": "http://localhost:8787", "/session": "http://localhost:8787", "/data/live": "http://localhost:8787" } },
  test: { environment: "happy-dom", include: ["test/**/*.test.ts", "test/**/*.test.tsx"] },
});
