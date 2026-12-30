# Trajectory Snapshot

Renders agent conversations (`@agent_loop.AgentMessage`), session journals (`@agent_session.SessionEntry`), the assembled system prompt, and model-facing tools into a deterministic, human-readable YAML snapshot. Designed for **snapshot testing** and **LLM trajectory demonstrations**.

## Why `@trajectory_snapshot`?

Raw session journals and message structs contain volatile or noisy fields—timestamps, random entry/call IDs, provider replay signatures, token usage records, and base64 image blobs—and escape multi-line strings as JSON. `@trajectory_snapshot` projects only the semantic trajectory:

- **Deterministic**: Omits timestamps, IDs, signatures, and usage metadata so snapshots stay stable across runs.
- **Model-facing context**: Shows the assembled `system_prompt`, the `tools` exposed to the model (`kind: function` with name/description/parameters and `kind: hosted`), and the conversation `messages` in order.
- **Readable multi-line blocks**: Renders markdown replies, `thinking` traces, `codemode` JavaScript source (`code: |-`), and tool outputs as literal YAML blocks instead of escaped JSON strings.
- **Structured tool data**: Tool arguments and hosted results render as native YAML values, including nested objects and arrays.
- **Codemode-aware**: Extracts `codemode` `{ "code": "..." }` arguments into a `code` block and summarizes nested sandbox tool calls (`name(args) -> status`) under `calls:`.
- **Journal-aware**: `Snapshot::from_entries` automatically applies `ContextEdit` omissions (such as discarded auto-retry turns) before rendering.
- **Compact**: Collapses plain single-block assistant replies to `- assistant: ...` and replaces inline image payloads with `![image](<mime_type>)`.

## API

- `Snapshot::new(messages~, system_prompt~, tools~, hosted_tools~) -> Snapshot`
  Builds a snapshot from conversation messages and model-facing context. Empty sections are omitted from YAML.
- `Snapshot::from_entries(entries, system_prompt~, tools~, hosted_tools~) -> Snapshot`
  Projects active messages from session journal entries (applying `ContextEdit` omissions) and builds a snapshot.
- `Snapshot::to_yaml(self) -> String`
  Renders the snapshot as YAML. An empty snapshot renders as `{}`.

## Usage

### 1. Snapshot Testing

Pair `@trajectory_snapshot` with MoonBit's `inspect` to assert multi-turn agent behavior, tool invocations, and error recovery in black-box tests:

```mbt nocheck
///|
test "agent trajectory snapshot" {
  let journal = @agent_session.InMemorySessionJournal()
  // ... run session against FauxLLM or a scripted tool ...
  inspect(
    @trajectory_snapshot.Snapshot::from_entries(journal.get_entries()).to_yaml(),
    content=(
      #|messages:
      #|  - user: run command
      #|
      #|  - assistant:
      #|      - tool_call: bash
      #|        args:
      #|          command: exit 2
      #|
      #|  - tool_result: bash
      #|    is_error: true
      #|    output: Command exited with code 2
      #|
      #|  - assistant: Command failed with exit code 2.
      #|
    ),
  )
}
```

Include the system prompt and tools by passing them to `Snapshot::from_entries` or `Snapshot::new`:

```mbt nocheck
let snapshot = @trajectory_snapshot.Snapshot::from_entries(
  journal.get_entries(),
  system_prompt=session.system_prompt(),
  tools=session.tool_definitions(),
  hosted_tools=session.hosted_tools(),
)
println(snapshot.to_yaml())
```

For real-sandbox codemode trajectories, construct the codemode tool factory with an injected measurement clock such as `now=() => 0L` (or a manually advanced `Ref[Int64]`). This makes the host-rendered `Wall time` header and codemode duration fields stable without normalizing the snapshot or replacing the `VmChannel` with a fake. The script and nested tools still have to be deterministic themselves: this clock does not control `Date.now`, `Math.random`, async sleeps, execution deadlines, or timing text produced inside another tool.

### 2. LLM Trajectory Demos

Print the full trajectory of an example or benchmark run (see [`examples/github_issues_codemode`](../../examples/github_issues_codemode/main.mbt)):

```mbt nocheck
let journal = @agent_session.InMemorySessionJournal()
let session = @coding_agent.new_coding_session(llm, cwd~, journal~)
session.prompt([
  {
    content: [@agent_loop.InputMessageContent::Text("Count open issues by label")],
    timestamp: @env.now(),
  },
])
println(
  @trajectory_snapshot.Snapshot::from_entries(
    journal.get_entries(),
    system_prompt=session.system_prompt(),
    tools=session.tool_definitions(),
    hosted_tools=session.hosted_tools(),
  ).to_yaml(),
)
```

Sample output:

```yaml
system_prompt: |
  You are an expert coding assistant operating inside pi, ...

tools:
  - kind: function
    name: codemode
    description: Run JavaScript in a sandboxed VM ...
    parameters:
      type: object
      required:
        - code
      properties:
        code:
          type: string

  - kind: hosted
    name: web_search

messages:
  - user: Count open issues by label

  - assistant:
      - thinking: Use codemode to paginate issues and aggregate counts in JS.
      - text: I will run a script to fetch and group the issues.
      - tool_call: codemode
        code: |-
          const issues = await tools.list_issues({ page: 1 });
          console.log(issues.length);
          return { bug: 3, enhancement: 5 };

  - tool_result: codemode
    calls:
      - list_issues({"page":1}) -> ok
    output: |-
      Script completed
      Wall time 1.4 seconds
      Output:
      {"bug":3,"enhancement":5}
      <console_output>
      8
      </console_output>

  - assistant: |-
      Here is the summary:

      - **enhancement**: 5
      - **bug**: 3
```
