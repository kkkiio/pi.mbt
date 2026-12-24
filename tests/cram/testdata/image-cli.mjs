import assert from "node:assert/strict";
import { runPim, sseResponse } from "./cli-harness.mjs";

const message = {
  type: "message", id: "msg_offline", role: "assistant", status: "completed",
  content: [{ type: "output_text", text: "image-contract-ok", annotations: [] }],
};

const result = await runPim({
  args: [
    "--no-session",
    "describe-this",
    "@tests/cram/testdata/pixel.png",
    "@tests/cram/testdata/note.txt",
  ],
  env: {
    PIM_CONFIG_DIR: "tests/cram/testdata/auth-absent",
    DEEPSEEK_API_KEY: "offline-fixture-key",
  },
  handler(req, body, call) {
    assert.equal(req.url, "/v1/responses");
    assert.equal(call, 0, "expected exactly one model request");
    assert.equal(body.input.length, 1);
    const content = body.input[0].content;
    assert.equal(content.length, 3);
    assert.equal(content[0].type, "input_text");
    assert.match(
      content[0].text,
      /^<file name="[^"]*note\.txt">\nhello from cram\n\n<\/file>\ndescribe-this$/,
    );
    assert.equal(content[1].type, "input_text");
    assert.match(
      content[1].text,
      /^Image .*pixel\.png \[image\/png\]$/,
    );
    assert.deepEqual(content[2], {
      type: "input_image",
      detail: "auto",
      image_url:
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
    });
    return {
      body: sseResponse([
        ["response.created", { response: { status: "in_progress" } }],
        ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
        ["response.output_text.delta", { output_index: 0, delta: "image-contract-ok" }],
        ["response.output_item.done", { output_index: 0, item: message }],
        ["response.completed", { response: {
          status: "completed", output: [message], error: null, incomplete_details: null,
          usage: { input_tokens: 37, output_tokens: 11, total_tokens: 48 },
        } }],
      ]),
    };
  },
});
assert.ifError(result.error);
assert.equal(result.status, 0, result.stderr);
assert.equal(result.calls, 1);
process.stdout.write(result.stdout);
