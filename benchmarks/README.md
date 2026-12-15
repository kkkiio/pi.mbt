# Benchmarks

## Terminal-Bench 2.1 via harbor

`harbor/pim_agent.py` is a harbor agent adapter that runs pim inside task
environments. pim is a single-file native executable, so the adapter uploads
the CI-built binary (`PIM_BINARY`) instead of installing a package, and injects
`DEEPSEEK_API_KEY` into the agent process env only.

Session journals land in `/logs/agent/pim/sessions` inside the environment and
are collected via `--agent-include-logs "pim/**"`, so every trial artifact
includes the pi v3 JSONL journal for analysis.

### Cloud (GitHub Actions)

`.github/workflows/terminal-bench.yml` runs one matrix job per task: GitHub
Actions dispatches, and each job's `harbor run` sees a single task on a clean
`ubuntu-latest` runner. Dispatch inputs:

- `tasks_json`: JSON array of task names, e.g. `["fix-git","regex-log"]`
- `max_parallel`: max concurrent jobs (default 8, DeepSeek rate-limit headroom)
- `agent_timeout_multiplier`: fraction of the official agent time budget

Each job uploads `tb-result-<task>` (harbor jobs-dir tree, including the
trial's `result.json` and the pim journal). Aggregate a run locally:

```bash
gh run download <run-id> -D /tmp/tb-results -p 'tb-result-*'
uv run benchmarks/aggregate.py /tmp/tb-results
```

Requires the `DEEPSEEK_API_KEY` repository secret.

### Local

```bash
moon build --release
moon install --bin /tmp/pim-bin ./cmd/pim
PYTHONPATH=. harbor run \
  -d terminal-bench/terminal-bench-2-1 \
  -a benchmarks.harbor.pim_agent:Pim \
  -m deepseek/deepseek-v4-flash \
  --ae PIM_BINARY=/tmp/pim-bin/pim \
  --ae DEEPSEEK_API_KEY="$DEEPSEEK_API_KEY" \
  -i "hello-world" -n 1
```

Known limitation: the CI workflow builds the native Linux binary on
`ubuntu-latest`; musl-based task images (alpine) may require a compatible
toolchain build. Terminal-Bench 2.1 task images are glibc-based.
