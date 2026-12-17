import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-v1-cancel-cli-"));
let firstRequest;
const firstReceived = new Promise(resolve => { firstRequest = resolve; });

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      JSON.parse(Buffer.concat(chunks).toString("utf8"));
      firstRequest();
      setTimeout(() => {
        if (!res.destroyed && !res.writableEnded) {
          res.writeHead(500);
          res.end("cancelled turn should not finish");
        }
      }, 1000);
    } catch (error) {
      res.writeHead(500);
      res.end(String(error?.stack ?? error));
    }
  });
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const { port } = server.address();

const proc = spawn(
  process.env.MOON_BIN || "moon",
  ["run", "--target", "native", "cmd/pim", "--", "acp"],
  {
    env: {
      ...process.env,
      DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
      PIM_CONFIG_DIR: join(dir, "config"),
      PIM_SESSION_DIR: join(dir, "sessions"),
      DEEPSEEK_API_KEY: "offline-fixture-key",
    },
    stdio: ["pipe", "pipe", "pipe"],
  },
);

let buffer = "";
let nextId = 1;
const pending = new Map();
let stderr = "";
proc.stderr.on("data", chunk => { stderr += chunk; });
proc.stdout.on("data", chunk => {
  buffer += chunk;
  while (true) {
    const index = buffer.indexOf("\n");
    if (index < 0) break;
    const line = buffer.slice(0, index);
    buffer = buffer.slice(index + 1);
    if (!line.trim()) continue;
    const obj = JSON.parse(line);
    if (obj.id !== undefined && pending.has(obj.id)) {
      const { resolve, reject } = pending.get(obj.id);
      pending.delete(obj.id);
      if (obj.error) reject(new Error(JSON.stringify(obj.error)));
      else resolve(obj.result);
    }
  }
});
function request(method, params) {
  const id = nextId++;
  const promise = new Promise((resolve, reject) => pending.set(id, { resolve, reject }));
  proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
  return promise;
}
function notify(method, params) {
  proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method, params }) + "\n");
}
function withTimeout(promise, label) {
  return Promise.race([
    promise,
    new Promise((_, reject) => setTimeout(() => reject(new Error(`${label} timed out\n${stderr}`)), 3000)),
  ]);
}

try {
  await request("initialize", { protocolVersion: 1, clientCapabilities: {} });
  const session = await request("session/new", { cwd: dir, mcpServers: [] });
  const first = request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "first slow" }],
  });
  await firstReceived;
  const second = request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "second queued" }],
  });
  await new Promise(resolve => setTimeout(resolve, 50));
  notify("session/cancel", { sessionId: session.sessionId });
  const [a, b] = await withTimeout(Promise.all([first, second]), "cancelled prompts");
  assert.equal(a.stopReason, "cancelled");
  assert.equal(b.stopReason, "cancelled");
  console.log("acp-v1-cancel-contract-ok");
} finally {
  proc.stdin.end();
  await new Promise(resolve => {
    const timer = setTimeout(() => proc.kill("SIGKILL"), 2000);
    proc.on("close", () => { clearTimeout(timer); resolve(); });
  });
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
