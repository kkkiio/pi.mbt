import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = fileURLToPath(new URL("..", import.meta.url));
const pimBin = process.env.PIM_BIN ?? resolve(repoRoot, "_build/native/debug/build/cmd/pim/pim.exe");
const acpxVersion = "0.27.4";
const agentCommand = `${pimBin} acp --provider deepseek --model deepseek-v4-flash`;

if (!existsSync(pimBin)) {
  throw new Error(`pim binary not found: ${pimBin}; run moon build first`);
}

function encodeSseEvents(events) {
  return events.map(([type, data]) => `event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`).join("");
}

function toolCallItem(code) {
  return {
    type: "function_call",
    id: "fc_call_codemode",
    call_id: "call_codemode",
    name: "codemode",
    arguments: JSON.stringify({ code }),
    status: "completed",
  };
}

function textItem(text) {
  return {
    type: "message",
    id: "msg_done",
    role: "assistant",
    status: "completed",
    content: [{ type: "output_text", text, annotations: [] }],
  };
}

const responseCreated = () => ["response.created", { response: { status: "in_progress" } }];
const itemAdded = (item) => ["response.output_item.added", { output_index: 0, item: { ...item, status: "in_progress", arguments: "" } }];
const argDelta = (item) => ["response.function_call_arguments.delta", { output_index: 0, delta: item.arguments }];
const textDelta = (text) => ["response.output_text.delta", { output_index: 0, delta: text }];
const itemDone = (item) => ["response.output_item.done", { output_index: 0, item }];
const responseCompleted = (item) => [
  "response.completed",
  {
    response: {
      status: "completed",
      output: [item],
      error: null,
      incomplete_details: null,
      usage: { input_tokens: 12, output_tokens: 34, total_tokens: 46 },
    },
  },
];

function codemodeTurn(code) {
  const item = toolCallItem(code);
  return [responseCreated(), itemAdded(item), argDelta(item), itemDone(item), responseCompleted(item)];
}

function textTurn(text) {
  const item = textItem(text);
  return [responseCreated(), itemAdded(item), textDelta(text), itemDone(item), responseCompleted(item)];
}

async function startMockProvider(turns) {
  const requests = [];
  let cursor = 0;
  const server = http.createServer((req, res) => {
    if (req.method !== "POST" || req.url !== "/v1/responses") {
      res.writeHead(404).end();
      return;
    }
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      requests.push({ url: req.url, body: JSON.parse(Buffer.concat(chunks).toString("utf8")) });
      const events = turns[Math.min(cursor, turns.length - 1)]();
      cursor += 1;
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.end(encodeSseEvents(events));
    });
  });
  await new Promise((done) => server.listen(0, "127.0.0.1", done));
  return {
    requests,
    base_url: `http://127.0.0.1:${server.address().port}`,
    close: () => new Promise((done) => server.close(done)),
  };
}

function runAcpx(args, { env, cwd }) {
  return new Promise((resolvePromise, reject) => {
    const child = spawn("npx", ["-y", `acpx@${acpxVersion}`, ...args], {
      env: { ...env, PATH: process.env.PATH },
      cwd,
      stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.on("data", (chunk) => (stdout += chunk));
    child.stderr.on("data", (chunk) => (stderr += chunk));
    child.on("error", reject);
    child.on("close", (code) => resolvePromise({ code, stdout, stderr }));
  });
}

function parseJsonLines(stdout) {
  return stdout
    .split("\n")
    .filter((line) => line.trim().startsWith("{"))
    .map((line) => JSON.parse(line));
}

function sessionUpdates(messages) {
  return messages
    .filter((m) => m.method === "session/update")
    .map((m) => m.params.update);
}

function updatesOf(updates, kind) {
  return updates.filter((u) => u.sessionUpdate === kind);
}

function newScenario(name) {
  const dir = mkdtempSync(join(tmpdir(), `pim-acpx-${name}-`));
  const configDir = join(dir, "pim-config");
  const xdgConfig = join(dir, "xdg-config");
  const home = join(dir, "home");
  const workspace = join(dir, "workspace");
  mkdirSync(configDir);
  mkdirSync(xdgConfig);
  mkdirSync(home);
  mkdirSync(workspace);
  return { dir, configDir, xdgConfig, home, workspace };
}

function scenarioEnv(scenario, mock) {
  return {
    DEEPSEEK_API_KEY: "sk-acpx-offline",
    DEEPSEEK_BASE_URL: mock.base_url,
    PIM_CONFIG_DIR: scenario.configDir,
    XDG_CONFIG_HOME: scenario.xdgConfig,
    HOME: scenario.home,
  };
}

function acpxArgs(extra) {
  return ["--format", "json", "--json-strict", "--agent", agentCommand, ...extra];
}

function journalFiles(configDir) {
  const out = [];
  const sessionsRoot = join(configDir, "sessions");
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const path = join(dir, entry.name);
      if (entry.isDirectory()) walk(path);
      else if (entry.name.endsWith(".jsonl")) out.push(path);
    }
  };
  if (existsSync(sessionsRoot)) walk(sessionsRoot);
  return out;
}

