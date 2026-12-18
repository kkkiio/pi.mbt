import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  runPim,
  sseResponse,
  textEvents,
  textMessage,
  toolCallEvents,
  toolCallItem,
} from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-job-print-cli-"));
const configDir = join(dir, "config");
mkdirSync(configDir, { recursive: true });
writeFileSync(
  join(configDir, "config.json"),
  JSON.stringify({ bash: { background_after_s: 42 } }),
);
const env = {
  PIM_CONFIG_DIR: configDir,
  XDG_CONFIG_HOME: join(dir, "xdg"),
  DEEPSEEK_API_KEY: "offline-fixture-key",
};

function lastUserText(body) {
  const lastUser = [...body.input].reverse().find(item => item.role === "user");
  return lastUser ? JSON.stringify(lastUser.content) : "";
}

let calls = 0;
const result = await runPim({
  args: ["--no-session", "-p", "print job"],
  env,
  handler(req, body) {
    assert.equal(req.url, "/v1/responses");
    const bash = body.tools.find(tool => tool.name === "bash");
    assert.ok(bash.parameters.properties.timeout.description.includes("default 42"));
    const toolNames = body.tools.map(tool => tool.name);
    for (const name of ["job_list", "job_output", "job_stop", "job_wait"]) {
      assert.ok(toolNames.includes(name));
    }
    const transcript = JSON.stringify(body.input);
    calls += 1;
    if (calls === 1) {
      return {
        body: sseResponse(toolCallEvents(
          toolCallItem("call_start", "bash", {
            command: "sleep 0.3; echo print-job",
            run_in_background: true,
          }),
        )),
      };
    }
    if (calls === 2) {
      assert.ok(transcript.includes("running in background with ID: job-"));
      return { body: sseResponse(textEvents(textMessage("early", "done-early"))) };
    }
    if (calls === 3) {
      assert.ok(lastUserText(body).includes("<job-reminder>"));
      const id = transcript.match(/ID: (job-[0-9a-z]{8})/)[1];
      return {
        body: sseResponse(toolCallEvents(
          toolCallItem("call_wait", "job_wait", { job_ids: [id] }),
        )),
      };
    }
    if (calls === 4) {
      assert.ok(transcript.includes("reason=job_completed"));
      return { body: sseResponse(textEvents(textMessage("final", "print-finished"))) };
    }
    throw new Error("unexpected request " + calls);
  },
});
assert.equal(result.status, 0, result.stderr);
assert.equal(calls, 4);
assert.equal(result.stdout.trim(), "print-finished");

let overrideCalls = 0;
const override = await runPim({
  args: ["--no-session", "-p", "override"],
  env: { ...env, PIM_BASH_BACKGROUND_AFTER_S: "7" },
  handler(req, body) {
    overrideCalls += 1;
    const bash = body.tools.find(tool => tool.name === "bash");
    assert.ok(bash.parameters.properties.timeout.description.includes("default 7"));
    return { body: sseResponse(textEvents(textMessage("override", "override-ok"))) };
  },
});
assert.equal(override.status, 0, override.stderr);
assert.equal(overrideCalls, 1);
assert.equal(override.stdout.trim(), "override-ok");

const invalidDir = join(dir, "invalid-config");
mkdirSync(invalidDir, { recursive: true });
writeFileSync(join(invalidDir, "config.json"), "{not json");
const invalid = await runPim({
  args: ["--no-session", "-p", "invalid"],
  env: { ...env, PIM_CONFIG_DIR: invalidDir },
  handler() {
    throw new Error("model must not be called with an invalid config");
  },
});
assert.equal(invalid.status, 1);
assert.match(invalid.stderr, /config\.json is not valid JSON/);

rmSync(dir, { recursive: true, force: true });
console.log("job-print-contract-ok");
