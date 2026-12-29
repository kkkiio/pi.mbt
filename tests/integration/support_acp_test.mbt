///|
/// A running pim acp process plus its JSON-RPC client and notification log.
priv struct AcpClient {
  proc : @process.Process
  client : @jsonrpc.Client
  notifications : Array[Json]
  mut stderr : String
  mut closed : Bool
}

///|
async fn start_acp(
  group : @async.TaskGroup,
  args : Array[String],
  env : Map[String, String],
  cwd : String,
) -> AcpClient {
  let proc = @process.spawn(
    group,
    pim_bin(),
    args,
    extra_env=env,
    inherit_env=true,
    stdin=FeedFromParent,
    stdout=Collect,
    stderr=Collect,
    cwd~,
    no_wait=true,
  )
  let transport = @ndjson.NdjsonTransport(proc.stdout.text, proc.stdin.text, on_close=fn() {
    ()
  })
  let client = @jsonrpc.Client(transport)
  let notifications : Array[Json] = []
  client.set_notification_handler((method_name, params) => {
    notifications.push({ "method": method_name, "params": params })
  })
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    client.run_message_pump()
  })
  group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
  { proc, client, notifications, stderr: "", closed: false, }
}

///|
async fn AcpClient::request(
  self : AcpClient,
  method_name : String,
  params : Json,
) -> Json {
  self.client.request(method_=method_name, params~)
}

///|
/// Session updates for one session id.
fn AcpClient::updates(self : AcpClient, session_id : String) -> Array[Json] {
  let out : Array[Json] = []
  for notification in self.notifications {
    if notification
      is {
        "method": "session/update",
        "params": { "sessionId": String(sid), "update": update, .. },
        ..
      } &&
      sid == session_id {
      out.push(update)
    }
  }
  out
}

///|
/// Closes child stdin, waits for exit, and collects stderr.
async fn AcpClient::shutdown(self : AcpClient) -> Int32 {
  if self.closed {
    return 0
  }
  self.closed = true
  self.proc.stdin.close()
  let code = self.proc.wait() catch { _ => -1 }
  self.stderr = self.proc.stderr.text.read_all() catch { _ => "" }
  self.client.close()
  code
}

///|
async fn AcpClient::initialize_v2(self : AcpClient) -> Json {
  self.request("initialize", {
    "protocolVersion": 2,
    "info": { "name": "zed", "title": "Zed", "version": "1.0" },
    "capabilities": {},
  })
}

///|
async fn AcpClient::new_session(self : AcpClient, cwd : String) -> String {
  let result = self.request("session/new", { "cwd": cwd, "mcpServers": [] })
  match result {
    { "sessionId": String(id), .. } => id
    _ => fail("session/new returned no sessionId: " + result.stringify())
  }
}

///|
async fn AcpClient::prompt(
  self : AcpClient,
  session_id : String,
  text : String,
) -> Json {
  self.request("session/prompt", {
    "sessionId": session_id,
    "prompt": [{ "type": "text", "text": text }],
  })
}

///|
/// Polls predicate every 10 ms until it holds or timeout_ms elapses.
async fn wait_until(
  predicate : () -> Bool,
  label : String,
  timeout_ms~ : Int32 = 5000,
) -> Unit {
  let deadline = @async.now() + timeout_ms.to_int64()
  while @async.now() < deadline {
    if predicate() {
      return
    }
    @async.sleep(10)
  }
  fail("timed out waiting for: " + label)
}

///|
fn update_is(update : Json, kind : String) -> Bool {
  match update {
    { "sessionUpdate": String(k), .. } => k == kind
    _ => false
  }
}

///|
fn updates_of(updates : Array[Json], kind : String) -> Array[Json] {
  let out : Array[Json] = []
  for update in updates {
    if update_is(update, kind) {
      out.push(update)
    }
  }
  out
}

///|
fn is_idle_update(update : Json) -> Bool {
  match update {
    { "sessionUpdate": "state_update", "state": "idle", .. } => true
    _ => false
  }
}

///|
fn idle_count(updates : Array[Json]) -> Int32 {
  let mut count = 0
  for update in updates {
    if is_idle_update(update) {
      count += 1
    }
  }
  count
}

///|
async fn AcpClient::wait_idle(
  self : AcpClient,
  session_id : String,
  count~ : Int32 = 1,
) -> Unit {
  wait_until(
    () => idle_count(self.updates(session_id)) >= count,
    "idle state update",
  )
}

///|
/// Concatenated agent_message_chunk text of a session.
fn agent_text(updates : Array[Json]) -> String {
  let buf = StringBuilder()
  for update in updates {
    if update
      is {
        "sessionUpdate": "agent_message_chunk",
        "content": { "text": String(text), .. },
        ..
      } {
      buf.write_string(text)
    }
  }
  buf.to_string()
}

