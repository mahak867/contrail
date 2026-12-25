import react from "@vitejs/plugin-react";
import type { Plugin } from "vite";
import { defineConfig } from "vitest/config";

/**
 * What a post or chat shows beside a link to the coming-soon page. Those need the site's full address, so they are
 * added only when the build is told it: SITE_URL=https://keepsky.example npm run build
 */
const shareTags = (): Plugin => ({
  name: "share-tags",
  transformIndexHtml(html) {
    const site = process.env.SITE_URL?.replace(/\/+$/, "");
    if (!site) return html.replace("<!--share-->", "");
    if (!/^https:\/\/[a-z0-9.-]+$/.test(site)) throw new Error("SITE_URL must look like https://keepsky.example");
    const tags = [["og:type", "website"], ["og:title", "Keepsky: a flight tracker for people who pick the window seat"], ["og:description", "It isn't finished yet. Join the list for first access and a founder discount."], ["og:url", `${site}/early-access`], ["og:image", `${site}/early/share.jpg`]];
    return html.replace("<!--share-->", [...tags.map(([p, c]) => `<meta property="${p}" content="${c}" />`), '<meta name="twitter:card" content="summary_large_image" />', `<link rel="canonical" href="${site}/early-access" />`].join("\n    "));
  },
});

export default defineConfig({
  plugins: [react(), shareTags()],
  build: {
    // light-dark() colours need these versions (all from the first half of 2024 or earlier).
    target: ["es2022", "safari17.5", "ios17.5", "chrome123", "firefox120"],
    // Strict CSP (public/_headers): nothing may be inlined as a data: script or style.
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
    // The app, the coming-soon page, the owner's view of its list and the move from the old address.
    rolldownOptions: { input: ["index.html", "early-access.html", "early-access-list.html", "move.html"] },
  },
  server: { proxy: { "/v1": "http://localhost:8787", "/ph": "http://localhost:8787", "/session": "http://localhost:8787", "/data/live": "http://localhost:8787" } },
  test: { environment: "happy-dom", include: ["test/**/*.test.ts", "test/**/*.test.tsx"] },
});
