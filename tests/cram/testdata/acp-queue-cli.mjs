import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-queue-"));
let calls = 0;
let releaseFirst = null;
const requests = [];

function textResponse(text, deltas = [text]) {
  const message = {
    type: "message", id: "msg_" + text, role: "assistant", status: "completed",
    content: [{ type: "output_text", text, annotations: [] }],
  };
  return sseResponse([
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
    ...deltas.map(delta => ["response.output_text.delta", { output_index: 0, delta }]),
    ["response.output_item.done", { output_index: 0, item: message }],
    ["response.completed", { response: {
      status: "completed", output: [message], error: null, incomplete_details: null,
      usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
    } }],
  ]);
}

function userText(body) {
  const users = body.input.filter(item => item.role === "user");
  const last = users.at(-1);
  return last?.content?.map(part => part.text ?? "").join("") ?? "";
}

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      calls += 1;
      const text = userText(body);
      requests.push(text);
      res.on("error", () => {});
      res.writeHead(200, { "Content-Type": "text/event-stream" });
      if (text === "stream") {
        const events = textResponse("first-middle-last", ["first", "-middle", "-last"]);
        const boundary = events.lastIndexOf("event: response.output_text.delta");
        res.write(events.slice(0, boundary));
        releaseFirst = () => res.end(events.slice(boundary));
      } else if (text.includes("queue-first")) {
        releaseFirst = () => res.end(textResponse("first-reply"));
      } else if (text.includes("cancel-first")) {
        releaseFirst = () => {
          try { res.end(textResponse("cancelled")); } catch {}
        };
      } else if (text.includes("queue-second")) {
        res.end(textResponse("second-reply"));
      } else if (text.includes("cancel-second")) {
        res.end(textResponse("should-not-run"));
      } else {
        res.end(textResponse(text));
      }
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
          DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
          PIM_CONFIG_DIR: join(dir, "config"),
          PIM_SESSION_DIR: join(dir, "sessions"),
          DEEPSEEK_API_KEY: "offline-fixture-key",
        },
        stdio: ["pipe", "pipe", "pipe"],
      },
    );
    this.stderr = "";
    this.proc.stderr.on("data", chunk => {
      this.stderr += chunk;
    });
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
    const promise = new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
    });
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    return promise;
  }
  notify(method, params) {
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method, params }) + "\n");
  }
  async close() {
    this.proc.stdin.end();
    await new Promise(resolve => this.proc.on("close", resolve));
  }
}

async function waitUntil(predicate, message, timeoutMs = 2000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message);
}

try {
  const client = new AcpClient();
  await client.request("initialize", { protocolVersion: 1, clientCapabilities: {} });
  const streamSession = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const stream = client.request("session/prompt", {
    sessionId: streamSession.sessionId, prompt: [{ type: "text", text: "stream" }],
  });
  const streamed = () => client.notifications
    .filter(n => n.params.sessionId === streamSession.sessionId && n.params.update?.sessionUpdate === "agent_message_chunk")
    .map(n => n.params.update.content.text).join("");
  await waitUntil(() => streamed() === "first-middle", "text before the provider completes");
  releaseFirst();
  assert.equal((await stream).stopReason, "end_turn");
  assert.equal(streamed(), "first-middle-last");

  const queueSession = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const initialCalls = calls;
  const first = client.request("session/prompt", {
    sessionId: queueSession.sessionId,
    prompt: [{ type: "text", text: "queue-first" }],
  });
  await waitUntil(() => requests.includes("queue-first"), "first model request");
  const second = client.request("session/prompt", {
    sessionId: queueSession.sessionId,
    prompt: [{ type: "text", text: "queue-second" }],
  });
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.equal(calls, initialCalls + 1, "second prompt must wait behind the active turn");
  releaseFirst();
  const [firstResult, secondResult] = await Promise.all([first, second]);
  assert.equal(firstResult.stopReason, "end_turn");
  assert.equal(secondResult.stopReason, "end_turn");
  await waitUntil(() => calls === initialCalls + 2, "second model request");
  assert.deepEqual(requests.slice(-2), ["queue-first", "queue-second"]);

  for (const action of ["cancel", "close", "load"]) {
    const { sessionId } = await client.request("session/new", { cwd: dir, mcpServers: [] });
    const before = calls;
    const prompt = text => client.request("session/prompt", {
      sessionId, prompt: [{ type: "text", text }],
    });
    const active = prompt("cancel-first-" + action);
    await waitUntil(() => requests.includes("cancel-first-" + action), action + " active turn");
    const queued = prompt("cancel-second-" + action);
    await new Promise(resolve => setTimeout(resolve, 50));
    const transition = action === "cancel"
      ? client.notify("session/cancel", { sessionId })
      : client.request("session/" + action, action === "load"
          ? { sessionId, cwd: dir, mcpServers: [] } : { sessionId });
    const [first, second] = await Promise.all([active, queued, transition]);
    assert.equal(first.stopReason, "cancelled");
    assert.equal(second.stopReason, "cancelled");
    assert.equal(calls, before + 1);
    const notices = client.notifications
      .filter(n => n.params.sessionId === sessionId && n.params.update?.sessionUpdate === "agent_message_chunk")
      .map(n => n.params.update.content.text);
    if (action === "cancel") {
      assert.deepEqual(notices, ["Cleared queued prompts."], "cancel announces the cleared queue");
    } else {
      assert.deepEqual(notices, [], action + " does not announce the cleared queue");
    }
    releaseFirst();
    if (action === "close") {
      await assert.rejects(prompt("after-close"), /Unknown sessionId/);
    } else {
      assert.equal((await prompt("after-" + action)).stopReason, "end_turn");
    }
  }
  await client.close();
  console.log("acp-queue-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
