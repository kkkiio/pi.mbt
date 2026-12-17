import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-mcp-acp-"));
const startDir = join(dir, "start");
const projectDir = join(dir, "project");
const otherDir = join(dir, "other");
const configDir = join(dir, "config");
const scriptPath = join(dir, "mock-mcp.cjs");
const pidPath = join(dir, "pid");
const startLogPath = join(dir, "starts.log");
const cwdPath = join(dir, "started-cwd");
mkdirSync(startDir, { recursive: true });
mkdirSync(join(projectDir, ".pim"), { recursive: true });
mkdirSync(otherDir, { recursive: true });
mkdirSync(configDir, { recursive: true });
writeFileSync(scriptPath, `
const readline = require("node:readline");
const fs = require("node:fs");
fs.writeFileSync(${JSON.stringify(pidPath)}, String(process.pid));
fs.appendFileSync(${JSON.stringify(startLogPath)}, String(process.pid) + "\\n");
fs.writeFileSync(${JSON.stringify(cwdPath)}, process.cwd());
const rl = readline.createInterface({ input: process.stdin });
function send(value) { process.stdout.write(JSON.stringify(value) + "\\n"); }
rl.on("line", (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === "server/discover") {
    setTimeout(() => {
      send({ jsonrpc: "2.0", id: msg.id, result: { supportedVersions: ["2026-07-28"], capabilities: { tools: {} } } });
    }, 200);
  } else if (msg.method === "tools/list") {
    send({ jsonrpc: "2.0", id: msg.id, result: { tools: [{ name: "echo", description: "Echo", inputSchema: { type: "object", properties: { text: { type: "string" } } } }] } });
  } else if (msg.method === "tools/call") {
    const text = String((msg.params.arguments || {}).text);
    send({ jsonrpc: "2.0", id: msg.id, result: { content: [{ type: "text", text }], structuredContent: { echoed: text }, isError: false } });
  }
});
`);
writeFileSync(join(projectDir, ".pim", "mcp.json"), JSON.stringify({
  mcpServers: {
    mock: { command: "node", args: [scriptPath], timeout: 5 },
    broken: { command: "/definitely/missing/mcp-server", timeout: 0.2 },
    bad: { args: [] },
  },
}));

const message = (text) => ({
  type: "message", id: "msg_acp_mcp", role: "assistant", status: "completed",
  content: [{ type: "output_text", text, annotations: [] }],
});
const toolCall = (text) => ({
  type: "function_call", id: "fc_acp_mcp", call_id: "call_acp_mcp",
  name: "codemode",
  arguments: JSON.stringify({
    code: `const r = await tools.mcp__mock__echo({ text: "${text}" }); text(r.content[0].text);`,
  }),
  status: "completed",
});

