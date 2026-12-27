import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  runPim, sseResponse, textEvents, textMessage, toolCallEvents, toolCallItem,
} from "./cli-harness.mjs";

const dir = mkdtempSync(join(tmpdir(), "pim-preview-"));
const call = (id, command) => ({
  body: sseResponse(toolCallEvents(toolCallItem(id, "bash", { command }))),
});
try {
  const result = await runPim({
    args: ["--no-session", "-p", "Find the failure"],
    env: {
      PIM_CONFIG_DIR: dir,
      TMPDIR: dir,
      XDG_CONFIG_HOME: join(dir, "xdg"),
      DEEPSEEK_API_KEY: "offline-fixture-key",
    },
    handler(req, body, i) {
      if (i === 0) return call("log", "printf '%03999d\\nFAIL middle\\n%07999d\\n' 1 2");
      const text = body.input.at(-1).output[0].text;
      if (i === 1) {
        assert.ok(text.startsWith("0".repeat(3998) + "1\n\n[... 12 bytes omitted ...]"));
        assert.ok(text.endsWith("\n" + "0".repeat(7998) + "2\n"));
        const [, path] = text.match(/\[Full output: (.+)\]/);
        const [, search] = text.match(/\[Search: (.+)\]/);
        assert.equal(search, "grep -n -- 'pattern' '" + path.replaceAll("'", "'\\''") + "'");
        return call("search", search.replace("'pattern'", "'FAIL'"));
      }
      assert.equal(i, 2);
      assert.equal(text, "2:FAIL middle\n");
      return { body: sseResponse(textEvents(textMessage("answer", text.trim()))) };
    },
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), "2:FAIL middle");
  console.log("command-preview-contract-ok");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
