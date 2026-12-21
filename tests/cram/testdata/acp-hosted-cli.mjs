import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-hosted-"));
const search = {
  type: "web_search_call", id: "ws_acp", status: "completed", kind: "deep_search",
  action: {
    type: "search", queries: ["hosted"],
    sources: [{ type: "url", url: "https://example.com", title: "Example" }],
  },
};
const late = {
  type: "web_search_call", id: "ws_acp_late", status: "completed", kind: "deep_search",
  action: { type: "open_page", url: "https://example.com/page" },
};
const orphan = {
  type: "web_search_call", id: "ws_acp_orphan", status: "completed", kind: "deep_search",
  action: { type: "search", queries: ["orphan"], sources: [] },
};
const message = {
  type: "message", id: "msg_acp_hosted", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "hosted-acp-answer", annotations: [] }],
};

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.equal(body.tools.filter(tool => tool.type === "deepseek_web_search").length, 1);
      res.writeHead(200, { "Content-Type": "text/event-stream" });
      res.end(sseResponse([
        ["response.created", { response: { status: "in_progress" } }],
        ["response.output_item.added", {
          output_index: 0,
          item: { ...search, status: "in_progress", action: { type: "search", queries: ["hosted"] } },
        }],
        ["response.web_search_call.in_progress", { output_index: 0 }],
        ["response.web_search_call.searching", { output_index: 0 }],
        ["response.web_search_call.completed", { output_index: 0 }],
        ["response.output_item.done", { output_index: 0, item: search }],
        ["response.output_item.added", {
          output_index: 1,
          item: { ...orphan, status: "in_progress", action: { type: "search", queries: ["orphan"] } },
        }],
        ["response.web_search_call.in_progress", { output_index: 1 }],
        ["response.output_item.added", {
          output_index: 2,
          item: { ...message, content: [], status: "in_progress" },
        }],
        ...Array.from(message.content[0].text, delta =>
          ["response.output_text.delta", { output_index: 2, delta }]),
        ["response.output_item.done", { output_index: 2, item: message }],
        ["response.completed", { response: {
          status: "completed",
          output: [search, late, orphan, message],
          error: null, incomplete_details: null,
          usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
        } }],
      ]));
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
    const promise = new Promise((resolve, reject) =>
      this.pending.set(id, { resolve, reject }));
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

async function waitUntil(predicate, message, timeoutMs = 5000) {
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
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  assert.equal(init.protocolVersion, 2);
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "search hosted" }],
  });
  await waitUntil(
    () => client.updates(session.sessionId).some(u =>
      u.sessionUpdate === "state_update" && u.state === "idle"),
    "idle state update",
  );
  const updates = client.updates(session.sessionId);
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call_update" && u.status === "in_progress"));
  const completedIds = updates
    .filter(u => u.sessionUpdate === "tool_call_update" && u.status === "completed")
    .map(u => u.toolCallId);
  for (const id of ["ws_acp", "ws_acp_late", "ws_acp_orphan"]) {
    assert.ok(completedIds.includes(id), `hosted call ${id} must complete live`);
  }
  assert.ok(updates
    .filter(u => u.sessionUpdate === "tool_call_update" && u.status === "completed")
    .every(u => u.rawOutput?.type === "web_search_call"));
  assert.ok(!updates.some(u => u.sessionUpdate === "tool_call_update" && u.status === "failed"),
    "no hosted call may end failed when the final message carries results");
  const chunks = updates.filter(u => u.sessionUpdate === "agent_message_chunk");
  assert.equal(chunks.map(u => u.content.text).join(""), "hosted-acp-answer");
  await client.close();

  const resumed = new AcpClient();
  await resumed.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  await resumed.request("session/resume", {
    sessionId: session.sessionId,
    cwd: dir,
    replayFrom: { type: "start" },
  });
  const replayed = resumed.updates(session.sessionId);
  const replayedCompleted = replayed
    .filter(u => u.sessionUpdate === "tool_call_update" && u.status === "completed")
    .map(u => u.toolCallId);
  for (const id of ["ws_acp", "ws_acp_late", "ws_acp_orphan"]) {
    assert.ok(replayedCompleted.includes(id), `replayed hosted call ${id} must be completed`);
  }
  assert.ok(!replayed.some(u => u.sessionUpdate === "tool_call_update" && u.status === "failed"),
    "replayed hosted call must not be marked failed by the open-tool cleanup");
  await resumed.close();
  console.log("acp-hosted-replay-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
