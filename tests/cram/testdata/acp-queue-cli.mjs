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
  notify(method, params) {
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method, params }) + "\n");
  }
  updates(sessionId) {
    return this.notifications
      .filter(n => n.method === "session/update" && (!sessionId || n.params.sessionId === sessionId))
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
  await client.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", version: "1.0" },
    capabilities: {},
  });
  const streamSession = await client.request("session/new", { cwd: dir });
  const streamAccepted = await client.request("session/prompt", {
    sessionId: streamSession.sessionId, prompt: [{ type: "text", text: "stream" }],
  });
  assert.ok(streamAccepted.messageId);
  const streamed = () => client.updates(streamSession.sessionId)
    .filter(u => u.sessionUpdate === "agent_message_chunk")
    .map(u => u.content.text).join("");
  await waitUntil(() => streamed() === "first-middle", "text before the provider completes");
  releaseFirst();
  await waitUntil(
    () => client.updates(streamSession.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "stream idle",
  );
  assert.equal(streamed(), "first-middle-last");
  const streamIdle = client.updates(streamSession.sessionId)
    .find(u => u.sessionUpdate === "state_update" && u.state === "idle");
  assert.equal(streamIdle.stopReason, "end_turn");

  const queueSession = await client.request("session/new", { cwd: dir });
  const initialCalls = calls;
  await client.request("session/prompt", {
    sessionId: queueSession.sessionId,
    prompt: [{ type: "text", text: "queue-first" }],
  });
  await waitUntil(() => requests.includes("queue-first"), "first model request");
  const secondAccepted = await client.request("session/prompt", {
    sessionId: queueSession.sessionId,
    prompt: [{ type: "text", text: "queue-second" }],
  });
  assert.ok(secondAccepted.messageId);
  await new Promise(resolve => setTimeout(resolve, 50));
  assert.equal(calls, initialCalls + 1, "second prompt must wait behind the active turn");
  releaseFirst();
  await waitUntil(() => calls === initialCalls + 2, "second model request");
  await waitUntil(
    () => client.updates(queueSession.sessionId).filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length === 2,
    "two idle turns",
  );
  assert.deepEqual(requests.slice(-2), ["queue-first", "queue-second"]);

  for (const action of ["cancel", "close", "resume"]) {
    const { sessionId } = await client.request("session/new", { cwd: dir });
    const before = calls;
    const prompt = text => client.request("session/prompt", {
      sessionId, prompt: [{ type: "text", text }],
    });
    const active = await prompt("cancel-first-" + action);
    assert.ok(active.messageId);
    await waitUntil(() => requests.includes("cancel-first-" + action), action + " active turn");
    const queued = await prompt("cancel-second-" + action);
    assert.ok(queued.messageId);
    await new Promise(resolve => setTimeout(resolve, 50));
    if (action === "cancel") {
      client.notify("session/cancel", { sessionId });
    } else if (action === "close") {
      await client.request("session/close", { sessionId });
    } else {
      await client.request("session/resume", { sessionId, cwd: dir });
    }
    await waitUntil(
      () => client.updates(sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
      action + " idle after cancel",
    );
    const idle = client.updates(sessionId)
      .find(u => u.sessionUpdate === "state_update" && u.state === "idle");
    assert.equal(idle.stopReason, "cancelled");
    assert.equal(calls, before + 1);
    const notices = client.updates(sessionId)
      .filter(u => u.sessionUpdate === "agent_message_chunk")
      .map(u => u.content.text);
    assert.deepEqual(notices, [], action + " must not announce cleared prompts");
    releaseFirst();
    await new Promise(resolve => setTimeout(resolve, 50));
    if (action === "close") {
      await assert.rejects(prompt("after-close"), /unknown sessionId/);
    } else {
      await prompt("after-" + action);
      await waitUntil(
        () => client.updates(sessionId).filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 2,
        action + " follow-up idle",
      );
      const followIdle = client.updates(sessionId)
        .filter(u => u.sessionUpdate === "state_update" && u.state === "idle")
        .at(-1);
      assert.equal(followIdle.stopReason, "end_turn");
    }
  }
  await client.close();
  console.log("acp-queue-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
