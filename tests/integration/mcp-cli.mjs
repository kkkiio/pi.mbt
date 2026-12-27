import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { runPim, sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-mcp-cli-"));
const configDir = join(dir, "config");
const scriptPath = join(dir, "mock-mcp.cjs");
const pidPath = join(dir, "pid");
mkdirSync(configDir, { recursive: true });
const binDir = join(dir, "bin");
mkdirSync(binDir);
const nodeShim = join(binDir, "node");
const shellQuote = value => `'${value.replaceAll("'", "'\\''")}'`;
writeFileSync(nodeShim, `#!/bin/sh
for arg in "$@"; do
  case "$arg" in
    *codemode-sidecar.mjs*) exit 42 ;;
  esac
done
exec ${shellQuote(process.execPath)} "$@"
`);
chmodSync(nodeShim, 0o755);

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
    send({ jsonrpc: "2.0", id: msg.id, result: { tools: [
      { name: "echo", description: "Echo", inputSchema: { type: "object", properties: { text: { type: "string" } } } },
      { name: "fail", description: "Fail", inputSchema: { type: "object", properties: {} } }
    ] } });
  } else if (msg.method === "tools/call") {
    const name = msg.params.name;
    const args = msg.params.arguments || {};
    if (name === "echo") {
      send({ jsonrpc: "2.0", id: msg.id, result: { content: [{ type: "text", text: String(args.text) }], structuredContent: { echoed: args.text, tag: process.env.MOCK_MCP_TAG || "" }, isError: false } });
    } else {
      send({ jsonrpc: "2.0", id: msg.id, result: { content: [{ type: "text", text: "boom" }], structuredContent: { reason: "bad" }, isError: true } });
    }
  }
});
`);

writeFileSync(join(configDir, "mcp.json"), JSON.stringify({
  mcpServers: {
    mock: {
      command: "node",
      args: [scriptPath],
      env: { MOCK_MCP_TAG: "${PIM_MCP_TAG}" },
      timeout: 5,
    },
    broken: {
      command: "/definitely/missing/mcp-server",
      timeout: 0.2,
    },
  },
}));

const toolCall = {
  type: "function_call", id: "fc_mcp", call_id: "call_mcp",
  name: "codemode",
  arguments: JSON.stringify({
    code: [
      'const ok = await tools.mcp__mock__echo({ text: "hello" });',
      'text(ok.content[0].text + ":" + ok.isError + ":" + ok.structuredContent.tag);',
      'const bad = await tools.mcp__mock__fail({});',
      'text(bad.content[0].text + ":" + bad.isError + ":" + bad.structuredContent.reason);',
    ].join("\n"),
  }),
  status: "completed",
};
const message = {
  type: "message", id: "msg_mcp", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "mcp-done", annotations: [] }],
};
let calls = 0;
try {
  const result = await runPim({
    args: ["--no-session", "--tools", "bash,codemode", "-p", "offline-mcp"],
    env: {
      PIM_CONFIG_DIR: configDir,
      PIM_MCP_TAG: "from-env",
      DEEPSEEK_API_KEY: "offline-fixture-key",
      XDG_CONFIG_HOME: join(dir, "xdg"),
      PATH: `${binDir}:${process.env.PATH ?? ""}`,
      PIM_CODEMODE_SIDECAR: "",
    },
    handler(req, body) {
      assert.equal(req.url, "/v1/responses");
      assert.equal(body.stream, true);
      assert.ok(body.instructions.includes("<codemode>"));
      assert.ok(body.instructions.includes("### `mcp__mock__echo`"));
      assert.ok(body.instructions.includes("### `mcp__mock__fail`"));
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
        const toolOutput = JSON.stringify(body.input.at(-1));
        assert.ok(toolOutput.includes("hello:false:from-env"), toolOutput);
        assert.ok(toolOutput.includes("boom:true:bad"), toolOutput);
        events.push(
          ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
          ["response.output_text.delta", { output_index: 0, delta: "mcp-done" }],
          ["response.output_item.done", { output_index: 0, item: message }],
        );
        output = message;
      }
      events.push(["response.completed", { response: {
        status: "completed", output: [output], error: null, incomplete_details: null,
        usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
      } }]);
      return { body: sseResponse(events) };
    },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "mcp-done");
  assert.ok(result.stderr.includes('MCP server "broken" failed to connect'), result.stderr);
  assert.ok(existsSync(pidPath));
  const pid = Number(readFileSync(pidPath, "utf8"));
  let alive = true;
  try { process.kill(pid, 0); } catch { alive = false; }
  assert.equal(alive, false, "MCP stdio child must be stopped when pim exits");
  console.log("mcp-contract-ok");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
