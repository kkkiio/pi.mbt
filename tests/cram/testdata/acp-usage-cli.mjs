import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-usage-cli-"));
const tool = {
  type: "function_call", id: "fc_usage", call_id: "call_usage",
  name: "bash", arguments: '{"command":"echo usage-tool"}', status: "completed",
};
const toolUsage = {
  input_tokens: 100, output_tokens: 20, total_tokens: 120,
  input_tokens_details: { cached_tokens: 60, cache_write_tokens: 10 },
  output_tokens_details: { reasoning_tokens: 5 },
};
const replyUsage = {
  input_tokens: 130, output_tokens: 10, total_tokens: 140,
  input_tokens_details: { cached_tokens: 100 },
  output_tokens_details: { reasoning_tokens: 0 },
};
function textItem(id, text) {
  return {
    type: "message", id: "msg_" + id, role: "assistant", status: "completed",
    content: [{ type: "output_text", text, annotations: [] }],
  };
}
function completedEvents(item, text, usage) {
  const events = [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...item, content: [], status: "in_progress" } }],
    ...Array.from(text, delta => ["response.output_text.delta", { output_index: 0, delta }]),
    ["response.output_item.done", { output_index: 0, item }],
  ];
  const response = {
    status: "completed", output: [item], error: null, incomplete_details: null,
  };
  if (usage) response.usage = usage;
  events.push(["response.completed", { response }]);
  return events;
}
function toolEvents(item, usage) {
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...item, arguments: "", status: "in_progress" } }],
    ["response.function_call_arguments.delta", { output_index: 0, delta: item.arguments }],
    ["response.output_item.done", { output_index: 0, item }],
    ["response.completed", { response: {
      status: "completed", output: [item], error: null, incomplete_details: null, usage,
    } }],
  ];
}

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      const hasToolOutput = body.input.some(item => item?.type === "function_call_output");
      const promptText = JSON.stringify(
        body.input.find(item => item.role === "user")?.content ?? "",
      );
      let events;
      if (hasToolOutput) {
        assert.ok(JSON.stringify(body.input.at(-1)).includes("usage-tool"));
        events = completedEvents(textItem("usage", "usage-done"), "usage-done", replyUsage);
      } else if (promptText.includes("no-usage")) {
        events = completedEvents(textItem("no-usage", "no-usage-done"), "no-usage-done", null);
      } else if (promptText.includes("single")) {
        events = completedEvents(textItem("single", "single-done"), "single-done", toolUsage);
      } else {
        events = toolEvents(tool, toolUsage);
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
  constructor(extraEnv = {}) {
    this.nextId = 1;
    this.pending = new Map();
    this.notifications = [];
    this.buffer = "";
    this.stderr = "";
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
          ...extraEnv,
        },
        stdio: ["pipe", "pipe", "pipe"],
      },
    );
    this.proc.stderr.on("data", chunk => { this.stderr += chunk; });
    this.proc.on("close", code => {
      for (const { reject } of this.pending.values()) {
        reject(new Error("pim exited " + code + ": " + this.stderr));
      }
    });
    this.proc.stdout.setEncoding("utf8");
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
    if (this.proc.exitCode !== null) return;
    this.proc.stdin.end();
    await new Promise(resolve => {
      if (this.proc.exitCode !== null) resolve();
      else this.proc.once("close", resolve);
    });
  }
}

async function waitUntil(predicate, message, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message);
}

const firstCall = {
  totalTokens: 120,
  inputTokens: 100,
  cachedReadTokens: 60,
  cachedWriteTokens: 10,
  outputTokens: 20,
  thoughtTokens: 5,
};
const secondCall = {
  totalTokens: 140,
  inputTokens: 130,
  cachedReadTokens: 100,
  cachedWriteTokens: 0,
  outputTokens: 10,
  thoughtTokens: 0,
};

