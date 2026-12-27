import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createWriteStream, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = fileURLToPath(new URL("..", import.meta.url));
const pimBin = process.env.PIM_BIN ?? resolve(repoRoot, "_build/native/debug/build/cmd/pim/pim.exe");
const tckCommit = "9ac481c8f418471fe53cc3305990cba219f8345c";
const tckSource = `git+https://github.com/agentclientprotocol/acp-tck@${tckCommit}`;
const cancelPrompt = "pim-tck-cancel";
const reportDir = resolve(repoRoot, "_build/acp-tck");
mkdirSync(reportDir, { recursive: true });
if (!existsSync(pimBin)) {
  throw new Error(`pim binary not found: ${pimBin}; run moon build first`);
}

function responsesSseEvents() {
  const message = {
    type: "message",
    id: "msg_tck",
    role: "assistant",
    status: "completed",
    content: [{ type: "output_text", text: "ok", annotations: [] }],
  };
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
    ["response.output_text.delta", { output_index: 0, delta: "ok" }],
    ["response.output_item.done", { output_index: 0, item: message }],
    ["response.completed", { response: {
      status: "completed",
      output: [message],
      error: null,
      incomplete_details: null,
      usage: { input_tokens: 1, output_tokens: 1, total_tokens: 2 },
    } }],
  ];
}

function encodeSseEvents(events) {
  return events.map(([type, data]) => `event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`).join("");
}

function writeSlowResponse(res, events) {
  res.writeHead(200, { "content-type": "text/event-stream" });
  res.write(encodeSseEvents(events.slice(0, 1)));
  const timer = setTimeout(() => res.end(encodeSseEvents(events.slice(1))), 350);
  res.on("close", () => clearTimeout(timer));
}

async function startMockProvider() {
  const events = responsesSseEvents();
  const body = encodeSseEvents(events);
  const server = http.createServer((req, res) => {
    if (req.method === "POST" && req.url === "/v1/responses") {
      const chunks = [];
      req.on("data", chunk => chunks.push(chunk));
      req.on("end", () => {
        const requestBody = Buffer.concat(chunks).toString("utf8");
        if (requestBody.includes(cancelPrompt)) {
          writeSlowResponse(res, events);
        } else {
          res.writeHead(200, { "content-type": "text/event-stream" });
          res.end(body);
        }
      });
      return;
    }
    res.writeHead(404);
    res.end();
  });
  await new Promise(resolveListen => server.listen(0, "127.0.0.1", resolveListen));
  return server;
}

function spawnTck(args, logPath) {
  return new Promise((resolveSpawn, reject) => {
    const child = spawn("uvx", args, { stdio: ["ignore", "pipe", "pipe"] });
    const log = createWriteStream(logPath);
    let tail = "";
    const capture = chunk => {
      log.write(chunk);
      tail = (tail + chunk.toString("utf8")).slice(-240000);
    };
    child.stdout.on("data", capture);
    child.stderr.on("data", capture);
    child.on("error", reject);
    child.on("close", code => {
      log.end();
      resolveSpawn({ code, tail });
    });
  });
}

function formatCounts(report) {
  return Object.entries(report.verdict.tier_counts)
    .map(([tier, counts]) => `${tier} pass=${counts.PASS ?? 0} fail=${counts.FAIL ?? 0} skip=${counts.SKIPPED ?? 0} not_tested=${counts.NOT_TESTED ?? 0}`)
    .join("; ");
}

async function runV2(port) {
  const root = mkdtempSync(join(tmpdir(), "pim-acp-tck-"));
  mkdirSync(join(root, "cwd"));
  const reportPath = join(reportDir, "v2-report.json");
  const logPath = join(reportDir, "v2.log");
  const agentEnv = {
    PIM_CONFIG_DIR: join(root, "config"),
    PIM_SESSION_DIR: join(root, "sessions"),
    XDG_CONFIG_HOME: join(root, "xdg"),
    DEEPSEEK_API_KEY: "offline-fixture-key",
    DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
  };
  const args = [
    "--from", tckSource,
    "acp-tck",
    "--protocol-version", "2",
    "--agent-cwd", join(root, "cwd"),
    ...Object.entries(agentEnv).flatMap(([key, value]) => ["--agent-env", `${key}=${value}`]),
    "--timeout", "15",
    "--startup-timeout", "15",
    "--test-timeout", "60",
    "--cancel-prompt", cancelPrompt,
    "--report-json", reportPath,
    "-k", "not test_open_enum_sites_are_defined_or_underscore_prefixed",
    "--", pimBin, "acp",
  ];
  console.log("acp-tck v2: running pinned TCK; the open-enum sweep is deselected because acp-tck v0.6.0 pins the v2 schema before token_usage became a defined update");
  const result = await spawnTck(args, logPath);
  if (result.code !== 0) {
    console.error(result.tail);
    throw new Error(`acp-tck v2 exited ${result.code}; full log: ${logPath}`);
  }
  const report = JSON.parse(readFileSync(reportPath, "utf8"));
  assert.equal(report.verdict.conformant, true, `acp-tck v2 verdict is not conformant; full log: ${logPath}`);
  console.log(`acp-tck v2: conformant (${formatCounts(report)}); report: ${reportPath}`);
  rmSync(root, { recursive: true, force: true });
}

const server = await startMockProvider();
try {
  await runV2(server.address().port);
} finally {
  server.closeAllConnections();
  await new Promise(resolveClose => server.close(resolveClose));
}
