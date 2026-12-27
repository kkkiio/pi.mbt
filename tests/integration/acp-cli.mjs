import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pimBin, sseResponse } from "./cli-harness.mjs";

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
const image = Buffer.alloc(1024 * 1024, 0xab).toString("base64");
const promptText = "图片\u2028上下文\u2029".repeat(18000);
let calls = 0;

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.equal(body.stream, true);
      assert.ok(body.instructions.includes("Global guidance from XDG."));
      let events;
      if (++calls === 1) {
        const content = body.input.find(item => item.role === "user").content;
        assert.ok(content[0].text === promptText);
        assert.ok(content[1].image_url === "data:image/png;base64," + image);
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
          ...Array.from("acp-offline", delta => ["response.output_text.delta", { output_index: 0, delta }]),
          ["response.output_item.done", { output_index: 0, item: message }],
          ["response.completed", { response: {
            status: "completed", output: [message], error: null, incomplete_details: null,
            usage: { input_tokens: 12, output_tokens: 4, total_tokens: 16 },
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
  constructor(extraEnv = {}) {
    this.nextId = 1;
    this.pending = new Map();
    this.notifications = [];
    this.errors = [];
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
          XDG_CONFIG_HOME: xdg,
          DEEPSEEK_API_KEY: "offline-fixture-key",
          ...extraEnv,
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
        } else if (obj.error) {
          this.errors.push(obj.error);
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

function initialize(client) {
  return client.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", title: "Zed", version: "1.0" },
    capabilities: {},
  });
}

try {
  const client = new AcpClient();
  const init = await initialize(client);
  assert.equal(init.protocolVersion, 2);
  assert.equal(init.info.name, "pim");
  assert.ok(init.capabilities.session);
  assert.ok(init.capabilities.session.prompt?.image);

  const empty = await client.request("session/new", { cwd: dir, mcpServers: [] });
  assert.ok(empty.sessionId);
  assert.equal(empty.availableCommands, undefined);
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  assert.ok(session.sessionId);
  const accepted = await client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [
      { type: "text", text: promptText },
      { type: "image", mimeType: "image/png", data: image },
    ],
  });
  assert.ok(accepted.messageId);
  await waitUntil(
    () => client.updates(session.sessionId).some(u => u.sessionUpdate === "state_update" && u.state === "idle"),
    "idle state update",
  );
  const updates = client.updates(session.sessionId);
  const user = updates.find(u => u.sessionUpdate === "user_message");
  assert.equal(user.messageId, accepted.messageId);
  assert.equal(user.content[0].text, promptText);
  assert.equal(user.content[1].mimeType, "image/png");
  assert.ok(updates.some(u => u.sessionUpdate === "state_update" && u.state === "running"));
  const idle = updates.find(u => u.sessionUpdate === "state_update" && u.state === "idle");
  assert.equal(idle.stopReason, "end_turn");
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call_update" && u.status === "pending"));
  assert.ok(updates.some(u => u.sessionUpdate === "tool_call_update" && u.status === "in_progress"));
  assert.ok(updates.some(u =>
    u.sessionUpdate === "tool_call_update" &&
    u.status === "completed" &&
    JSON.stringify(u.content).includes("acp-offline")));
  assert.ok(!updates.some(u => u.sessionUpdate === "tool_call"));
  const chunks = updates.filter(u => u.sessionUpdate === "agent_message_chunk");
  assert.equal(chunks.map(u => u.content.text).join(""), "acp-offline");
  assert.ok(chunks.every(u => typeof u.messageId === "string" && u.messageId.length > 0));
  await client.close();

  const path = join(dir, "sessions", session.sessionId + ".jsonl");
  const entries = readFileSync(path, "utf8").trim().split("\n").map(JSON.parse);
  const userEntry = entries.find(entry => entry.message?.role === "user");
  const other = structuredClone(userEntry);
  other.id = "other";
  other.message.content = [{ type: "text", text: "abandoned" }];
  entries.splice(entries.indexOf(userEntry), 0, other);
  writeFileSync(path, entries.map(entry => JSON.stringify(entry)).join("\n") + "\n");

  const resumed = new AcpClient();
  await initialize(resumed);
  await assert.rejects(resumed.request("session/resume", {
    sessionId: "../sessions/" + empty.sessionId, cwd: dir,
  }), /Invalid sessionId/);
  await resumed.request("session/resume", {
    sessionId: session.sessionId,
    cwd: dir,
    replayFrom: { type: "start" },
  });
  const replayed = resumed.updates(session.sessionId);
  assert.ok(replayed.some(u => u.sessionUpdate === "replay_complete"));
  const replayUsers = replayed.filter(u => u.sessionUpdate === "user_message");
  assert.equal(replayUsers.length, 1);
  assert.equal(replayUsers[0].messageId, accepted.messageId);
  assert.ok(replayUsers[0].content[0].text === promptText);
  assert.ok(replayed.some(u =>
    u.sessionUpdate === "agent_message_chunk" && u.content?.text === "acp-offline"));
  assert.ok(replayed.some(u => u.sessionUpdate === "tool_call_update" && u.status === "completed"));

  const slowPath = join(dir, "sessions", empty.sessionId + ".jsonl");
  const history = Array.from({ length: 160 }, (_, i) => ({
    ...userEntry, id: String(i), parentId: i ? String(i - 1) : null,
    message: { ...userEntry.message, content: [{ type: "text", text: i + " " + "x".repeat(8192) }] },
  }));
  writeFileSync(slowPath, history.map(entry => JSON.stringify(entry)).join("\n") + "\n", { flag: "a" });
  resumed.proc.stdout.pause();
  const resuming = resumed.request("session/resume", {
    sessionId: empty.sessionId,
    cwd: dir,
    replayFrom: { type: "start" },
  });
  setTimeout(() => resumed.proc.stdout.resume(), 500);
  await resuming;
  await waitUntil(
    () => resumed.updates(empty.sessionId).filter(u => u.sessionUpdate === "user_message").length === 160,
    "slow replay updates",
  );
  const slowReplay = resumed.updates(empty.sessionId)
    .filter(u => u.sessionUpdate === "user_message")
    .map(u => u.content[0].text);
  assert.equal(slowReplay.length, history.length);
  assert.ok(slowReplay.every((text, i) => text === history[i].message.content[0].text));

  const listDir = join(dir, "sessions");
  const sessionHeader = cwd => JSON.stringify({
    type: "session", version: 3, id: "header", cwd,
    timestamp: "2026-01-01T00:00:00.000Z",
  });
  const listedUserEntry = (text, id) => JSON.stringify({
    type: "message", id, parentId: null,
    timestamp: "2026-01-01T00:00:01.000Z",
    message: { role: "user", content: [{ type: "text", text }], timestamp: 1 },
  });
  const titledPath = join(listDir, "titled.jsonl");
  writeFileSync(titledPath, [sessionHeader(dir), listedUserEntry("  hello \n  world  ", "u1")].join("\n") + "\n");
  utimesSync(titledPath, new Date("2030-01-01T00:00:00Z"), new Date("2030-01-01T00:00:00Z"));
  const otherPath = join(listDir, "other-cwd.jsonl");
  writeFileSync(otherPath, [sessionHeader("/other/project"), listedUserEntry("other project", "u1")].join("\n") + "\n");
  utimesSync(otherPath, new Date("2040-01-01T00:00:00Z"), new Date("2040-01-01T00:00:00Z"));
  writeFileSync(join(listDir, "broken.jsonl"), "not json\n");
  writeFileSync(join(listDir, "header-only.jsonl"), sessionHeader(dir) + "\n");
  writeFileSync(
    join(listDir, "large.jsonl"),
    [sessionHeader(dir), listedUserEntry("LargePrompt " + "x".repeat(70 * 1024), "u1")].join("\n") + "\n",
  );
  for (let i = 0; i < 52; i++) {
    writeFileSync(
      join(listDir, `page-${String(i).padStart(2, "0")}.jsonl`),
      [sessionHeader(dir), listedUserEntry(`page ${i}`, "u1")].join("\n") + "\n",
    );
  }
  const listed = await resumed.request("session/list", { cwd: dir });
  assert.equal(listed.sessions.length, 50);
  assert.equal(listed.nextCursor, "50");
  assert.equal(listed.sessions[0].sessionId, "titled");
  assert.equal(listed.sessions[0].cwd, dir);
  assert.equal(listed.sessions[0].title, "hello world");
  assert.equal(listed.sessions[0].updatedAt, "2030-01-01T00:00:00.000Z");
  assert.ok(!listed.sessions.some(s => s.sessionId === "other-cwd"));
  assert.ok(!listed.sessions.some(s => s.sessionId === "broken"));
  const listedPage2 = await resumed.request("session/list", { cwd: dir, cursor: listed.nextCursor });
  assert.equal(listedPage2.sessions.length, 7);
  assert.equal(listedPage2.nextCursor ?? null, null);
  const allListed = [...listed.sessions, ...listedPage2.sessions];
  const listedIds = new Set(allListed.map(s => s.sessionId));
  assert.equal(listedIds.size, 57);
  assert.ok(listedIds.has(session.sessionId));
  assert.ok(listedIds.has(empty.sessionId));
  assert.ok(allListed.find(s => s.sessionId === "large")?.title?.startsWith("LargePrompt"));
  assert.equal(allListed.find(s => s.sessionId === "header-only")?.title ?? null, null);
  const unscoped = await resumed.request("session/list", {});
  assert.equal(unscoped.sessions[0].sessionId, "other-cwd");
  assert.equal(unscoped.sessions[0].cwd, "/other/project");
  const otherScoped = await resumed.request("session/list", { cwd: "/other/project" });
  assert.deepEqual(otherScoped.sessions.map(s => s.sessionId), ["other-cwd"]);
  await resumed.request("session/close", { sessionId: empty.sessionId });
  await resumed.close();

  const v3client = new AcpClient();
  const v3init = await v3client.request("initialize", {
    protocolVersion: 3,
    info: { name: "future", version: "1.0" },
    capabilities: {},
  });
  assert.equal(v3init.protocolVersion, 2);
  await v3client.close();
  assert.equal(calls, 2);
  console.log("acp-contract-ok");
} finally {
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
