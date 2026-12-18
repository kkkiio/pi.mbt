import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-bg-cli-"));
let requestCount = 0;
let reminderTurns = 0;
let bgAcked = false;
let detachAcked = false;
let stopAcked = false;

function toolCallItem(id, name, args) {
  return {
    type: "function_call", id: "fc_" + id, call_id: id, name,
    arguments: JSON.stringify(args), status: "completed",
  };
}

function textMessage(id, text) {
  return {
    type: "message", id: "msg_" + id, role: "assistant", status: "completed",
    content: [{ type: "output_text", text, annotations: [] }],
  };
}

function toolCallEvents(item) {
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...item, arguments: "", status: "in_progress" } }],
    ["response.function_call_arguments.delta", { output_index: 0, delta: item.arguments }],
    ["response.output_item.done", { output_index: 0, item }],
    ["response.completed", { response: {
      status: "completed", output: [item], error: null, incomplete_details: null,
      usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
    } }],
  ];
}

function textEvents(message) {
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
    ...Array.from(message.content[0].text, delta => ["response.output_text.delta", { output_index: 0, delta }]),
    ["response.output_item.done", { output_index: 0, item: message }],
    ["response.completed", { response: {
      status: "completed", output: [message], error: null, incomplete_details: null,
      usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
    } }],
  ];
}

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.ok(body.instructions.includes("run_in_background"));
      const transcript = JSON.stringify(body.input);
      const seen = id => transcript.includes(`"call_id":"${id}"`) || transcript.includes(`"call_id": "${id}"`);
      const lastUser = [...body.input].reverse().find(item => item.role === "user");
      const lastUserText = lastUser ? JSON.stringify(lastUser.content) : "";
      requestCount += 1;
      let events;
      if (!seen("call_bg_start")) {
        events = toolCallEvents(
          toolCallItem("call_bg_start", "bash", {
            command: "sleep 0.6; echo bg-done",
            run_in_background: true,
          }),
        );
      } else if (!bgAcked) {
        bgAcked = true;
        assert.ok(transcript.includes("running in background with ID: bg-"));
        events = textEvents(textMessage("bg-ack", "bg-ack"));
      } else if (lastUserText.includes("<task-reminder>")) {
        reminderTurns += 1;
        events = textEvents(textMessage("reminder-ack", "reminder-ack"));
      } else if (lastUserText.includes("<task-notification>")) {
        assert.ok(lastUserText.includes("exit code 0"));
        assert.ok(lastUserText.includes("bg-done"));
        events = textEvents(textMessage("notify-ack", "notify-ack"));
      } else if (lastUserText.includes("start a long build") && !seen("call_detach")) {
        events = toolCallEvents(
          toolCallItem("call_detach", "bash", { command: "sleep 8", timeout: 1 }),
        );
      } else if (!detachAcked) {
        detachAcked = true;
        assert.ok(transcript.includes("auto-backgrounded after 1s with ID: bg-"));
        events = textEvents(textMessage("detach-ack", "detach-ack"));
      } else if (lastUserText.includes("stop the leftover build") && !seen("call_stop")) {
        const ids = [...transcript.matchAll(/ID: (bg-[0-9a-z]{8})/g)].map(m => m[1]);
        assert.ok(ids.length >= 1);
        events = toolCallEvents(
          toolCallItem("call_stop", "bg_stop", { task_id: ids.at(-1) }),
        );
      } else if (!stopAcked) {
        stopAcked = true;
        events = textEvents(textMessage("stop-ack", "stop-ack"));
      } else {
        throw new Error("unexpected request " + requestCount + " last=" + lastUserText.slice(0, 200));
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
        },
        stdio: ["pipe", "pipe", "pipe"],
      },
    );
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

async function waitUntil(predicate, message, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message + "\n" + client.stderr);
}

const client = new AcpClient();
try {
  await client.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", version: "1.0" },
    capabilities: {},
  });
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const prompt = text => client.request("session/prompt", {
    sessionId: session.sessionId, prompt: [{ type: "text", text }],
  });

  await prompt("start the background job");
  // The job (0.6s) finishes after the run goes idle; its completion notice
  // must arrive as a user message and trigger a fresh turn.
  await waitUntil(
    () => client.updates(session.sessionId).some(u =>
      u.sessionUpdate === "user_message" &&
      u.content.some(part => (part.text ?? "").includes("<task-notification>"))),
    "task notification",
    8000,
  );
  await waitUntil(
    () => client.updates(session.sessionId).filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 2,
    "idle after notification",
  );
  const notifications = client.updates(session.sessionId).filter(u =>
    u.sessionUpdate === "user_message" &&
    u.content.some(part => (part.text ?? "").includes("<task-notification>")));
  assert.equal(notifications.length, 1);
  const notificationText = notifications[0].content.map(part => part.text ?? "").join("");
  assert.ok(notificationText.includes("exit code 0"));
  assert.ok(notificationText.includes("bg-done"));
  assert.ok(/bg-[0-9a-z]{8}/.test(notificationText));
  // The turn that ended while the job was still running got exactly one
  // advisory reminder, visible to the model as an injected user message.
  await waitUntil(() => reminderTurns >= 1, "reminder turn", 3000);
  assert.equal(reminderTurns, 1);

  await prompt("start a long build");
  await waitUntil(
    () => client.updates(session.sessionId).filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 3,
    "idle after detach",
  );

  await prompt("stop the leftover build");
  await waitUntil(
    () => client.updates(session.sessionId).some(u =>
      u.sessionUpdate === "tool_call_update" &&
      u.toolCallId === "call_stop" &&
      u.status === "completed"),
    "bg_stop result",
    8000,
  );

  // Background logs live under the session directory's bg/ folder.
  const bgDir = join(dir, "sessions", "bg");
  const logFiles = existsSync(bgDir)
    ? readdirSync(bgDir).filter(name => name.startsWith("bg-") && name.endsWith(".log"))
    : [];
  assert.ok(logFiles.length >= 1, "expected at least one bg log file");

  await client.close();
  console.log("acp-bg-contract-ok");
} finally {
  await client.close().catch(() => {});
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