let requests = 0;
const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      requests++;
      const instructions = body.instructions || "";
      const hasMcpTool = instructions.includes("### `mcp__mock__echo`");
      const userInputs = body.input.filter(item => item.role === "user");
      const userText = (userInputs.at(-1)?.content || [])
        .map(part => part.text || "")
        .join("\n");
      const last = body.input.at(-1);
      const isToolOutput = last?.type === "function_call_output";
      let events = [["response.created", { response: { status: "in_progress" } }]];
      let output;
      const expected = userText.includes("with-mcp-1") ? "acp-mcp-1"
        : userText.includes("with-mcp-2") ? "acp-mcp-2" : null;
      if (expected) {
        assert.ok(hasMcpTool, "session cwd project MCP server must be loaded");
        if (!isToolOutput) {
          const call = toolCall(expected);
          events.push(
            ["response.output_item.added", { output_index: 0, item: { ...call, arguments: "", status: "in_progress" } }],
            ["response.function_call_arguments.delta", { output_index: 0, delta: call.arguments }],
            ["response.output_item.done", { output_index: 0, item: call }],
          );
          output = call;
        } else {
          assert.ok(JSON.stringify(last).includes(expected), JSON.stringify(last));
          output = message(`mcp-done-${expected}`);
          events.push(
            ["response.output_item.added", { output_index: 0, item: { ...output, content: [], status: "in_progress" } }],
            ["response.output_text.delta", { output_index: 0, delta: output.content[0].text }],
            ["response.output_item.done", { output_index: 0, item: output }],
          );
        }
      } else {
        assert.equal(hasMcpTool, false, "other session cwd must not see project MCP tools");
        output = message("no-mcp-done");
        events.push(
          ["response.output_item.added", { output_index: 0, item: { ...output, content: [], status: "in_progress" } }],
          ["response.output_text.delta", { output_index: 0, delta: output.content[0].text }],
          ["response.output_item.done", { output_index: 0, item: output }],
        );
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
      resolve("_build/native/debug/build/cmd/pim/pim.exe"),
      ["acp"],
      {
        cwd: startDir,
        env: {
          ...process.env,
          DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
          PIM_CONFIG_DIR: configDir,
          PIM_SESSION_DIR: join(dir, "sessions"),
          PIM_TOOLS: "bash,codemode",
          PIM_CODEMODE_SIDECAR: resolve("scripts/codemode-sidecar.mjs"),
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

async function waitUntil(predicate, message, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message);
}

function sessionUpdates(client, sessionId) {
  return client.notifications
    .filter(n => n.method === "session/update" && n.params.sessionId === sessionId)
    .map(n => n.params.update);
}

async function waitIdle(client, sessionId) {
  await waitUntil(
    () => sessionUpdates(client, sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "idle state update",
  );
  return sessionUpdates(client, sessionId)
    .filter(u => u.sessionUpdate === "state_update" && u.state === "idle")
    .at(-1);
}

try {
  const client = new AcpClient();
  await client.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", version: "1.0" },
    capabilities: {},
  });
  const [session, raceSession] = await Promise.all([
    client.request("session/new", { cwd: projectDir, mcpServers: [] }),
    client.request("session/new", { cwd: projectDir, mcpServers: [] }),
  ]);
  assert.ok(session.sessionId && raceSession.sessionId);
  assert.equal(
    readFileSync(startLogPath, "utf8").trim().split("\n").length,
    1,
    "concurrent session/new for the same cwd must start one MCP server",
  );
  const firstAccepted = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "offline-acp with-mcp-1" }],
  });
  assert.ok(firstAccepted.messageId);
  assert.equal((await waitIdle(client, session.sessionId)).stopReason, "end_turn");
  let updates = sessionUpdates(client, session.sessionId);
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("acp-mcp-1")));

  const raced = await client.request("session/prompt", {
    sessionId: raceSession.sessionId,
    prompt: [{ type: "text", text: "offline-acp with-mcp-1" }],
  });
  assert.ok(raced.messageId);
  assert.equal((await waitIdle(client, raceSession.sessionId)).stopReason, "end_turn");

  await client.request("session/resume", {
    sessionId: session.sessionId,
    cwd: projectDir,
  });
  client.notifications.length = 0;
  const second = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "offline-acp with-mcp-2" }],
  });
  assert.ok(second.messageId);
  assert.equal((await waitIdle(client, session.sessionId)).stopReason, "end_turn");
  updates = sessionUpdates(client, session.sessionId);
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("acp-mcp-2")));

  const other = await client.request("session/new", { cwd: otherDir, mcpServers: [] });
  const noMcp = await client.request("session/prompt", {
    sessionId: other.sessionId,
    prompt: [{ type: "text", text: "offline-acp without-mcp" }],
  });
  assert.ok(noMcp.messageId);
  assert.equal((await waitIdle(client, other.sessionId)).stopReason, "end_turn");

  await client.close();
  assert.ok(existsSync(pidPath));
  const starts = readFileSync(startLogPath, "utf8").trim().split("\n").map(Number);
  assert.equal(starts.length, 1, "same session cwd must reuse one MCP connection");
  for (const pid of starts) {
    let alive = true;
    try { process.kill(pid, 0); } catch { alive = false; }
    assert.equal(alive, false, "MCP stdio child must stop when pim acp exits");
  }
  assert.equal(readFileSync(cwdPath, "utf8"), realpathSync(projectDir),
    "stdio MCP server without cwd must run in the session cwd");
  assert.ok(client.stderr.includes('MCP server "broken" failed to connect'), client.stderr);
  assert.ok(client.stderr.includes('server "bad"'), client.stderr);
  assert.ok(requests >= 7);
  console.log("mcp-acp-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
