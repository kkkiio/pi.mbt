import assert from "node:assert/strict";
import { resolve } from "node:path";
import { runPim, sseResponse } from "./cli-harness.mjs";

const selection = process.argv[2];
const tools = selection === undefined ? [] : ["--tools", selection];
const expectWebSearch = selection === undefined || selection.split(",").includes("web_search");
const expectWebFetch = selection === undefined || selection.split(",").includes("web_fetch");
const expectCodemode = selection === undefined || selection.split(",").includes("codemode");
const tool = {
  type: "function_call", id: "fc_offline", call_id: "call_offline",
  name: "bash", arguments: '{"command":"echo pim-offline"}', status: "completed",
};
const message = {
  type: "message", id: "msg_offline", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: 'pim-offline\n"complete"', annotations: [] }],
};
let calls = 0;

const result = await runPim({
  args: ["--no-session", "--mode", "json", ...tools, "-p", "offline-json"],
  env: {
    PIM_CONFIG_DIR: "tests/integration/fixtures/auth-absent",
    DEEPSEEK_API_KEY: "offline-fixture-key",
    XDG_CONFIG_HOME: resolve("tests/integration/fixtures/xdg-config"),
    PIM_TOOLS: undefined,
  },
  handler(req, body) {
    assert.equal(req.url, "/v1/responses");
    assert.equal(req.method, "POST");
    assert.equal(body.stream, true);
    assert.ok(body.instructions.includes("<global_context>"));
    assert.ok(body.instructions.includes("Global guidance from XDG."));
    const hostedSearch = body.tools.filter(tool => tool.type === "deepseek_web_search");
    assert.equal(hostedSearch.length, expectWebSearch ? 1 : 0);
    const hostedFetch = body.tools.filter(tool => tool.type === "deepseek_read_url");
    assert.equal(hostedFetch.length, expectWebFetch ? 1 : 0);
    const localTools = body.tools.filter(tool => tool.type === "function").map(tool => tool.name);
    assert.equal(localTools.includes("codemode"), expectCodemode);
    const bashTool = body.tools.find(tool => tool.type === "function" && tool.name === "bash");
    assert.equal(Boolean(bashTool?.description.includes("Codemode: `tools.bash(args)`")), expectCodemode);
    assert.equal(body.input[0].role, "user");
    assert.deepEqual(body.input[0].content, [{ type: "input_text", text: "offline-json" }]);
    const events = [["response.created", { response: { status: "in_progress" } }]];
    let output;
    if (++calls === 1) {
      assert.equal(body.input.length, 1);
      events.push(
        ["response.output_item.added", { output_index: 0, item: { ...tool, arguments: "", status: "in_progress" } }],
        ["response.function_call_arguments.delta", { output_index: 0, delta: '{"command":' }],
        ["response.function_call_arguments.delta", { output_index: 0, delta: '"echo pim-offline"}' }],
      );
      output = tool;
    } else {
      assert.equal(calls, 2, "unexpected extra model request");
      assert.deepEqual(body.input.at(-1), {
        type: "function_call_output", call_id: "call_offline",
        output: [{ type: "input_text", text: "pim-offline\n" }],
      });
      events.push(
        ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
        ["response.output_text.delta", { output_index: 0, delta: "pim-offline" }],
        ["response.output_text.delta", { output_index: 0, delta: '\n"complete"' }],
      );
      output = message;
    }
    events.push(
      ["response.output_item.done", { output_index: 0, item: output }],
      ["response.completed", { response: {
        status: "completed", output: [output], error: null, incomplete_details: null,
        usage: { input_tokens: 37, output_tokens: 11, total_tokens: 48 },
      } }],
    );
    return { body: sseResponse(events) };
  },
});
assert.equal(result.status, 0, result.stderr);
assert.equal(calls, 2);
assert.ok(result.stdout.endsWith("\n"), "JSONL output must end with a newline");
const events = result.stdout.trimEnd().split("\n").map(line => JSON.parse(line));
assert.equal(events[0].type, "agent_start");
assert.equal(events.at(-1).type, "agent_end");
const replies = events.filter(e => e.type === "message_end" && e.message.role === "assistant");
assert.equal(replies.length, 2);
assert.equal(replies[0].message.stopReason, "toolUse");
assert.equal(replies[1].message.stopReason, "stop");
assert.equal(replies[1].message.content[0].text, 'pim-offline\n"complete"');
const toolResults = events.filter(
  (event) => event.type === "message_end" && event.message.role === "toolResult",
);
assert.equal(toolResults.length, 1);
assert.equal(toolResults[0].message.toolName, "bash");
assert.match(toolResults[0].message.content[0].text, /pim-offline/);
const contractEvents = events.filter(
  event =>
    event.type === "message_update" ||
    event.type.startsWith("tool_execution_") ||
    ((event.type === "message_start" || event.type === "message_end") &&
      event.message.role === "toolResult"),
);
const eventKeys = contractEvents.map(event => {
  if (event.type === "message_update") return `${event.type}:${event.assistantMessageEvent.type}`;
  if (event.type === "message_start" || event.type === "message_end") return `${event.type}:${event.message.role}`;
  return event.type;
});
assert.deepEqual(eventKeys, [
  "message_update:toolcall_start",
  "message_update:toolcall_delta",
  "message_update:toolcall_delta",
  "message_update:toolcall_end",
  "tool_execution_start",
  "tool_execution_update",
  "tool_execution_update",
  "tool_execution_end",
  "message_start:toolResult",
  "message_end:toolResult",
  "message_update:text_start",
  "message_update:text_delta",
  "message_update:text_delta",
  "message_update:text_end",
]);
console.log(selection === undefined ? "json-default-tools-ok" : `json-tools-${selection}-ok`);
