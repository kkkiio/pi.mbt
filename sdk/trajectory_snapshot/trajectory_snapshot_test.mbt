///|
test "from_messages formats user, markdown assistant, and codemode tool calls" {
  let messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::User({
      content: [
        @agent_loop.InputMessageContent::Text("Count open issues by label"),
      ],
      timestamp: 1000,
    }),
    @agent_loop.AgentMessage::Assistant({
      content: [
        @agent_loop.GenerationMessageContent::Thinking(
          "Use codemode to paginate issues and aggregate counts in JS.",
          signature={},
        ),
        @agent_loop.GenerationMessageContent::Text(
          "I will run a script to fetch and group the issues.",
          signature={},
        ),
        @agent_loop.GenerationMessageContent::ToolCall(
          {
            id: "call_1",
            name: "codemode",
            arguments: {
              "code": "const issues = await tools.list_issues({ page: 1 });\nconsole.log(issues.length);\nreturn { bug: 3, enhancement: 5 };",
            },
            provider_executed: false,
          },
          signature={},
        ),
      ],
      api: "openai-responses",
      provider: "deepseek",
      model: "deepseek-v4-flash",
      stop_reason: @agent_loop.StopReason::ToolUse,
      error_message: None,
      usage: None,
      timestamp: 1001,
    }),
    @agent_loop.AgentMessage::ToolResult({
      tool_call_id: "call_1",
      tool_name: "codemode",
      content: [
        @agent_loop.InputMessageContent::Text(
          "Script completed\nWall time 1.4 seconds\nOutput:\n{\"bug\":3,\"enhancement\":5}\n<console_output>\n8\n</console_output>",
        ),
      ],
      details: Some({
        "calls": [
          {
            "id": "call_1/1",
            "name": "list_issues",
            "args": "{\"page\":1}",
            "status": "ok",
            "durationMs": 320,
          },
        ],
      }),
      usage: None,
      is_error: false,
      timestamp: 1002,
    }),
    @agent_loop.AgentMessage::Assistant({
      content: [
        @agent_loop.GenerationMessageContent::Text(
          "Here is the summary:\n\n- **enhancement**: 5\n- **bug**: 3",
          signature={},
        ),
      ],
      api: "openai-responses",
      provider: "deepseek",
      model: "deepseek-v4-flash",
      stop_reason: @agent_loop.StopReason::Stop,
      error_message: None,
      usage: None,
      timestamp: 1003,
    }),
  ]
  inspect(
    @trajectory_snapshot.Snapshot::new(messages~).to_yaml(),
    content=(
      #|messages:
      #|  - user: Count open issues by label
      #|
      #|  - assistant:
      #|      - thinking: Use codemode to paginate issues and aggregate counts in JS.
      #|      - text: I will run a script to fetch and group the issues.
      #|      - tool_call: codemode
      #|        code: |-
      #|          const issues = await tools.list_issues({ page: 1 });
      #|          console.log(issues.length);
      #|          return { bug: 3, enhancement: 5 };
      #|
      #|  - tool_result: codemode
      #|    calls:
      #|      - list_issues({"page":1}) -> ok
      #|    output: |-
      #|      Script completed
      #|      Wall time 1.4 seconds
      #|      Output:
      #|      {"bug":3,"enhancement":5}
      #|      <console_output>
      #|      8
      #|      </console_output>
      #|
      #|  - assistant: |-
      #|      Here is the summary:
      #|
      #|      - **enhancement**: 5
      #|      - **bug**: 3
      #|
    ),
  )
}

