import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const dir = mkdtempSync(join(tmpdir(), "pim-session-cli-"));
const sessions = join(dir, "sessions");

function prompt(text, expectedHistory, args = []) {
  const result = spawnSync("moon", [
    "run", "--target", "js", "cmd/pim", "--",
    "--session-dir", sessions, "--tools", "", ...args, "-p", text,
  ], {
    encoding: "utf8",
    env: {
      ...process.env,
      PIM_CONFIG_DIR: dir,
      DEEPSEEK_API_KEY: "offline-fixture-key",
      PIM_TEST_EXPECTED_HISTORY: JSON.stringify(expectedHistory),
      NODE_OPTIONS: `--import=${new URL("./session-fetch.mjs", import.meta.url).href}`,
    },
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "offline reply");
}

try {
  prompt("first", ["first"]);
  const names = readdirSync(sessions);
  assert.equal(names.length, 1);
  const [file] = names;
  prompt("second", ["first", "second"], ["--continue"]);
  prompt("third", ["first", "second", "third"], ["--resume", file.slice(0, -6)]);
  assert.deepEqual(readdirSync(sessions), [file]);
  const [header, ...entries] = readFileSync(join(sessions, file), "utf8")
    .trimEnd().split("\n").map(line => JSON.parse(line));
  assert.equal(header.type, "session");
  assert.deepEqual(entries.map(entry => entry.message.role), [
    "user", "assistant", "user", "assistant", "user", "assistant",
  ]);
  console.log("session-contract-ok");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
