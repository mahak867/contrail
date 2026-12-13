import { applyD1Migrations, env } from "cloudflare:test";

// Each test file gets fresh, isolated storage; apply the schema to it.
await applyD1Migrations(env.DB, (env as unknown as { TEST_MIGRATIONS: Parameters<typeof applyD1Migrations>[1] }).TEST_MIGRATIONS);