try {
  // ACP v2: per-call token_usage and usage_update without opt-in.
  const v2 = new AcpClient();
  const v2Init = await v2.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  assert.equal(v2Init.protocolVersion, 2);
  const v2Session = await v2.request("session/new", { cwd: dir, mcpServers: [] });
  await v2.request("session/prompt", {
    sessionId: v2Session.sessionId,
    prompt: [{ type: "text", text: "usage tool" }],
  });
  await waitUntil(
    () => v2.updates(v2Session.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "v2 idle",
  );
  const v2Updates = v2.updates(v2Session.sessionId);
  const v2Tokens = v2Updates.filter(u => u.sessionUpdate === "token_usage");
  assert.deepEqual(v2Tokens, [
    { sessionUpdate: "token_usage", usage: firstCall, model: "deepseek-v4-flash" },
    { sessionUpdate: "token_usage", usage: secondCall, model: "deepseek-v4-flash" },
  ]);
  const v2Windows = v2Updates.filter(u => u.sessionUpdate === "usage_update");
  assert.deepEqual(v2Windows, [
    { sessionUpdate: "usage_update", used: 120, size: 1000000 },
    { sessionUpdate: "usage_update", used: 140, size: 1000000 },
  ]);
  const v2Idle = v2Updates.at(-1);
  assert.equal(v2Idle.sessionUpdate, "state_update");
  assert.equal(v2Idle.state, "idle");
  assert.ok(v2Updates.findIndex(u => u.sessionUpdate === "token_usage") < v2Updates.length - 1);
  await v2.close();

  // History replay must not repeat model calls.
  const resumed = new AcpClient();
  await resumed.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  await resumed.request("session/resume", {
    sessionId: v2Session.sessionId,
    cwd: dir,
    replayFrom: { type: "start" },
  });
  const replayed = resumed.updates(v2Session.sessionId);
  assert.ok(replayed.some(u => u.sessionUpdate === "replay_complete"));
  assert.ok(replayed.some(u => u.sessionUpdate === "agent_message_chunk"));
  assert.ok(!replayed.some(u => u.sessionUpdate === "token_usage"));
  assert.ok(!replayed.some(u => u.sessionUpdate === "usage_update"));
  await resumed.close();

  // ACP v1 without opt-in: deprecated prompt total, no token_usage updates.
  const v1 = new AcpClient();
  await v1.request("initialize", {
    protocolVersion: 1,
    clientCapabilities: {},
    clientInfo: { name: "zed", version: "1.0" },
  });
  const v1Session = await v1.request("session/new", { cwd: dir, mcpServers: [] });
  const v1Result = await v1.request("session/prompt", {
    sessionId: v1Session.sessionId,
    prompt: [{ type: "text", text: "usage tool v1" }],
  });
  assert.equal(v1Result.stopReason, "end_turn");
  assert.deepEqual(v1Result.usage, {
    totalTokens: 260,
    inputTokens: 60,
    cachedReadTokens: 160,
    cachedWriteTokens: 10,
    outputTokens: 30,
    thoughtTokens: 5,
  });
  const v1Updates = v1.updates(v1Session.sessionId);
  assert.ok(!v1Updates.some(u => u.sessionUpdate === "token_usage"));
  assert.deepEqual(
    v1Updates.filter(u => u.sessionUpdate === "usage_update"),
    [
      { sessionUpdate: "usage_update", used: 120, size: 1000000 },
      { sessionUpdate: "usage_update", used: 140, size: 1000000 },
    ],
  );
  await v1.close();

  // ACP v1 with clientCapabilities.session.tokenUsage: per-call updates, no
  // deprecated prompt usage field.
  const v1Opt = new AcpClient();
  await v1Opt.request("initialize", {
    protocolVersion: 1,
    clientCapabilities: { session: { tokenUsage: {} } },
    clientInfo: { name: "zed", version: "1.0" },
  });
  const v1OptSession = await v1Opt.request("session/new", { cwd: dir, mcpServers: [] });
  const v1OptResult = await v1Opt.request("session/prompt", {
    sessionId: v1OptSession.sessionId,
    prompt: [{ type: "text", text: "usage tool v1 opt-in" }],
  });
  assert.equal(v1OptResult.stopReason, "end_turn");
  assert.ok(!("usage" in v1OptResult));
  const v1OptTokens = v1Opt.updates(v1OptSession.sessionId)
    .filter(u => u.sessionUpdate === "token_usage");
  assert.deepEqual(v1OptTokens, [
    { sessionUpdate: "token_usage", usage: firstCall, model: "deepseek-v4-flash" },
    { sessionUpdate: "token_usage", usage: secondCall, model: "deepseek-v4-flash" },
  ]);
  await v1Opt.close();

  // ACP v1 without measured usage reports usage: null.
  const v1NoUsage = new AcpClient();
  await v1NoUsage.request("initialize", {
    protocolVersion: 1,
    clientCapabilities: {},
    clientInfo: { name: "zed", version: "1.0" },
  });
  const v1NoUsageSession = await v1NoUsage.request("session/new", { cwd: dir, mcpServers: [] });
  const v1NoUsageResult = await v1NoUsage.request("session/prompt", {
    sessionId: v1NoUsageSession.sessionId,
    prompt: [{ type: "text", text: "usage no-usage" }],
  });
  assert.equal(v1NoUsageResult.stopReason, "end_turn");
  assert.ok("usage" in v1NoUsageResult);
  assert.equal(v1NoUsageResult.usage, null);
  const v1NoUsageUpdates = v1NoUsage.updates(v1NoUsageSession.sessionId);
  assert.ok(!v1NoUsageUpdates.some(u => u.sessionUpdate === "token_usage"));
  assert.ok(!v1NoUsageUpdates.some(u => u.sessionUpdate === "usage_update"));
  await v1NoUsage.close();

  // Unknown model: token_usage still arrives, usage_update waits for a window.
  const unknown = new AcpClient({ PIM_MODEL: "custom-unknown-model", PIM_TOOLS: "bash" });
  await unknown.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  const unknownSession = await unknown.request("session/new", { cwd: dir, mcpServers: [] });
  await unknown.request("session/prompt", {
    sessionId: unknownSession.sessionId,
    prompt: [{ type: "text", text: "usage single" }],
  });
  await waitUntil(
    () => unknown.updates(unknownSession.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "unknown model idle",
  );
  const unknownUpdates = unknown.updates(unknownSession.sessionId);
  assert.deepEqual(
    unknownUpdates.filter(u => u.sessionUpdate === "token_usage"),
    [{ sessionUpdate: "token_usage", usage: firstCall, model: "custom-unknown-model" }],
  );
  assert.ok(!unknownUpdates.some(u => u.sessionUpdate === "usage_update"));
  await unknown.close();

  console.log("acp-usage-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
