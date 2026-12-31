///|
priv struct CuaTurn {
  id : String
  started_at_unix_ms : UInt64
}

///|
fn cua_repl_meta(
  session_id : String,
  turn : CuaTurn?,
  call_id : String,
) -> Json? {
  match turn {
    None => None
    Some(turn) =>
      Some({
        "callId": call_id,
        "sessionId": session_id,
        "threadId": session_id,
        "x-codex-turn-metadata": {
          "session_id": session_id,
          "thread_id": session_id,
          "turn_id": turn.id,
          "auto_review_enabled": false,
          "node_repl_auto_review_required": false,
          "node_repl_disabled": false,
          "turn_started_at_unix_ms": Json::number(
            turn.started_at_unix_ms.to_double(),
          ),
        },
        "openai/confirmation_policies": {},
      })
  }
}

///|
fn find_tool_binding(
  bindings : Array[@mcp.McpToolBinding],
  name : String,
) -> @mcp.McpToolBinding? {
  for binding in bindings {
    if binding.tool.name == name {
      return Some(binding)
    }
  }
  None
}

///|
fn tool_exposure_map() -> Map[String, @mcp.McpExposure] {
  let exposures : Map[String, @mcp.McpExposure] = Map([])
  exposures.set("js", @mcp.McpExposure::Direct)
  exposures.set("js_reset", @mcp.McpExposure::Direct)
  exposures
}

///|
/// One session's cua_repl connection: its tools, event listener, and cleanup.
pub struct CuaReplSession {
  tools : Array[@tools.ToolDefinition]
  close : (async () -> Unit)?
  listener : (async (@agent_session.AgentSessionEvent) -> Unit)?
}

///|
/// Opens an independent cua_repl MCP connection for one session.
/// Discovery or connection failures are reported through `options.on_error`
/// and return an empty session with no tools or lifecycle hooks.
pub async fn open_session(
  group~ : @async.TaskGroup,
  session_id~ : String,
  options~ : CuaReplOptions = CuaReplOptions::new(),
) -> CuaReplSession {
  let runtime : CuaReplRuntime? = Some(discover_runtime(options~)) catch {
    CuaReplError(message) => {
      (options.on_error)("cua_repl: \{message}")
      None
    }
  }
  match runtime {
    None => { tools: [], close: None, listener: None, }
    Some(runtime) => {
      let (command, args) = stdio_command(runtime, shim_mode=options.shim_mode)
      let config = @mcp_local.LocalMcpServerConfig::{
        name: "cua_repl",
        description: "ChatGPT computer use REPL",
        enabled: true,
        timeout_seconds: options.timeout_seconds,
        command,
        args,
        env: runtime.env,
        cwd: None,
        exposure: @mcp.McpExposure::Hidden,
        tool_exposure: tool_exposure_map(),
      }
      let current_turn : Ref[CuaTurn?] = Ref(None)
      let last_turn : Ref[CuaTurn?] = Ref(None)
      let meta : @mcp.McpServerMetaProvider = fn(server, _tool_name, call_id) {
        if server == "cua_repl" {
          let turn = if call_id.has_prefix("turn-ended-") {
            last_turn.val
          } else {
            current_turn.val
          }
          cua_repl_meta(session_id, turn, call_id)
        } else {
          None
        }
      }
      let manager = @mcp_local.LocalMcpManager::connect([config], group~, meta~)
      for message in manager.errors() {
        (options.on_error)(message)
      }
      let turn_ended = find_tool_binding(manager.bindings(), "turn_ended")
      let pending : Array[@async.Task[Unit]] = []
      let listener : async (@agent_session.AgentSessionEvent) -> Unit = async fn(
        event,
      ) {
        match event {
          @agent_session.AgentSessionEvent::Loop(
            @agent_loop.AgentEvent::AgentStart,
          ) =>
            if current_turn.val is None {
              let now = @env.now()
              current_turn.val = Some(CuaTurn::{
                id: "turn-\{now}-\{@random.Rand().uint64()}",
                started_at_unix_ms: now,
              })
            }
          @agent_session.AgentSessionEvent::AgentSettled(aborted~) => {
            let turn = current_turn.val
            current_turn.val = None
            last_turn.val = turn
            match (turn, turn_ended) {
              (Some(turn), Some(binding)) => {
                let hook = if aborted { "Interrupt" } else { "Stop" }
                let params : Json = {
                  "hook_event_name": hook,
                  "session_id": session_id,
                  "turn_id": turn.id,
                }
                let call_id = "turn-ended-\{turn.id}"
                let task = group.spawn(allow_failure=true, () => {
                  @async.protect_from_cancel(async fn() {
                    let _ : Result[Unit, Error] = try {
                      ignore((binding.call)(call_id, params))
                      Ok(())
                    } catch {
                      err => Err(err)
                    }
                  })
                })
                pending.push(task)
              }
              _ => ()
            }
            @async.pause()
          }
          _ => ()
        }
      }
      {
        tools: manager.tools(),
        close: Some(async fn() {
          let wait_pending = async fn() {
            for task in pending {
              let _ = task.wait() catch { _ => () }
            }
          }
          ignore(@async.with_timeout_opt(5000, () => wait_pending()))
          manager.close()
        }),
        listener: Some(listener),
      }
    }
  }
}
