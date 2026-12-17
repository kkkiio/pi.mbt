import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const dir = mkdtempSync(join(tmpdir(), "pim-opencode-acp-"));
let calls = 0;
let lastRequest = null;

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      assert.equal(req.url, "/v1/chat/completions");
      assert.equal(req.headers.authorization, "Bearer offline-opencode-key");
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      calls += 1;
      lastRequest = { headers: req.headers, body };
      assert.equal(body.model, "glm-5.3");
      assert.equal(body.reasoning_effort, "low");
      assert.equal(body.stream, true);
      const users = body.messages.filter(message => message.role === "user");
      assert.equal(users.at(-1).content, "hello glm");
      res.writeHead(200, { "Content-Type": "text/event-stream" });
      res.end([
        `data: ${JSON.stringify({ choices: [{ index: 0, delta: { role: "assistant", content: "glm " }, finish_reason: null }] })}\n\n`,
        `data: ${JSON.stringify({ choices: [{ index: 0, delta: { content: "ok" }, finish_reason: null }] })}\n\n`,
        `data: ${JSON.stringify({
          choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
          usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 },
        })}\n\n`,
        "data: [DONE]\n\n",
      ].join(""));
    } catch (error) {
      res.writeHead(500);
      res.end(String(error?.stack ?? error));
    }
  });
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
const { port } = server.address();

class AcpClient {
  constructor() {
    this.nextId = 1;
    this.pending = new Map();
    this.notifications = [];
    this.buffer = "";
    this.proc = spawn(
      process.env.MOON_BIN || "moon",
      ["run", "--target", "native", "cmd/pim", "--", "acp"],
      {
        env: {
          ...process.env,
          PIM_CONFIG_DIR: join(dir, "config"),
          PIM_SESSION_DIR: join(dir, "sessions"),
          PIM_PROVIDER: "opencode-go",
          PIM_MODEL: "glm-5.3",
          PIM_THINKING: "low",
          PIM_TOOLS: "bash",
          OPENCODE_API_KEY: "offline-opencode-key",
          OPENCODE_GO_BASE_URL: `http://127.0.0.1:${port}/v1`,
        },
        stdio: ["pipe", "pipe", "pipe"],
      },
    );
    this.stderr = "";
    this.proc.stderr.on("data", chunk => { this.stderr += chunk; });
    this.proc.stdout.on("data", chunk => {
      this.buffer += chunk;
      while (true) {
        const index = this.buffer.indexOf("\n");
        if (index < 0) break;
        const line = this.buffer.slice(0, index);
        this.buffer = this.buffer.slice(index + 1);
        if (!line.trim()) continue;
        const obj = JSON.parse(line);
        if (obj.id !== undefined && this.pending.has(obj.id)) {
          const { resolve, reject } = this.pending.get(obj.id);
          this.pending.delete(obj.id);
          if (obj.error) reject(new Error(JSON.stringify(obj.error)));
          else resolve(obj.result);
        } else if (obj.method) {
          this.notifications.push(obj);
        }
      }
    });
  }
  request(method, params) {
    const id = this.nextId++;
    const promise = new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    return promise;
  }
  updates(sessionId) {
    return this.notifications
      .filter(n => n.method === "session/update" && n.params.sessionId === sessionId)
      .map(n => n.params.update);
  }
  async close() {
    this.proc.stdin.end();
    await new Promise(resolve => this.proc.on("close", resolve));
  }
}

async function waitUntil(predicate, message, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message);
}

try {
  const client = new AcpClient();
  const init = await client.request("initialize", {
    protocolVersion: 2,
    info: { name: "devin", version: "1.0" },
    capabilities: {},
  });
  assert.equal(init.protocolVersion, 2);
  assert.equal(init.capabilities.session.prompt?.image, undefined);
  const session = await client.request("session/new", { cwd: dir });
  assert.ok(session.sessionId);
  const accepted = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "hello glm" }],
  });
  assert.ok(accepted.messageId);
  await waitUntil(
    () => client.updates(session.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "idle state update",
  );
  const idle = client.updates(session.sessionId)
    .find(u => u.sessionUpdate === "state_update" && u.state === "idle");
  assert.equal(idle.stopReason, "end_turn");
  const chunks = client.updates(session.sessionId)
    .filter(u => u.sessionUpdate === "agent_message_chunk")
    .map(u => u.content.text)
    .join("");
  assert.equal(chunks, "glm ok");
  assert.equal(calls, 1);
  assert.equal(lastRequest.headers["x-opencode-session"], session.sessionId);
  const idemAccepted = await client.request("session/prompt", {
    sessionId: session.sessionId,
    idempotencyKey: "idem-1",
    prompt: [{ type: "text", text: "hello glm" }],
  });
  const idemRetry = await client.request("session/prompt", {
    sessionId: session.sessionId,
    idempotencyKey: "idem-1",
    prompt: [{ type: "text", text: "hello glm" }],
  });
  assert.equal(idemRetry.messageId, idemAccepted.messageId);
  await waitUntil(
    () => client.updates(session.sessionId)
      .filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 2,
    "second idle state update",
  );
  assert.equal(calls, 2);
  await assert.rejects(
    client.request("session/prompt", {
      sessionId: session.sessionId,
      prompt: [{ type: "image", mimeType: "image/png", data: "AAAA" }],
    }),
    /image content is not supported/,
  );
  await client.close();
  console.log("opencode-acp-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
