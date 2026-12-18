import assert from "node:assert/strict";
import http from "node:http";
import { existsSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  AcpClient,
  sseResponse,
  textEvents,
  textMessage,
  toolCallEvents,
  toolCallItem,
  waitUntil,
} from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-acp-job-cli-"));
let requestCount = 0;
let reminderTurns = 0;
let bgAcked = false;
let detachAcked = false;
let stopAcked = false;
let resumeAcked = false;

const server = http.createServer((req, res) => {
  const chunks = [];
  req.on("data", chunk => chunks.push(chunk));
  req.on("end", () => {
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      assert.equal(req.url, "/v1/responses");
      assert.ok(body.instructions.includes("run_in_background"));
      const toolNames = body.tools.map(tool => tool.name);
      for (const name of ["job_list", "job_output", "job_stop", "job_wait"]) {
        assert.ok(toolNames.includes(name), "missing tool " + name);
      }
      const transcript = JSON.stringify(body.input);
      const seen = id => transcript.includes(`"call_id":"${id}"`) || transcript.includes(`"call_id": "${id}"`);
      const lastUser = [...body.input].reverse().find(item => item.role === "user");
      const lastUserText = lastUser ? JSON.stringify(lastUser.content) : "";
      requestCount += 1;
      let events;
      if (!seen("call_bg_start")) {
        events = toolCallEvents(
          toolCallItem("call_bg_start", "bash", {
            command: "sleep 0.6; echo job-done",
            run_in_background: true,
          }),
        );
      } else if (!bgAcked) {
        bgAcked = true;
        assert.ok(transcript.includes("running in background with ID: job-"));
        events = textEvents(textMessage("bg-ack", "bg-ack"));
      } else if (lastUserText.includes("<job-reminder>")) {
        reminderTurns += 1;
        events = textEvents(textMessage("reminder-ack", "reminder-ack"));
      } else if (lastUserText.includes("<job-notification>")) {
        assert.ok(lastUserText.includes("exit code 0"));
        assert.ok(lastUserText.includes("job-done"));
        events = textEvents(textMessage("notify-ack", "notify-ack"));
      } else if (lastUserText.includes("start a long build") && !seen("call_detach")) {
        events = toolCallEvents(
          toolCallItem("call_detach", "bash", { command: "sleep 8", timeout: 1 }),
        );
      } else if (!detachAcked && lastUserText.includes("start a long build")) {
        detachAcked = true;
        assert.ok(transcript.includes("auto-backgrounded after 1s with ID: job-"));
        events = textEvents(textMessage("detach-ack", "detach-ack"));
      } else if (lastUserText.includes("stop the leftover build") && !seen("call_stop")) {
        const ids = [...transcript.matchAll(/ID: (job-[0-9a-z]{8})/g)].map(m => m[1]);
        assert.ok(ids.length >= 1);
        events = toolCallEvents(
          toolCallItem("call_stop", "job_stop", { job_id: ids.at(-1) }),
        );
      } else if (!stopAcked && lastUserText.includes("stop the leftover build")) {
        stopAcked = true;
        events = textEvents(textMessage("stop-ack", "stop-ack"));
      } else if (lastUserText.includes("after resume") && !resumeAcked) {
        resumeAcked = true;
        events = textEvents(textMessage("resume-ack", "resume-ack"));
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

const client = new AcpClient({
  DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
  PIM_CONFIG_DIR: join(dir, "config"),
  PIM_SESSION_DIR: join(dir, "sessions"),
  DEEPSEEK_API_KEY: "offline-fixture-key",
});

try {
  await client.request("initialize", {
    protocolVersion: 2,
    info: { name: "zed", version: "1.0" },
    capabilities: {},
  });
  const session = await client.request("session/new", { cwd: dir, mcpServers: [] });
  const prompt = text => client.request("session/prompt", {
    sessionId: session.sessionId,
    prompt: [{ type: "text", text }],
  });

  await prompt("start the background job");
  await waitUntil(
    () => client.updates(session.sessionId).some(u =>
      u.sessionUpdate === "user_message" &&
      u.content.some(part => (part.text ?? "").includes("<job-notification>"))),
    "job notification",
    8000,
  );
  await waitUntil(
    () => client.updates(session.sessionId)
      .filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 2,
    "idle after notification",
  );
  const notifications = client.updates(session.sessionId).filter(u =>
    u.sessionUpdate === "user_message" &&
    u.content.some(part => (part.text ?? "").includes("<job-notification>")));
  assert.equal(notifications.length, 1);
  const notificationText = notifications[0].content.map(part => part.text ?? "").join("");
  assert.ok(notificationText.includes("exit code 0"));
  assert.ok(notificationText.includes("job-done"));
  assert.ok(/job-[0-9a-z]{8}/.test(notificationText));
  await waitUntil(() => reminderTurns >= 1, "reminder turn", 3000);
  assert.equal(reminderTurns, 1);

  await prompt("start a long build");
  await waitUntil(
    () => client.updates(session.sessionId)
      .filter(u => u.sessionUpdate === "state_update" && u.state === "idle").length >= 3,
    "idle after detach",
  );

  await prompt("stop the leftover build");
  await waitUntil(
    () => client.updates(session.sessionId).some(u =>
      u.sessionUpdate === "tool_call_update" &&
      u.toolCallId === "call_stop" &&
      u.status === "completed"),
    "job_stop result",
    8000,
  );

  const jobsDir = join(dir, "sessions", "jobs");
  const logFiles = existsSync(jobsDir)
    ? readdirSync(jobsDir).filter(name => name.startsWith("job-") && name.endsWith(".log"))
    : [];
  assert.ok(logFiles.length >= 1, "expected at least one job log file");

  await client.request("session/resume", {
    sessionId: session.sessionId,
    cwd: dir,
  });
  await prompt("after resume");
  await waitUntil(
    () => client.updates(session.sessionId)
      .filter(u => u.sessionUpdate === "agent_message_chunk")
      .map(u => u.content?.text ?? "")
      .join("")
      .includes("resume-ack"),
    "resume turn",
    8000,
  );

  await client.close();
  console.log("acp-job-contract-ok");
} finally {
  await client.close().catch(() => {});
  server.closeAllConnections?.();
  await new Promise(resolve => server.close(resolve));
  rmSync(dir, { recursive: true, force: true });
}