async function scenarioExec() {
  const scenario = newScenario("exec");
  const code = "const value = 'acpx evidence'\nreturn value\n";
  const mock = await startMockProvider([
    () => codemodeTurn(code),
    () => textTurn("codemode ran fine"),
  ]);
  mkdirSync(join(scenario.xdgConfig, "agents"), { recursive: true });
  writeFileSync(join(scenario.xdgConfig, "agents", "AGENTS.md"), "Global guidance from acpx e2e.");
  try {
    const run = await runAcpx(acpxArgs(["exec", "run the codemode script"]), {
      env: scenarioEnv(scenario, mock),
      cwd: scenario.workspace,
    });
    assert.equal(run.code, 0, `exec exited ${run.code}\nstdout:\n${run.stdout}\nstderr:\n${run.stderr}`);
    const updates = sessionUpdates(parseJsonLines(run.stdout));
    const announcements = updatesOf(updates, "tool_call");
    assert.equal(announcements.length, 1, "expected one v1 tool_call announcement");
    assert.equal(announcements[0].kind, "execute");
    assert.equal(announcements[0].title, "codemode");
    const toolUpdates = updatesOf(updates, "tool_call_update");
    assert.ok(toolUpdates.some((u) => u.title === "const value = 'acpx evidence'"), "expected the code summary title");
    for (const status of ["pending", "in_progress", "completed"]) {
      assert.ok(toolUpdates.some((u) => u.status === status), `expected a ${status} tool_call_update`);
    }
    const chunks = updatesOf(updates, "agent_message_chunk");
    assert.ok(chunks.some((c) => c.content.text === "codemode ran fine"), "expected the final agent message");
    const results = parseJsonLines(run.stdout).filter((m) => m.id !== undefined && m.result);
    assert.ok(results.some((m) => m.result.stopReason === "end_turn"), "expected end_turn");

    assert.equal(mock.requests.length, 2, "expected two provider calls");
    assert.ok(mock.requests[0].body.instructions.includes("Global guidance from acpx e2e."), "expected global AGENTS.md in the system prompt");
    assert.equal(mock.requests[0].body.stream, true);
    const toolOutput = mock.requests[1].body.input.find(
      (item) => item.type === "function_call_output" && item.call_id === "call_codemode",
    );
    assert.ok(toolOutput, "expected a function_call_output for call_codemode in the second provider call");
    assert.ok(
      JSON.stringify(toolOutput.output).includes("acpx evidence"),
      "expected the tool result payload in the function_call_output",
    );

    const journals = journalFiles(scenario.configDir);
    assert.equal(journals.length, 1, "expected one persisted journal");
    const journal = readFileSync(journals[0], "utf8");
    assert.ok(journal.includes("codemode"), "expected the codemode call in the journal");
    assert.ok(journal.includes("acpx evidence"), "expected the code in the journal");
    assert.ok(journal.includes("run the codemode script"), "expected the user turn in the journal");
  } finally {
    await mock.close();
    rmSync(scenario.dir, { recursive: true, force: true });
  }
}