///|
test "from_entries respects context_edit and surfaces tool_result is_error and assistant errors" {
  let entries : Array[@agent_session.SessionEntry] = [
    {
      id: "e1",
      parent_id: None,
      timestamp: 1000,
      content: @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::User({
          content: [@agent_loop.InputMessageContent::Text("run command")],
          timestamp: 1000,
        }),
      ),
    },
    {
      id: "e2",
      parent_id: Some("e1"),
      timestamp: 1001,
      content: @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::Assistant({
          content: [],
          api: "openai-responses",
          provider: "deepseek",
          model: "deepseek-v4-flash",
          stop_reason: @agent_loop.StopReason::Error,
          error_message: Some("503 overloaded"),
          usage: None,
          timestamp: 1001,
        }),
      ),
    },
    {
      id: "e3",
      parent_id: Some("e2"),
      timestamp: 1002,
      content: @agent_session.SessionEntryContent::ContextEdit(target_id="e2"),
    },
    {
      id: "e4",
      parent_id: Some("e3"),
      timestamp: 1003,
      content: @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::Assistant({
          content: [
            @agent_loop.GenerationMessageContent::ToolCall(
              {
                id: "call_bash",
                name: "bash",
                arguments: { "command": "exit 2" },
                provider_executed: false,
              },
              signature={},
            ),
          ],
          api: "openai-responses",
          provider: "deepseek",
          model: "deepseek-v4-flash",
          stop_reason: @agent_loop.StopReason::ToolUse,
          error_message: None,
          usage: None,
          timestamp: 1003,
        }),
      ),
    },
    {
      id: "e5",
      parent_id: Some("e4"),
      timestamp: 1004,
      content: @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::ToolResult({
          tool_call_id: "call_bash",
          tool_name: "bash",
          content: [
            @agent_loop.InputMessageContent::Text("Command exited with code 2"),
          ],
          details: None,
          usage: None,
          is_error: true,
          timestamp: 1004,
        }),
      ),
    },
    {
      id: "e6",
      parent_id: Some("e5"),
      timestamp: 1005,
      content: @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::Assistant({
          content: [],
          api: "openai-responses",
          provider: "deepseek",
          model: "deepseek-v4-flash",
          stop_reason: @agent_loop.StopReason::Error,
          error_message: Some("401 unauthorized"),
          usage: None,
          timestamp: 1005,
        }),
      ),
    },
  ]
  inspect(
    @trajectory_snapshot.Snapshot::from_entries(entries).to_yaml(),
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
      #|  - assistant:
      #|      - stop_reason: error
      #|        error_message: 401 unauthorized
      #|
    ),
  )
}

///|
test "from_messages renders hosted web search and web fetch calls" {
  let messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::User({
      content: [
        @agent_loop.InputMessageContent::Text(
          "Summarize https://example.com in one sentence",
        ),
      ],
      timestamp: 1000,
    }),
    @agent_loop.AgentMessage::Assistant({
      content: [
        @agent_loop.GenerationMessageContent::ToolCall(
          {
            id: "srvtoolu_rl_1",
            name: "web_fetch",
            arguments: { "type": "open_page", "url": "https://example.com" },
            provider_executed: true,
          },
          signature=null,
        ),
        @agent_loop.GenerationMessageContent::HostedToolResult({
          tool_call_id: "srvtoolu_rl_1",
          tool_name: "web_fetch",
          result: {
            "id": "srvtoolu_rl_1",
            "status": "completed",
            "url": "https://example.com",
            "title": "Example Domain",
            "page": {
              "published_at": "2026-11-04T16:00:00+00:00",
              "time": "12:34:56",
              "links": [],
              "next": null,
            },
          },
        }),
        @agent_loop.GenerationMessageContent::ToolCall(
          {
            id: "ws_1",
            name: "web_search",
            arguments: { "type": "search", "queries": ["example.com"] },
            provider_executed: true,
          },
          signature=null,
        ),
        @agent_loop.GenerationMessageContent::HostedToolResult({
          tool_call_id: "ws_1",
          tool_name: "web_search",
          result: {
            "id": "ws_1",
            "status": "failed",
            "error_code": "unavailable",
            "action": { "type": "search", "queries": ["example.com"] },
          },
        }),
        @agent_loop.GenerationMessageContent::Text(
          "The example.com domain is reserved for documentation.",
          signature={},
        ),
      ],
      api: "openai-responses",
      provider: "deepseek",
      model: "deepseek-flash",
      stop_reason: @agent_loop.StopReason::Stop,
      error_message: None,
      usage: None,
      timestamp: 1001,
    }),
  ]
  inspect(
    @trajectory_snapshot.Snapshot::new(messages~).to_yaml(),
    content=(
      #|messages:
      #|  - user: Summarize https://example.com in one sentence
      #|
      #|  - assistant:
      #|      - tool_call: web_fetch
      #|        args:
      #|          url: https://example.com
      #|          type: open_page
      #|      - hosted_tool_result: web_fetch
      #|        result:
      #|          id: srvtoolu_rl_1
      #|          url: https://example.com
      #|          page:
      #|            next: null
      #|            time: "12:34:56"
      #|            links: []
      #|            published_at: "2026-11-04T16:00:00+00:00"
      #|          title: Example Domain
      #|          status: completed
      #|      - tool_call: web_search
      #|        args:
      #|          type: search
      #|          queries:
      #|            - example.com
      #|      - hosted_tool_result: web_search
      #|        result:
      #|          id: ws_1
      #|          action:
      #|            type: search
      #|            queries:
      #|              - example.com
      #|          status: failed
      #|          error_code: unavailable
      #|      - text: The example.com domain is reserved for documentation.
      #|
    ),
  )
}

