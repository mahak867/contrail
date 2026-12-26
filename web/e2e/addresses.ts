// Runs the site at its two real addresses, https://contrail.mahakf.xyz and https://keepsky.mahakf.xyz, without leaving
// this machine: a small proxy answers for both with a throwaway certificate and passes everything to the test server.
// Browsers then apply their real rules for cookies, storage and hidden pages between two addresses of one site.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer, request } from "node:http";
import { createServer as createSecure } from "node:https";
import { connect, type AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { NEW_ADDRESS, OLD_ADDRESS } from "../src/move/shared";

const HOSTS = [OLD_ADDRESS, NEW_ADDRESS].map((a) => new URL(a).host), LOCAL = "localhost:8787";

export interface Addresses { proxy: string; /** Makes one address stop answering, or answer again. */ down: (address: string, on: boolean) => void; close: () => void }
export async function bothAddresses(): Promise<Addresses> {
  const dir = mkdtempSync(join(tmpdir(), "addresses-")), key = join(dir, "key.pem"), cert = join(dir, "cert.pem"), off = new Set<string>();
  execFileSync("openssl", ["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes", "-days", "2", "-subj", "/CN=mahakf.xyz", "-addext", `subjectAltName=${HOSTS.map((h) => `DNS:${h}`).join(",")}`, "-keyout", key, "-out", cert], { stdio: "ignore" });
  const site = createSecure({ key: readFileSync(key), cert: readFileSync(cert) }, (req, res) => {
    const host = req.headers.host ?? "", headers = { ...req.headers, host: LOCAL };
    if (!HOSTS.includes(host) || off.has(host)) { res.writeHead(502).end(); return; }
    // The server compares Origin with its own address, which is another one here.
    if (headers.origin === `https://${host}`) headers.origin = `http://${LOCAL}`;
    const up = request({ host: "127.0.0.1", port: 8787, method: req.method, path: req.url, headers }, (r) => { res.writeHead(r.statusCode ?? 502, r.headers); r.pipe(res); });
    up.on("error", () => res.destroy());
    req.pipe(up);
  });
  await new Promise<void>((r) => site.listen(0, "127.0.0.1", r));
  const front = createServer((_, res) => { res.writeHead(502).end(); });
  front.on("connect", (req, socket) => {
    if (!HOSTS.includes((req.url ?? "").replace(/:443$/, ""))) { socket.end("HTTP/1.1 502 Not here\r\n\r\n"); return; }
    const to = connect((site.address() as AddressInfo).port, "127.0.0.1", () => { socket.write("HTTP/1.1 200 OK\r\n\r\n"); to.pipe(socket); socket.pipe(to); });
    to.on("error", () => socket.destroy()); socket.on("error", () => to.destroy());
  });
  await new Promise<void>((r) => front.listen(0, "127.0.0.1", r));
  return {
    proxy: `http://127.0.0.1:${(front.address() as AddressInfo).port}`,
    down: (a, on) => { const h = new URL(a).host; if (on) off.add(h); else off.delete(h); },
    close: () => { site.closeAllConnections(); site.close(); front.close(); rmSync(dir, { recursive: true, force: true }); },
  };
}
