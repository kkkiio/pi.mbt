import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pimBin, sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-v1-cli-"));
const tool = {
  type: "function_call", id: "fc_v1", call_id: "call_v1",
  name: "bash", arguments: '{"command":"echo v1-offline"}', status: "completed",
};
const message = {
  type: "message", id: "msg_v1", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "v1-reply", annotations: [] }],
};
let calls = 0;

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      const call = calls++;
      let events;
      if (call === 0) {
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...tool, arguments: "", status: "in_progress" } }],
          ["response.function_call_arguments.delta", { output_index: 0, delta: tool.arguments }],
          ["response.output_item.done", { output_index: 0, item: tool }],
          ["response.completed", { response: {
            status: "completed", output: [tool], error: null, incomplete_details: null,
            usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
          } }],
        ];
      } else {
        assert.ok(JSON.stringify(body.input.at(-1)).includes("v1-offline"));
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
          ["response.output_text.delta", { output_index: 0, delta: "v1-reply" }],
          ["response.output_item.done", { output_index: 0, item: message }],
          ["response.completed", { response: {
            status: "completed", output: [message], error: null, incomplete_details: null,
            usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
          } }],
        ];
      }
      res.writeHead(200, { "Content-Type": "text/event-stream" });
      res.end(sseResponse(events));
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
      pimBin,
      ["acp"],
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

async function withTimeout(promise, label) {
  let timer;
  try {
    return await Promise.race([
      promise,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`timed out waiting for ${label}`)), 5000);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

try {
  const client = new AcpClient();
  const init = await client.request("initialize", {
    protocolVersion: 1,
    clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false },
    clientInfo: { name: "zed", version: "1.0" },
  });
  assert.equal(init.protocolVersion, 1);
  assert.equal(init.agentInfo.name, "pim");
  assert.equal(init.agentCapabilities.promptCapabilities.image, true);
  assert.equal(init.agentCapabilities.loadSession, true);
  assert.ok(init.agentCapabilities.sessionCapabilities?.list);
  assert.ok(init.agentCapabilities.sessionCapabilities?.close);
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  assert.ok(session.sessionId);
  const result = await client.request("session/prompt", {
    sessionId: session.sessionId,
    idempotencyKey: "v1-retry-key",
    prompt: [{ type: "text", text: "hello v1 tool" }],
  });
  assert.equal(result.stopReason, "end_turn");
  const updates = client.updates(session.sessionId);
  assert.ok(updates.some(u => u.sessionUpdate === "user_message_chunk" && u.content.text === "hello v1 tool"));
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call" && u.toolCallId && u.status === "pending"));
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("v1-offline")));
  assert.ok(updates.some(u => u.sessionUpdate === "agent_message_chunk" && u.content.text === "v1-reply"));
  assert.ok(!updates.some(u => u.sessionUpdate === "state_update"));
  assert.ok(!updates.some(u => u.sessionUpdate === "user_message"));
  await client.close();

  const resumed = new AcpClient();
  await resumed.request("initialize", { protocolVersion: 1, clientCapabilities: {} });
  const loaded = await resumed.request("session/load", {
    sessionId: session.sessionId,
    cwd: dir,
    mcpServers: [],
  });
  assert.deepEqual(loaded, {});
  const replayed = resumed.updates(session.sessionId);
  assert.ok(replayed.some(u => u.sessionUpdate === "user_message_chunk" && u.content.text === "hello v1 tool"));
  assert.ok(replayed.some(u => u.sessionUpdate === "agent_message_chunk" && u.content?.text === "v1-reply"));
  assert.ok(!replayed.some(u => u.sessionUpdate === "replay_complete"));
  const retry = await withTimeout(resumed.request("session/prompt", {
    sessionId: session.sessionId,
    idempotencyKey: "v1-retry-key",
    prompt: [{ type: "text", text: "hello v1 tool" }],
  }), "deduplicated v1 prompt");
  assert.equal(retry.stopReason, "end_turn");
  assert.equal(calls, 2);
  const list = await resumed.request("session/list", { cwd: dir });
  assert.ok(list.sessions.some(s => s.sessionId === session.sessionId));
  await resumed.close();
  assert.equal(calls, 2);
  console.log("acp-v1-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