///|
fn yaml_map(yaml : @yaml.Yaml) -> Map[String, @yaml.Yaml] raise {
  guard yaml is @yaml.Yaml::Map(map) else { fail("expected YAML mapping") }
  map
}

///|
fn yaml_string(yaml : @yaml.Yaml) -> String raise {
  guard yaml is @yaml.Yaml::String(text) else { fail("expected YAML string") }
  text
}

///|
test "snapshot renders system prompt, tools, and messages in order" {
  let tool = @agent_loop.ToolDefinition::{
    name: "bash",
    description: "Execute a bash command.",
    parameters: {
      "type": "object",
      "properties": {
        "command": { "type": "string", "description": "Shell command" },
        "timeout": { "type": "integer" },
      },
      "required": ["command"],
    },
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
  }
  let messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::User({
      content: [@agent_loop.InputMessageContent::Text("run it")],
      timestamp: 1,
    }),
  ]
  let snapshot = @trajectory_snapshot.Snapshot::new(
    messages~,
    system_prompt="You are an expert coding assistant.\n",
    tools=[tool],
    hosted_tools=[@agent_loop.HostedTool::WebSearch],
  )
  inspect(
    snapshot.to_yaml(),
    content=(
      #|system_prompt: |
      #|  You are an expert coding assistant.
      #|
      #|tools:
      #|  - kind: function
      #|    name: bash
      #|    description: Execute a bash command.
      #|    parameters:
      #|      type: object
      #|      required:
      #|        - command
      #|      properties:
      #|        command:
      #|          type: string
      #|          description: Shell command
      #|        timeout:
      #|          type: integer
      #|
      #|  - kind: hosted
      #|    name: web_search
      #|
      #|messages:
      #|  - user: run it
      #|
    ),
  )
}