async function scenarioPersistentSession() {
  const scenario = newScenario("session");
  const mock = await startMockProvider([
    () => textTurn("first turn done"),
    () => textTurn("second turn done"),
  ]);
  try {
    const created = await runAcpx(acpxArgs(["sessions", "new"]), {
      env: scenarioEnv(scenario, mock),
      cwd: scenario.workspace,
    });
    assert.equal(created.code, 0, `sessions new exited ${created.code}\n${created.stdout}\n${created.stderr}`);
    const ensured = parseJsonLines(created.stdout).find((m) => m.action === "session_ensured");
    assert.ok(ensured, "expected a session_ensured record");
    const sessionId = ensured.acpxSessionId;
    assert.ok(sessionId, "expected an acpxSessionId");

    const promptTurn = async (promptText) => {
      const run = await runAcpx(acpxArgs(["prompt", promptText]), {
        env: scenarioEnv(scenario, mock),
        cwd: scenario.workspace,
      });
      assert.equal(run.code, 0, `prompt exited ${run.code}\nstdout:\n${run.stdout}\nstderr:\n${run.stderr}`);
      const messages = parseJsonLines(run.stdout);
      for (const message of messages) {
        if (message.method === "session/update") {
          assert.equal(message.params.sessionId, sessionId, "expected the same session across invocations");
        }
      }
      const updates = sessionUpdates(messages);
      assert.ok(
        updatesOf(updates, "agent_message_chunk").some((c) => c.content.text === `${promptText} done`),
        `expected the ${promptText} agent message`,
      );
      assert.ok(messages.some((m) => m.result?.stopReason === "end_turn"), "expected end_turn");
    };

    await promptTurn("first turn");

    // Retire the warm queue owner (default TTL keeps the agent alive for 300s)
    // without closing the logical session, so the next prompt has to restore the
    // session from pim's journal in a fresh subprocess.
    const resumed = await runAcpx(acpxArgs(["sessions", "new", "--resume-session", ensured.acpxRecordId]), {
      env: scenarioEnv(scenario, mock),
      cwd: scenario.workspace,
    });
    assert.equal(resumed.code, 0, `resume exited ${resumed.code}\n${resumed.stdout}\n${resumed.stderr}`);
    const reopened = parseJsonLines(resumed.stdout).find((m) => m.action === "session_ensured");
    assert.ok(reopened, "expected the reopened record");
    assert.equal(reopened.acpxRecordId, ensured.acpxRecordId, "expected the same acpx record");
    assert.equal(reopened.acpxSessionId, sessionId, "expected the same pim session after resume");

    await promptTurn("second turn");

    assert.equal(mock.requests.length, 2, "expected one provider call per turn");
    assert.ok(
      JSON.stringify(mock.requests[1].body.input).includes("first turn done"),
      "expected the restored first turn in the second provider call",
    );
    const journals = journalFiles(scenario.configDir);
    assert.equal(journals.length, 1, "expected one persisted journal across invocations");
    const journal = readFileSync(journals[0], "utf8");
    assert.ok(journal.includes("first turn"), "expected the first user turn in the journal");
    assert.ok(journal.includes("second turn"), "expected the second user turn in the journal");
  } finally {
    await mock.close();
    rmSync(scenario.dir, { recursive: true, force: true });
  }
}

const scenarios = [
  ["exec one-shot streams tool metadata and persists the journal", scenarioExec],
  ["persistent session survives separate invocations", scenarioPersistentSession],
];

let failed = 0;
for (const [name, scenario] of scenarios) {
  try {
    await scenario();
    console.log(`acpx e2e: ${name} — ok`);
  } catch (error) {
    failed += 1;
    console.error(`acpx e2e: ${name} — FAILED`);
    console.error(error);
  }
}
console.log(`acpx e2e (acpx@${acpxVersion}): pass=${scenarios.length - failed} fail=${failed}`);
if (failed > 0) {
  process.exit(1);
}
