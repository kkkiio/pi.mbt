///|
pub const BASH_TOOL_NAME = "bash"

///|
pub fn new_bash_tool_definition(
  cwd~ : String = @env.current_dir().unwrap(),
  exec~ : async (BashExecParams) -> Int32 = local_bash_exec,
) -> @tools.ToolDefinition {
  {
    name: BASH_TOOL_NAME,
    label: BASH_TOOL_NAME,
    prompt_guidelines: ["Use bash for file operations like ls, rg, find"],
    description: "Execute a bash command in the current working directory. Returns stdout and stderr. Output is truncated to last 50 KiB. Optionally provide a timeout in seconds.",
    parameters: {
      "type": "object",
      "properties": {
        "command": {
          "type": "string",
          "description": "The bash command to execute",
        },
        "timeout": {
          "type": "integer",
          "description": "Optional timeout in seconds",
          "minimum": 1,
        },
      },
      "required": ["command"],
      "additionalProperties": false,
    },
    output_schema: Some(bash_output_schema),
    exposure: @tools.ToolExposure::Direct,
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execute: (_, input, on_update) => {
      execute_bash_tool(cwd, input, on_update, exec)
    },
  }
}

///|
let bash_output_schema : Json = {
  "type": "object",
  "properties": {
    "output": {
      "type": "string",
      "description": "Combined stdout and stderr, possibly truncated",
    },
    "truncated": { "type": "boolean" },
    "full_output_path": {
      "type": "string",
      "description": "Full output, when truncated",
    },
    "exit_code": { "type": "number" },
    "wall_time_seconds": { "type": "number" },
  },
  "required": ["output", "truncated", "exit_code", "wall_time_seconds"],
}

///|
pub(all) struct BashExecParams {
  command : String
  cwd : String
  timeout : Int32?
  /// Synchronous callback invoked on stdout and stderr chunks.
  on_data : ((BytesView) -> Unit)?
  override_envs : Map[String, String]
  inherit_env : Bool
}

///|
#derive(FromJson)
struct BashToolInput {
  command : String
  timeout : Int32?
}

///|
pub extend BashToolInput with @json.FromJson::{from_json}

///|
/// Failure mode of a bash execution (`TimedOut` or `Aborted`).
pub(all) suberror BashExecError {
  TimedOut(Int32)
  Aborted
}

///|
pub impl Show for BashExecError with fn output(self, logger) {
  match self {
    TimedOut(seconds) => logger.write_string("timeout:\{seconds}")
    Aborted => logger.write_string("aborted")
  }
}

///|
pub extend BashExecError with Show::{to_string, output}

///|
async fn execute_bash_tool(
  cwd : String,
  input : Json,
  update : @agent_loop.ToolExecUpdateCallback,
  exec : async (BashExecParams) -> Int32,
) -> @agent_loop.ToolResult {
  let args : BashToolInput = @json.from_json(input)
  guard !args.command.is_empty() else { fail("empty command") }
  if args.timeout is Some(t) && (t <= 0 || t > 2147483) {
    fail("invalid timeout")
  }
  let started = @async.now()
  let mut last = started - 100
  let mut output : Bytes = b""
  let mut truncated = false
  let limit = 51200
  let code = exec({
    command: args.command,
    cwd,
    timeout: args.timeout,
    override_envs: {},
    inherit_env: true,
    on_data: Some(chunk => {
      let n = output.length() + chunk.length()
      if n > limit {
        truncated = true
      }
      output = if chunk.length() >= limit {
        chunk[chunk.length() - limit:].to_owned()
      } else {
        output[@cmp.maximum(0, n - limit):].to_owned() + chunk.to_owned()
      }
      if @async.now() - last >= 100 {
        last = @async.now()
        update([Text(@utf8.decode_lossy(output))], { "truncated": truncated })
      }
    }),
  })
  let text = @utf8.decode_lossy(output)
  let status = if code == 0 { "" } else { "\nCommand exited with code \{code}" }
  let prefix = if truncated { "[Showing last 50 KiB]\n" } else { "" }
  {
    content: [Text(prefix + text + status)],
    details: { "truncated": truncated },
    is_error: code != 0,
    usage: None,
    structured_content: Some({
      "output": text,
      "exit_code": code,
      "truncated": truncated,
      "wall_time_seconds": (@async.now() - started).to_double() / 1000.0,
    }),
  }
}
