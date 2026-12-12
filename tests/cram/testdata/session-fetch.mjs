import assert from "node:assert/strict";

globalThis.fetch = async (url, options) => {
  assert.equal(String(url), "https://api.deepseek.com/v1/responses");
  const body = JSON.parse(new TextDecoder().decode(options.body));
  const userInput = body.input
    .filter(item => item.role === "user")
    .flatMap(item => item.content.map(part => part.text));
  assert.deepEqual(userInput, JSON.parse(process.env.PIM_TEST_EXPECTED_HISTORY));

  const message = {
    type: "message", id: "msg_session", role: "assistant", status: "completed",
    content: [{ type: "output_text", text: "offline reply", annotations: [] }],
  };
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
  const sse = events.map(([type, data]) =>
    `event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`).join("");
  return new Response(sse, { headers: { "Content-Type": "text/event-stream" } });
};
