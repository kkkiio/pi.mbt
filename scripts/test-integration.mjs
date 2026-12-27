import { spawn } from "node:child_process";
import { readdirSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = fileURLToPath(new URL("..", import.meta.url));
const integrationDir = fileURLToPath(new URL("../tests/integration", import.meta.url));
const pimBin = process.env.PIM_BIN ?? resolve(
  repoRoot,
  "_build/native/debug/build/cmd/pim/pim.exe",
);
const tests = readdirSync(integrationDir)
  .filter(name => name.endsWith("-cli.mjs"))
  .sort();
if (tests.length === 0) {
  console.error("no integration tests found");
  process.exit(1);
}

const extraArgs = new Map([
  ["json-cli.mjs", [[], ["bash,codemode"], ["bash,web_search"], ["bash,web_fetch"]]],
]);

for (const name of tests) {
  for (const args of extraArgs.get(name) ?? [[]]) {
    const label = args.length ? `${name} ${args.join(" ")}` : name;
    const code = await new Promise((resolveExit, reject) => {
      const child = spawn(
        process.execPath,
        [resolve(integrationDir, name), ...args],
        {
          cwd: repoRoot,
          env: { ...process.env, PIM_BIN: pimBin },
          stdio: "inherit",
        },
      );
      child.on("error", reject);
      child.on("close", resolveExit);
    });
    if (code !== 0) {
      console.error(`${label} failed with exit code ${code}`);
      process.exit(code ?? 1);
    }
  }
}
