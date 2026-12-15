import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-mcp-acp-"));
const configDir = join(dir, "config");
const scriptPath = join(dir, "mock-mcp.cjs");
const pidPath = join(dir, "pid");
mkdirSync(configDir, { recursive: true });
writeFileSync(scriptPath, `
const readline = require("node:readline");
const fs = require("node:fs");
fs.writeFileSync(${JSON.stringify(pidPath)}, String(process.pid));
const rl = readline.createInterface({ input: process.stdin });
function send(value) { process.stdout.write(JSON.stringify(value) + "\\n"); }
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === "server/discover") {
    send({ jsonrpc: "2.0", id: msg.id, result: { supportedVersions: ["2026-07-28"], capabilities: { tools: {} } } });
  } else if (msg.method === "tools/list") {
    send({ jsonrpc: "2.0", id: msg.id, result: { tools: [{ name: "echo", description: "Echo", inputSchema: { type: "object", properties: { text: { type: "string" } } } }] } });
  } else if (msg.method === "tools/call") {
    const text = String((msg.params.arguments || {}).text);
    send({ jsonrpc: "2.0", id: msg.id, result: { content: [{ type: "text", text }], structuredContent: { echoed: text }, isError: false } });
  }
});
`);
writeFileSync(join(configDir, "mcp.json"), JSON.stringify({
  mcpServers: { mock: { command: "node", args: [scriptPath], timeout: 5 } },
}));

const toolCall = {
  type: "function_call", id: "fc_acp_mcp", call_id: "call_acp_mcp",
  name: "codemode",
  arguments: JSON.stringify({
    code: 'const r = await tools.mcp__mock__echo({ text: "acp-mcp" }); text(r.content[0].text);',
  }),
  status: "completed",
};
const message = {
  type: "message", id: "msg_acp_mcp", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "acp-mcp-done", annotations: [] }],
};
let calls = 0;
const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.ok(body.instructions.includes("### `mcp__mock__echo`"));
      let events = [["response.created", { response: { status: "in_progress" } }]];
      let output;
      if (++calls === 1) {
        events.push(
          ["response.output_item.added", { output_index: 0, item: { ...toolCall, arguments: "", status: "in_progress" } }],
          ["response.function_call_arguments.delta", { output_index: 0, delta: toolCall.arguments }],
          ["response.output_item.done", { output_index: 0, item: toolCall }],
        );
        output = toolCall;
      } else {
        assert.equal(calls, 2);
        assert.ok(JSON.stringify(body.input.at(-1)).includes("acp-mcp"));
        events.push(
          ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
          ["response.output_text.delta", { output_index: 0, delta: "acp-mcp-done" }],
          ["response.output_item.done", { output_index: 0, item: message }],
        );
        output = message;
      }
      events.push(["response.completed", { response: {
        status: "completed", output: [output], error: null, incomplete_details: null,
        usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
      } }]);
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
          PIM_CONFIG_DIR: configDir,
          PIM_SESSION_DIR: join(dir, "sessions"),
          PIM_TOOLS: "bash,codemode",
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
  async close() {
    this.proc.stdin.end();
    await new Promise(resolve => this.proc.on("close", resolve));
  }
}

try {
  const client = new AcpClient();
  await client.request("initialize", { protocolVersion: 1, clientCapabilities: {} });
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const result = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "offline-acp-mcp" }],
  });
  assert.equal(result.stopReason, "end_turn");
  const updates = client.notifications.filter(n => n.method === "session/update").map(n => n.params.update);
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("acp-mcp")));
  await client.close();
  assert.ok(existsSync(pidPath));
  const pid = Number(readFileSync(pidPath, "utf8"));
  let alive = true;
  try { process.kill(pid, 0); } catch { alive = false; }
  assert.equal(alive, false, "MCP stdio child must stop when pim acp exits");
  console.log("mcp-acp-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