///|
fn snapshot_yaml_property(
  input : (String, String, String, String, String),
) -> Bool raise {
  let (system_prompt, tool_name, tool_description, user_text, assistant_text) = input
  let tool = @agent_loop.ToolDefinition::{
    name: tool_name,
    description: tool_description,
    parameters: {
      "type": "object",
      "properties": { "command": { "type": "string" } },
      "required": ["command"],
    },
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
  }
  let messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::User({
      content: [@agent_loop.InputMessageContent::Text(user_text)],
      timestamp: 1,
    }),
    @agent_loop.AgentMessage::Assistant({
      content: [
        @agent_loop.GenerationMessageContent::Text(assistant_text, signature={}),
      ],
      api: "openai-responses",
      provider: "deepseek",
      model: "deepseek-v4-flash",
      stop_reason: @agent_loop.StopReason::Stop,
      error_message: None,
      usage: None,
      timestamp: 2,
    }),
  ]
  let snapshot = @trajectory_snapshot.Snapshot::new(
    messages~,
    system_prompt~,
    tools=[tool],
    hosted_tools=[@agent_loop.HostedTool::WebSearch],
  )
  let yaml = snapshot.to_yaml()
  let docs = @yaml.Yaml::load_from_string(yaml) catch {
    _ => fail("invalid YAML\n\{yaml}")
  }
  guard docs is [doc] else { fail("expected one YAML document\n\{yaml}") }
  let root = yaml_map(doc)
  if !system_prompt.is_empty() {
    match root.get("system_prompt") {
      Some(value) =>
        if yaml_string(value) != system_prompt {
          fail("system_prompt mismatch\n\{yaml}")
        }
      None => fail("missing system_prompt\n\{yaml}")
    }
  }
  let tools = match root.get("tools") {
    Some(@yaml.Yaml::Array(items)) => items
    _ => fail("missing tools\n\{yaml}")
  }
  guard tools is [function_tool, hosted_tool] else {
    fail("expected two tools\n\{yaml}")
  }
  let function_map = yaml_map(function_tool)
  guard function_map.get("kind") is Some(@yaml.Yaml::String("function")) else {
    fail("expected function tool\n\{yaml}")
  }
  match function_map.get("name") {
    Some(value) =>
      if yaml_string(value) != tool_name {
        fail("tool name mismatch\n\{yaml}")
      }
    None => fail("missing tool name\n\{yaml}")
  }
  match function_map.get("description") {
    Some(value) =>
      if yaml_string(value) != tool_description {
        fail("tool description mismatch\n\{yaml}")
      }
    None => fail("missing tool description\n\{yaml}")
  }
  let hosted_map = yaml_map(hosted_tool)
  guard hosted_map.get("kind") is Some(@yaml.Yaml::String("hosted")) else {
    fail("expected hosted tool\n\{yaml}")
  }
  guard hosted_map.get("name") is Some(@yaml.Yaml::String("web_search")) else {
    fail("expected web_search\n\{yaml}")
  }
  let messages = match root.get("messages") {
    Some(@yaml.Yaml::Array(items)) => items
    _ => fail("missing messages\n\{yaml}")
  }
  guard messages is [user_yaml, assistant_yaml] else {
    fail("expected two messages\n\{yaml}")
  }
  let user_map = yaml_map(user_yaml)
  match user_map.get("user") {
    Some(value) =>
      if yaml_string(value) != user_text {
        fail("user text mismatch\n\{yaml}")
      }
    None => fail("missing user message\n\{yaml}")
  }
  let assistant_map = yaml_map(assistant_yaml)
  match assistant_map.get("assistant") {
    Some(value) =>
      if yaml_string(value) != assistant_text {
        fail("assistant text mismatch\n\{yaml}")
      }
    None => fail("missing assistant message\n\{yaml}")
  }
  true
}

///|
test "empty snapshot renders an empty YAML mapping" {
  inspect(@trajectory_snapshot.Snapshot::new().to_yaml(), content="{}\n")
}

///|
test "quickcheck: trajectory snapshot parses as YAML and preserves generated strings" {
  @quickcheck.check(snapshot_yaml_property, count=500)
}

///|
test "snapshot preserves trailing newlines and quotes YAML-resolved schema keys" {
  let tool = @agent_loop.ToolDefinition::{
    name: "schema",
    description: "schema tool",
    parameters: {
      "type": "object",
      "properties": {
        "True": { "type": "string" },
        "TRUE": { "type": "string" },
        "False": { "type": "boolean" },
        "Null": { "type": "string" },
      },
    },
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
  }
  let trajectory_messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::User({
      content: [@agent_loop.InputMessageContent::Text("foo\n\n")],
      timestamp: 1,
    }),
  ]
  let snapshot = @trajectory_snapshot.Snapshot::new(
    messages=trajectory_messages,
    system_prompt="system\n\n",
    tools=[tool],
  )
  let yaml = snapshot.to_yaml()
  let docs = @yaml.Yaml::load_from_string(yaml) catch {
    _ => fail("invalid YAML\n\{yaml}")
  }
  guard docs is [doc] else { fail("expected one YAML document\n\{yaml}") }
  let root = yaml_map(doc)
  match root.get("system_prompt") {
    Some(value) =>
      if yaml_string(value) != "system\n\n" {
        fail("system_prompt trailing newlines changed\n\{yaml}")
      }
    None => fail("missing system_prompt\n\{yaml}")
  }
  let tool_items = match root.get("tools") {
    Some(@yaml.Yaml::Array(items)) => items
    _ => fail("missing tools\n\{yaml}")
  }
  guard tool_items is [tool_yaml] else { fail("expected one tool\n\{yaml}") }
  let tool_map = yaml_map(tool_yaml)
  let parameters = match tool_map.get("parameters") {
    Some(value) => yaml_map(value)
    None => fail("missing parameters\n\{yaml}")
  }
  let properties = match parameters.get("properties") {
    Some(value) => yaml_map(value)
    None => fail("missing properties\n\{yaml}")
  }
  guard properties.get("True") is Some(_) else {
    fail("missing True key\n\{yaml}")
  }
  guard properties.get("TRUE") is Some(_) else {
    fail("missing TRUE key\n\{yaml}")
  }
  guard properties.get("False") is Some(_) else {
    fail("missing False key\n\{yaml}")
  }
  guard properties.get("Null") is Some(_) else {
    fail("missing Null key\n\{yaml}")
  }
  let message_items = match root.get("messages") {
    Some(@yaml.Yaml::Array(items)) => items
    _ => fail("missing messages\n\{yaml}")
  }
  guard message_items is [user_yaml] else {
    fail("expected one message\n\{yaml}")
  }
  let user_map = yaml_map(user_yaml)
  match user_map.get("user") {
    Some(value) =>
      if yaml_string(value) != "foo\n\n" {
        fail("message trailing newlines changed\n\{yaml}")
      }
    None => fail("missing user message\n\{yaml}")
  }
}

