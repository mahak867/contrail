import react from "@vitejs/plugin-react";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [react()],
  build: {
    // light-dark() colours need these versions (all from the first half of 2024 or earlier).
    target: ["es2022", "safari17.5", "ios17.5", "chrome123", "firefox120"],
    // Strict CSP (public/_headers): nothing may be inlined as a data: script or style.
    assetsInlineLimit: 0,
    modulePreload: { polyfill: false },
  },
  server: { proxy: { "/v1": "http://localhost:8787", "/ph": "http://localhost:8787", "/session": "http://localhost:8787", "/data/live": "http://localhost:8787" } },
  test: { environment: "happy-dom", include: ["test/**/*.test.ts", "test/**/*.test.tsx"] },
});
