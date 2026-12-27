import assert from "node:assert/strict";
import { resolve } from "node:path";
import { runPim, sseResponse } from "./cli-harness.mjs";

const search = {
  type: "web_search_call", id: "ws_offline", status: "completed", kind: "deep_search",
  action: {
    type: "search", queries: ["offline"],
    sources: [{ type: "url", url: "https://example.com", title: "Example" }],
  },
};
const message = {
  type: "message", id: "msg_hosted", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "offline-hosted-answer", annotations: [] }],
};

const result = await runPim({
  args: ["--no-session", "-p", "search offline"],
  env: {
    PIM_CONFIG_DIR: "tests/integration/fixtures/auth-absent",
    DEEPSEEK_API_KEY: "offline-fixture-key",
    XDG_CONFIG_HOME: resolve("tests/integration/fixtures/xdg-config"),
  },
  handler(req, body) {
    assert.equal(req.url, "/v1/responses");
    assert.equal(body.tools.filter(tool => tool.type === "deepseek_web_search").length, 1);
    assert.equal(body.input[0].role, "user");
    return {
      body: sseResponse([
        ["response.created", { response: { status: "in_progress" } }],
        ["response.output_item.added", {
          output_index: 0,
          item: { ...search, status: "in_progress", action: { type: "search", queries: ["offline"] } },
        }],
        ["response.web_search_call.in_progress", { output_index: 0 }],
        ["response.web_search_call.searching", { output_index: 0 }],
        ["response.web_search_call.completed", { output_index: 0 }],
        ["response.output_item.done", { output_index: 0, item: search }],
        ["response.output_item.added", {
          output_index: 1,
          item: { ...message, content: [], status: "in_progress" },
        }],
        ...Array.from(message.content[0].text, delta =>
          ["response.output_text.delta", { output_index: 1, delta }]),
        ["response.output_item.done", { output_index: 1, item: message }],
        ["response.completed", { response: {
          status: "completed", output: [search, message], error: null, incomplete_details: null,
          usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
        } }],
      ]),
    };
  },
});
assert.equal(result.status, 0, "text mode must exit 0: " + result.stderr);
assert.equal(result.stdout, "offline-hosted-answer\n");
console.log("hosted-text-ok");
