// Load-test harness around the real Worker (src/index.ts). scripts/loadtest.mjs bundles this file with esbuild and
// runs it in Miniflare (workerd + a local D1). It changes nothing in the Worker: it only wraps env.DB so every
// statement's rows_read / rows_written (D1's own meta) are added up per request and returned in x-lt-* headers.
// Never deployed: wrangler.toml points at src/index.ts.

import worker from "../src/index.ts";

function metered(db) {
  const total = { read: 0, written: 0, queries: 0, calls: 0, sqlMs: 0 };
  const add = (meta) => {
    total.read += meta?.rows_read ?? 0;
    total.written += meta?.rows_written ?? 0;
    total.sqlMs += meta?.timings?.sql_duration_ms ?? 0;
    total.queries++;
  };
  const targets = new WeakMap();
  const wrap = (st) => {
    const proxy = new Proxy(st, {
      get(target, prop) {
        if (prop === "bind") return (...a) => wrap(target.bind(...a));
        if (prop === "all" || prop === "run") {
          return async () => {
            const r = await target.all();
            add(r.meta);
            total.calls++;
            return r;
          };
        }
        if (prop === "first") {
          return async (col) => {
            const r = await target.all();
            add(r.meta);
            total.calls++;
            const row = r.results[0] ?? null;
            return col ? (row?.[col] ?? null) : row;
          };
        }
        const v = Reflect.get(target, prop);
        return typeof v === "function" ? v.bind(target) : v;
      },
    });
    targets.set(proxy, st);
    return proxy;
  };
  const db2 = {
    prepare: (sql) => wrap(db.prepare(sql)),
    batch: async (stmts) => {
      const r = await db.batch(stmts.map((s) => targets.get(s) ?? s));
      r.forEach((x) => add(x.meta));
      total.calls++;
      return r;
    },
    exec: (sql) => db.exec(sql),
    withSession: (...a) => db.withSession(...a),
    dump: () => db.dump(),
  };
  return { db: db2, total };
}

export default {
  async fetch(req, env, ctx) {
    const { db, total } = metered(env.DB);
    // Work passed to waitUntil (edge-cache writes) is awaited before the counters are read.
    const pending = [];
    const ctx2 = { waitUntil: (p) => pending.push(p), passThroughOnException: () => ctx.passThroughOnException() };
    const res = await worker.fetch(req, { ...env, DB: db }, ctx2);
    // Read the body first, so the counters include everything the response needed.
    const body = await res.arrayBuffer();
    await Promise.allSettled(pending);
    const headers = new Headers(res.headers);
    headers.set("x-lt-rows-read", String(total.read));
    headers.set("x-lt-rows-written", String(total.written));
    headers.set("x-lt-queries", String(total.queries));
    headers.set("x-lt-calls", String(total.calls));
    headers.set("x-lt-sql-ms", total.sqlMs.toFixed(3));
    return new Response(req.method === "HEAD" ? null : body, { status: res.status, headers });
  },
};
