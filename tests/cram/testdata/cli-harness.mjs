import http from "node:http";
import { spawn } from "node:child_process";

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
  const child = spawn(
    process.env.MOON_BIN || "moon",
    ["run", "--target", "native", "cmd/pim", "--", ...args],
    {
      env: {
        ...process.env,
        DEEPSEEK_BASE_URL: `http://127.0.0.1:${port}`,
        ...env,
      },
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