///|
test "structured tool arguments preserve YAML-like strings and nested arrays" {
  let snapshot = @trajectory_snapshot.Snapshot::new(messages=[
    Assistant({
      content: [
        ToolCall(
          {
            id: "schedule",
            name: "schedule",
            arguments: {
              "rows": [
                ["12:34:56", "on", "off", "yes", "no", true, false, null, 2],
                [{ "start": "01:02", "end": "03:04" }, {}, []],
              ],
            },
            provider_executed: false,
          },
          signature=null,
        ),
      ],
      api: "openai-responses",
      provider: "deepseek",
      model: "deepseek-v4-flash",
      stop_reason: ToolUse,
      error_message: None,
      usage: None,
      timestamp: 1,
    }),
  ])
  inspect(
    snapshot.to_yaml(),
    content=(
      #|messages:
      #|  - assistant:
      #|      - tool_call: schedule
      #|        args:
      #|          rows:
      #|            -
      #|              - "12:34:56"
      #|              - "on"
      #|              - "off"
      #|              - "yes"
      #|              - "no"
      #|              - true
      #|              - false
      #|              - null
      #|              - 2
      #|            -
      #|              - end: "03:04"
      #|                start: "01:02"
      #|              - {}
      #|              - []
      #|
    ),
  )
}

///|
test "block scalars preserve tabs and trailing whitespace" {
  let content = "first line\n\tindented\tcolumn\ntrailing space \ntrailing tab\t\n   leading spaces\n\nlast line"
  let messages : Array[@agent_loop.AgentMessage] = [
    @agent_loop.AgentMessage::ToolResult({
      tool_call_id: "call_1",
      tool_name: "js",
      content: [@agent_loop.InputMessageContent::Text(content)],
      details: None,
      usage: None,
      is_error: false,
      timestamp: 1,
    }),
  ]
  let yaml = @trajectory_snapshot.Snapshot::new(messages~).to_yaml()
  assert_true(yaml.contains("output: |-"), msg=yaml)
  let docs = @yaml.Yaml::load_from_string(yaml) catch {
    _ => fail("invalid YAML\n\{yaml}")
  }
  guard docs is [doc] else { fail("expected one YAML document\n\{yaml}") }
  let root = yaml_map(doc)
  let messages_yaml = match root.get("messages") {
    Some(@yaml.Yaml::Array(items)) => items
    _ => fail("missing messages\n\{yaml}")
  }
  guard messages_yaml is [tool_yaml] else {
    fail("expected one tool result\n\{yaml}")
  }
  let tool_map = yaml_map(tool_yaml)
  match tool_map.get("output") {
    Some(value) =>
      if yaml_string(value) != content {
        fail("output mismatch\n\{yaml}")
      }
    None => fail("missing output\n\{yaml}")
  }
}
