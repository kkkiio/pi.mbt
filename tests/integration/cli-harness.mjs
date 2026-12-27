import http from "node:http";
import { spawn } from "node:child_process";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = fileURLToPath(new URL("../..", import.meta.url));
export const pimBin = process.env.PIM_BIN ?? resolve(repoRoot, "_build/native/debug/build/cmd/pim/pim.exe");

export function sseResponse(events) {
  return events
    .map(([type, data]) => `event: ${type}\ndata: ${JSON.stringify({ type, ...data })}\n\n`)
    .join("");
}

export async function runPim({ args, env = {}, handler }) {
  let calls = 0;
  let failure = null;
  const server = http.createServer((req, res) => {
    if (failure) {
      res.writeHead(500);
      res.end(String(failure));
      return;
    }
    const chunks = [];
    req.on("data", chunk => chunks.push(chunk));
    req.on("end", () => {
      try {
        const body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        const result = handler(req, body, calls++);
        res.writeHead(result.status ?? 200, {
          "Content-Type": result.contentType ?? "text/event-stream",
        });
        res.end(result.body ?? "");
      } catch (error) {
        failure = error;
        res.writeHead(500);
        res.end(String(error?.stack ?? error));
      }
    });
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  const childEnv = { ...process.env };
  for (const [key, value] of Object.entries({
    DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
    ...env,
  })) {
    if (value === undefined) delete childEnv[key];
    else childEnv[key] = value;
  }
  const child = spawn(
    pimBin,
    args,
    {
      env: childEnv,
      stdio: ["ignore", "pipe", "pipe"],
    },
  );
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", chunk => {
    stdout += chunk;
  });
  child.stderr.on("data", chunk => {
    stderr += chunk;
  });
  const code = await new Promise(resolve => {
    child.on("error", error => {
      failure ??= error;
      resolve(-1);
    });
    child.on("close", resolve);
  });
  await new Promise(resolve => server.close(resolve));
  if (failure) throw failure;
  return { status: code, stdout, stderr, calls };
}

export function toolCallItem(id, name, args) {
  return {
    type: "function_call",
    id: "fc_" + id,
    call_id: id,
    name,
    arguments: JSON.stringify(args),
    status: "completed",
  };
}

export function textMessage(id, text) {
  return {
    type: "message",
    id: "msg_" + id,
    role: "assistant",
    status: "completed",
    content: [{ type: "output_text", text, annotations: [] }],
  };
}

export function toolCallEvents(item) {
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...item, arguments: "", status: "in_progress" } }],
    ["response.function_call_arguments.delta", { output_index: 0, delta: item.arguments }],
    ["response.output_item.done", { output_index: 0, item }],
    ["response.completed", { response: {
      status: "completed", output: [item], error: null, incomplete_details: null,
      usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
    } }],
  ];
}

export function textEvents(message) {
  return [
    ["response.created", { response: { status: "in_progress" } }],
    ["response.output_item.added", { output_index: 0, item: { ...message, content: [], status: "in_progress" } }],
    ...Array.from(message.content[0].text, delta => ["response.output_text.delta", { output_index: 0, delta }]),
    ["response.output_item.done", { output_index: 0, item: message }],
    ["response.completed", { response: {
      status: "completed", output: [message], error: null, incomplete_details: null,
      usage: { input_tokens: 10, output_tokens: 4, total_tokens: 14 },
    } }],
  ];
}

export class AcpClient {
  constructor(env = {}) {
    this.nextId = 1;
    this.pending = new Map();
    this.notifications = [];
    this.buffer = "";
    this.stderr = "";
    this.proc = spawn(
      pimBin,
      ["acp"],
      { env: { ...process.env, ...env }, stdio: ["pipe", "pipe", "pipe"] },
    );
    this.proc.stderr.on("data", chunk => { this.stderr += chunk; });
    this.proc.on("close", code => {
      for (const { reject } of this.pending.values()) {
        reject(new Error("pim exited " + code + ": " + this.stderr));
      }
    });
    this.proc.stdout.setEncoding("utf8");
    this.proc.stdout.on("data", chunk => {
      this.buffer += chunk;
      while (true) {
        const index = this.buffer.indexOf("\n");
        if (index < 0) break;
        const line = this.buffer.slice(0, index);
        this.buffer = this.buffer.slice(index + 1);
        if (!line.trim()) continue;
        const obj = JSON.parse(line);
        if (obj.id !== undefined && this.pending.has(obj.id)) {
          const { resolve, reject } = this.pending.get(obj.id);
          this.pending.delete(obj.id);
          if (obj.error) reject(new Error(JSON.stringify(obj.error)));
          else resolve(obj.result);
        } else if (obj.method) {
          this.notifications.push(obj);
        }
      }
    });
  }
  request(method, params) {
    const id = this.nextId++;
    const promise = new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    return promise;
  }
  updates(sessionId) {
    return this.notifications
      .filter(n => n.method === "session/update" && (!sessionId || n.params.sessionId === sessionId))
      .map(n => n.params.update);
  }
  async close() {
    if (this.proc.exitCode !== null) return;
    this.proc.stdin.end();
    await new Promise(resolve => {
      if (this.proc.exitCode !== null) resolve();
      else this.proc.once("close", resolve);
    });
  }
}

export async function waitUntil(predicate, message, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for: " + message);
}
