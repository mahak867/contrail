// The helper's only connection: HTTPS calls to your Contrail Worker with the JOBS_TOKEN secret.

export class WorkerClient {
  /**
   * @param {string} baseURL  e.g. https://contrail-backend.you.workers.dev
   * @param {string} token    the JOBS_TOKEN Worker secret
   * @param {typeof fetch} fetchImpl  replaced in tests
   */
  constructor(baseURL, token, fetchImpl = fetch) {
    const u = new URL(baseURL);
    if (u.protocol !== "https:" && u.hostname !== "localhost" && u.hostname !== "127.0.0.1") throw new Error("CONTRAIL_URL must be https");
    if (!token || token.length < 32) throw new Error("JOBS_TOKEN must be at least 32 characters");
    this.base = u.origin + u.pathname.replace(/\/+$/, "");
    this.token = token;
    this.fetch = fetchImpl;
  }

  async call(method, path, { json, body, type } = {}) {
    const headers = { authorization: `Bearer ${this.token}`, "user-agent": "contrail-helper/1" };
    let payload;
    if (json !== undefined) {
      headers["content-type"] = "application/json";
      payload = JSON.stringify(json);
    } else if (body !== undefined) {
      headers["content-type"] = type;
      payload = body;
    }
    const res = await this.fetch(this.base + path, { method, headers, body: payload, signal: AbortSignal.timeout(30_000) });
    if (!res.ok) {
      const text = await res.text().catch(() => "");
      const err = new Error(`${method} ${path} → ${res.status} ${text.slice(0, 200)}`);
      err.status = res.status;
      throw err;
    }
    return res;
  }

  async claim(kinds, max) {
    const res = await this.call("POST", "/v1/jobs/claim", { json: { kinds, max } });
    return (await res.json()).jobs ?? [];
  }

  async photo(jobId) {
    const res = await this.call("GET", `/v1/jobs/${encodeURIComponent(jobId)}/photo`);
    return Buffer.from(await res.arrayBuffer());
  }

  async putThumb(jobId, jpeg) {
    await this.call("PUT", `/v1/jobs/${encodeURIComponent(jobId)}/thumb`, { body: jpeg, type: "image/jpeg" });
  }

  async result(jobId, verdict, labels) {
    await this.call("POST", `/v1/jobs/${encodeURIComponent(jobId)}/result`, { json: { verdict, labels } });
  }

  async fail(jobId, error) {
    await this.call("POST", `/v1/jobs/${encodeURIComponent(jobId)}/fail`, { json: { error: String(error).slice(0, 200) } });
  }

  async stats() {
    return (await (await this.call("GET", "/v1/jobs/stats")).json()).jobs ?? [];
  }
}
