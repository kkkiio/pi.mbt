import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-plan-cli-"));
const planTitle = "Refactor Auth";
const planContent = "# Auth Refactor Plan\n\n1. Survey current auth flows\n2. Rewrite the token refresh path\n";
const planTool = {
  type: "function_call", id: "fc_plan", call_id: "call_plan",
  name: "plan",
  arguments: JSON.stringify({ title: planTitle, content: planContent }),
  status: "completed",
};
const replyMessage = {
  type: "message", id: "msg_plan", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "plan-recorded", annotations: [] }],
};

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.ok(body.instructions.includes("complete plan in Markdown"));
      const followUp = JSON.stringify(body.input).includes("function_call_output");
      let events;
      if (followUp) {
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...replyMessage, content: [], status: "in_progress" } }],
          ...Array.from("plan-recorded", delta => ["response.output_text.delta", { output_index: 0, delta }]),
          ["response.output_item.done", { output_index: 0, item: replyMessage }],
          ["response.completed", { response: {
            status: "completed", output: [replyMessage], error: null, incomplete_details: null,
            usage: { input_tokens: 20, output_tokens: 4, total_tokens: 24 },
          } }],
        ];
      } else {
        events = [
          ["response.created", { response: { status: "in_progress" } }],
          ["response.output_item.added", { output_index: 0, item: { ...planTool, arguments: "", status: "in_progress" } }],
          ["response.function_call_arguments.delta", { output_index: 0, delta: planTool.arguments }],
          ["response.output_item.done", { output_index: 0, item: planTool }],
          ["response.completed", { response: {
            status: "completed", output: [planTool], error: null, incomplete_details: null,
            usage: { input_tokens: 10, output_tokens: 6, total_tokens: 16 },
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
  constructor(initializeParams) {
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
      for (const { reject } of this.pending.values()) reject(new Error("pim exited " + code + ": " + this.stderr));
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
    this.initializeParams = initializeParams;
  }
  request(method, params) {
    const id = this.nextId++;
    const promise = new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    return promise;
  }
  async initialize() {
    return this.request("initialize", this.initializeParams);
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
  const client = new AcpClient({
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  const init = await client.initialize();
  assert.equal(init.protocolVersion, 2);
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const accepted = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text: "Research and plan the auth refactor" }],
  });
  assert.ok(accepted.messageId);
  await waitUntil(
    () => client.updates(session.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "idle state update",
  );
  const updates = client.updates(session.sessionId);
  const planPath = join(dir, "sessions", "plans", session.sessionId, "refactor-auth-plan.md");
  const planUpdates = updates.filter(u => u.sessionUpdate === "plan_update");
  assert.equal(planUpdates.length, 1);
  assert.equal(planUpdates[0].plan.type, "markdown");
  assert.equal(planUpdates[0].plan.planId, "plan");
  assert.equal(planUpdates[0].plan.content, planContent);
  assert.equal(planUpdates[0].plan.path, planPath);
  assert.ok(existsSync(planPath));
  assert.equal(readFileSync(planPath, "utf8"), planContent);
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.rawInput && JSON.stringify(u.rawInput).includes("Refactor Auth")));
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" && u.rawInput &&
    u.rawInput.title === planTitle && u.rawInput.content === planContent));
  await client.close();

  const resumed = new AcpClient({
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
  await resumed.initialize();
  await resumed.request("session/resume", {
    sessionId: session.sessionId,
    cwd: dir,
    replayFrom: { type: "start" },
  });
  const replayed = resumed.updates(session.sessionId);
  assert.ok(replayed.some(u => u.sessionUpdate === "replay_complete"));
  const replayPlans = replayed.filter(u => u.sessionUpdate === "plan_update");
  assert.equal(replayPlans.length, 1);
  assert.equal(replayPlans[0].plan.content, planContent);
  assert.equal(replayPlans[0].plan.path, planPath);
  await resumed.close();

  const v1 = new AcpClient({ protocolVersion: 1, clientCapabilities: {} });
  const v1Init = await v1.initialize();
  assert.equal(v1Init.protocolVersion, 1);
  const v1Session = await v1.request("session/new", { cwd: dir, mcpServers: [] });
  await v1.request("session/prompt", {
    sessionId: v1Session.sessionId,
    prompt: [{ type: "text", text: "Research and plan the auth refactor" }],
  });
  const v1Updates = v1.updates(v1Session.sessionId);
  assert.ok(!v1Updates.some(u => u.sessionUpdate === "plan_update"));
  assert.ok(v1Updates.some(u => u.sessionUpdate === "agent_message_chunk" && u.content.text === planContent));
  assert.ok(v1Updates.some(u =>
    u.sessionUpdate === "tool_call" && u.toolCallId === "call_plan" && u.status === "pending"));
  assert.equal(readFileSync(planPath, "utf8"), planContent);
  const v1PlanPath = join(dir, "sessions", "plans", v1Session.sessionId, "refactor-auth-plan.md");
  assert.ok(existsSync(v1PlanPath));
  assert.notEqual(v1PlanPath, planPath);
  await v1.close();

  const v1Resumed = new AcpClient({ protocolVersion: 1, clientCapabilities: {} });
  await v1Resumed.initialize();
  await v1Resumed.request("session/load", {
    sessionId: v1Session.sessionId,
    cwd: dir,
    mcpServers: [],
  });
  const v1Replayed = v1Resumed.updates(v1Session.sessionId);
  assert.ok(!v1Replayed.some(u => u.sessionUpdate === "plan_update"));
  assert.ok(v1Replayed.some(u => u.sessionUpdate === "agent_message_chunk" && u.content.text === planContent));
  await v1Resumed.close();

  console.log("acp-plan-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
