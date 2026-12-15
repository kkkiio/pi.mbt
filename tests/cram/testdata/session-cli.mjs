import assert from "node:assert/strict";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { runPim, sseResponse } from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-session-cli-"));
const sessions = join(dir, "sessions");
let requestIndex = 0;

async function prompt(text, expectedHistory, args = []) {
  const message = {
    type: "message", id: "msg_session", role: "assistant", status: "completed",
    content: [{ type: "output_text", text: "offline reply", annotations: [] }],
  };
  const result = await runPim({
    args: ["--session-dir", sessions, "--tools", "", ...args, "-p", text],
    env: {
      PIM_CONFIG_DIR: dir,
      DEEPSEEK_API_KEY: "offline-fixture-key",
    },
    handler(req, body) {
      assert.equal(req.url, "/v1/responses");
      const userInput = body.input
        .filter(item => item.role === "user")
        .flatMap(item => item.content.map(part => part.text));
      assert.deepEqual(userInput, expectedHistory);
      requestIndex++;
      const events = [
        ["response.created", { response: { status: "in_progress" } }],
        ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
        ["response.output_text.delta", { output_index: 0, delta: "offline reply" }],
        ["response.output_item.done", { output_index: 0, item: message }],
        ["response.completed", { response: {
          status: "completed", output: [message], error: null, incomplete_details: null,
          usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 },
        } }],
      ];
      return { body: sseResponse(events) };
    },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "offline reply");
}

try {
  await prompt("first", ["first"]);
  const names = readdirSync(sessions);
  assert.equal(names.length, 1);
  const [file] = names;
  await prompt("second", ["first", "second"], ["--continue"]);
  await prompt("third", ["first", "second", "third"], ["--resume", file.slice(0, -6)]);
  assert.deepEqual(readdirSync(sessions), [file]);
  const [header, ...entries] = readFileSync(join(sessions, file), "utf8")
    .trimEnd().split("\n").map(line => JSON.parse(line));
  assert.equal(header.type, "session");
  assert.deepEqual(entries.map(entry => entry.message.role), [
    "user", "assistant", "user", "assistant", "user", "assistant",
  ]);
  assert.equal(requestIndex, 3);
  console.log("session-contract-ok");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