///|
priv struct PimOutput {
  code : Int32
  stdout : String
  stderr : String
}

///|
async fn run_pim(
  args : Array[String],
  env : Map[String, String],
  cwd : String,
) -> PimOutput {
  let result = @process.run(
    pim_bin(),
    args,
    extra_env=env,
    inherit_env=true,
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
    cwd~,
  )
  let stdout = result.stdout_text() catch { _ => "" }
  let stderr = result.stderr_text() catch { _ => "" }
  { code: result.exit_code, stdout, stderr, }
}

///|
/// Object field lookup that fails loudly on a missing key or non-object.
fn json_get(value : Json, key : String) -> Json raise {
  match value {
    Object(fields) =>
      match fields.get(key) {
        Some(found) => found
        None => fail("missing key " + key + " in " + value.stringify())
      }
    _ => fail("expected object, got " + value.stringify())
  }
}

///|
/// String field lookup that fails loudly on a non-string value.
fn json_str(value : Json, key : String) -> String raise {
  match json_get(value, key) {
    String(text) => text
    other => fail("expected string " + key + ": " + other.stringify())
  }
}

///|
/// True when some update has status equal to status.
fn has_status(updates : Array[Json], status : String) -> Bool {
  for update in updates {
    if update is { "status": String(found), .. } && found == status {
      return true
    }
  }
  false
}

///|
/// True when some update has status completed and content mentioning text.
fn has_completed_content(updates : Array[Json], text : String) -> Bool {
  for update in updates {
    if update is { "status": "completed", "content": content, .. } &&
      content.stringify().contains(text) {
      return true
    }
  }
  false
}

///|
/// First idle state update; fails when there is none.
fn first_idle(updates : Array[Json]) -> Json raise {
  for update in updates {
    if is_idle_update(update) {
      return update
    }
  }
  fail("no idle state update")
}

///|
/// True when some state update reports the given state.
fn has_state(updates : Array[Json], state : String) -> Bool {
  for update in updates {
    if update is { "sessionUpdate": "state_update", "state": String(found), .. } &&
      found == state {
      return true
    }
  }
  false
}

///|
/// True when the process pid still exists (kill -0 succeeds).
async fn process_alive(pid : Int32) -> Bool {
  let result = @process.run(
    "sh",
    ["-c", "kill -0 " + pid.to_string() + " 2>/dev/null"],
    stdin=Empty,
    stdout=Discard,
    stderr=Discard,
  )
  result.exit_code == 0
}

///|
/// Canonical path of dir via sh pwd -P.
async fn real_path(dir : String) -> String {
  let result = @process.run(
    "sh",
    ["-c", "cd '" + dir + "' && pwd -P"],
    stdin=Empty,
    stdout=Collect,
    stderr=Collect,
  )
  result.stdout_text().trim().to_owned()
}

///|
/// Non-empty lines of a text file.
fn non_empty_lines(text : String) -> Array[String] {
  let out : Array[String] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if !trimmed.is_empty() {
      out.push(trimmed.to_owned())
    }
  }
  out
}

///|
/// Text of the last user message in a request body.
fn last_user_text(body : Json) -> String {
  let texts = user_texts(body)
  if texts.is_empty() {
    ""
  } else {
    texts[texts.length() - 1]
  }
}

///|
/// Array element lookup that fails loudly on out of range or non-array.
fn json_array_get(value : Json, index : Int32) -> Json raise {
  match value {
    Array(items) =>
      if index >= 0 && index < items.length() {
        items[index]
      } else {
        fail("index out of range: " + index.to_string())
      }
    _ => fail("expected array, got " + value.stringify())
  }
}

///|
/// Length of a JSON array.
fn json_array_length(value : Json) -> Int32 raise {
  match value {
    Array(items) => items.length()
    _ => fail("expected array, got " + value.stringify())
  }
}

///|
/// Parses newline-delimited JSON text into an array of values.
fn parse_jsonl(text : String) -> Array[Json] raise {
  let out : Array[Json] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if !trimmed.is_empty() {
      out.push(@json.parse(trimmed))
    }
  }
  out
}

///|
/// Description text of the named local tool in a request body.
fn tool_description(body : Json, name : String) -> String {
  match body {
    { "tools": Array(tools), .. } =>
      for tool in tools {
        if tool
          is { "name": String(found), "description": String(description), .. } &&
          found == name {
          return description
        }
      }
    _ => ()
  }
  ""
}

///|
/// True when value is an object holding key.
fn json_has(value : Json, key : String) -> Bool {
  match value {
    Object(fields) =>
      match fields.get(key) {
        Some(_) => true
        None => false
      }
    _ => false
  }
}
