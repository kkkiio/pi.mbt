import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";

const selection = process.argv[2];
const tools = selection === undefined ? [] : ["--tools", selection];
const expectWebSearch = selection === undefined || selection.split(",").includes("web_search");
const env = { ...process.env };
delete env.PIM_TOOLS;

const result = spawnSync("moon", [
  "run", "--target", "js", "cmd/pim", "--", "--no-session", "--mode", "json", ...tools, "-p", "offline-json",
], {
  encoding: "utf8",
  env: {
    ...env,
    PIM_TEST_EXPECTED_WEB_SEARCH: expectWebSearch ? "1" : "0",
    PIM_CONFIG_DIR: "tests/cram/testdata/auth-absent",
    DEEPSEEK_API_KEY: "offline-fixture-key",
    NODE_OPTIONS: `--import=${new URL("./json-fetch.mjs", import.meta.url).href}`,
  },
});
assert.ifError(result.error);
assert.equal(result.status, 0, result.stderr);
assert.ok(result.stdout.endsWith("\n"), "JSONL output must end with a newline");
// Parse every stdout line before selecting stable records for the snapshot:
// diagnostics, embedded newlines or a truncated final record must fail the test.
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
for (const event of events) {
  // These complete records contain no clock or random fields. Keep all their
  // fields so new wire fields, snapshots and casing changes are visible in cram.
  if (event.type === "message_update" || event.type.startsWith("tool_execution_")) {
    process.stdout.write(JSON.stringify(event) + "\n");
  } else if (
    (event.type === "message_start" || event.type === "message_end") &&
    event.message.role === "toolResult"
  ) {
    process.stdout.write(
      JSON.stringify({ ...event, message: { ...event.message, timestamp: 0 } }) + "\n",
    );
  }
}
