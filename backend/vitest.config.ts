import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig({
  plugins: [
    cloudflareTest(async () => ({
      remoteBindings: false,
      wrangler: { configPath: "./wrangler.toml" },
      miniflare: {
        bindings: {
          TEST_MIGRATIONS: await readD1Migrations("./migrations"),
          EMAIL_DOMAIN: "example.com",
          KEY_WRAP_SECRET: "test-wrap-secret-not-real",
          FEED_SECRET: "test-feed-secret-not-real",
          JOBS_TOKEN: "test-jobs-token-not-real-0123456789abcdef",
          MOD_TOKEN: "test-mod-token-not-real-0123456789abcdefgh",
          EARLY_LIST_KEY: "test-early-key-not-real-0123456789abcdefgh",
          // Off by default so tests see every write at once; test/feedscale.test.ts turns it on where it is tested.
          FEED_CACHE_SECONDS: "0",
        },
        // The flight feed's optional photo bucket. Tests without it pass PHOTOS: undefined (photos in D1).
        r2Buckets: ["PHOTOS"],
      },
    })),
  ],
  test: {
    setupFiles: ["./test/setup.ts"],
  },
});
