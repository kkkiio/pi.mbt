import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-cli-"));
const xdg = join(dir, "xdg");
mkdirSync(join(xdg, "agents"), { recursive: true });
writeFileSync(join(xdg, "agents", "AGENTS.md"), "Global guidance from XDG.");
const tool = {
  type: "function_call", id: "fc_acp", call_id: "call_acp",
  name: "bash", arguments: '{"command":"echo acp-offline"}', status: "completed",
};
const message = {
  type: "message", id: "msg_acp", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "acp-offline", annotations: [] }],
};
let calls = 0;

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.equal(body.stream, true);
      assert.ok(body.instructions.includes("<global_context>"));
      assert.ok(body.instructions.includes("Global guidance from XDG."));
      let events;
      if (++calls === 1) {
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...tool, arguments: "", status: "in_progress" } }],
          ["response.function_call_arguments.delta", { output_index: 0, delta: '{"command":' }],
          ["response.function_call_arguments.delta", { output_index: 0, delta: '"echo acp-offline"}' }],
          ["response.output_item.done", { output_index: 0, item: tool }],
          ["response.completed", { response: {
            status: "completed", output: [tool], error: null, incomplete_details: null,
            usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
          } }],
        ];
      } else {
        assert.equal(calls, 2);
        assert.ok(JSON.stringify(body.input.at(-1)).includes("acp-offline"));
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
          ["response.output_text.delta", { output_index: 0, delta: "acp-offline" }],
          ["response.output_item.done", { output_index: 0, item: message }],
          ["response.completed", { response: {
            status: "completed", output: [message], error: null, incomplete_details: null,
            usage: { input_tokens: 12, output_tokens: 2, total_tokens: 14 },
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
      process.env.MOON_BIN || "moon",
      ["run", "--target", "native", "cmd/pim", "--", "acp"],
      {
        env: {
          ...process.env,
          DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
          PIM_CONFIG_DIR: join(dir, "config"),
          PIM_SESSION_DIR: join(dir, "sessions"),
          XDG_CONFIG_HOME: xdg,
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

try {
  const client = new AcpClient();
  const init = await client.request("initialize", {
    protocolVersion: 1,
    clientCapabilities: {
      fs: { readTextFile: false, writeTextFile: false },
      terminal: false,
      session: { compaction: { compact: true } },
      subagents: { enabled: true },
    },
  });
  assert.equal(init.protocolVersion, 1);
  assert.equal(init.agentInfo.name, "pim");
  assert.equal(init.agentCapabilities.promptCapabilities.image, true);

  const empty = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  assert.ok(session.sessionId);
  const result = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "offline-acp" }],
  });
  assert.equal(result.stopReason, "end_turn");
  const updates = client.notifications
    .filter(n => n.method === "session/update")
    .map(n => n.params.update);
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call" && u.status === "pending"));
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call_update" && u.status === "in_progress"));
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("acp-offline")));
  assert.ok(updates.some(u =>
    u.sessionUpdate === "agent_message_chunk" && u.content?.text === "acp-offline"));
  await client.close();

  const path = join(dir, "sessions", session.sessionId + ".jsonl");
  const entries = readFileSync(path, "utf8").trim().split("\n").map(JSON.parse);
  const user = entries.find(entry => entry.message?.role === "user");
  const other = structuredClone(user);
  other.id = "other";
  other.message.content = [{ type: "text", text: "abandoned" }];
  entries.splice(entries.indexOf(user), 0, other);
  writeFileSync(path, entries.map(entry => JSON.stringify(entry)).join("\n") + "\n");

  const resumed = new AcpClient();
  await resumed.request("initialize", { protocolVersion: 1, clientCapabilities: {} });
  await resumed.request("session/load", { sessionId: empty.sessionId, cwd: dir, mcpServers: [] });
  await resumed.request("session/load", {
    sessionId: session.sessionId,
    cwd: dir,
    mcpServers: [],
  });
  const replayed = resumed.notifications
    .filter(n => n.method === "session/update")
    .map(n => n.params.update);
  assert.deepEqual(replayed.filter(u => u.sessionUpdate === "user_message_chunk")
    .map(u => u.content.text), ["offline-acp"]);
  assert.ok(replayed.some(u =>
    u.sessionUpdate === "agent_message_chunk" && u.content?.text === "acp-offline"));
  await resumed.close();
  assert.equal(calls, 2);
  console.log("acp-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
