///|
/// Name of the adapter-owned plan tool.
pub const PLAN_TOOL_NAME = "plan"

///|
const PLAN_ID = "plan"

///|
const PLAN_TITLE_MAX_CHARS = 48

///|
fn plan_slug(title : String) -> String {
  let slug = StringBuilder()
  let mut pending_separator = false
  for ch in title.to_lower() {
    if slug.to_string().length() >= PLAN_TITLE_MAX_CHARS {
      break
    }
    if (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') {
      if pending_separator && slug.to_string() != "" {
        slug.write_char('-')
      }
      pending_separator = false
      slug.write_char(ch)
    } else if slug.to_string() != "" {
      pending_separator = true
    }
  }
  slug.to_string()
}

///|
fn plan_file_name(title : String) -> String {
  let slug = plan_slug(title)
  if slug.is_empty() {
    "PLAN.md"
  } else {
    "\{slug}-plan.md"
  }
}

///|
fn plans_dir_path(session_dir : String?, session_id : String) -> String? {
  match session_dir {
    Some(dir) => Some("\{dir}/plans/\{session_id}")
    None => None
  }
}

///|
fn plan_file_path(plans_dir : String?, title : String) -> String? {
  match plans_dir {
    Some(dir) => {
      let path = "\{dir}/\{plan_file_name(title)}"
      if path.has_prefix("/") {
        Some(path)
      } else {
        Some("\{@env.current_dir().unwrap_or(".")}/\{path}")
      }
    }
    None => None
  }
}

///|
fn parse_plan_args(json : Json) -> (String, String)? {
  guard json is { "content": String(content), .. } else { return None }
  let title = match json {
    { "title": String(title), .. } => title
    _ => ""
  }
  Some((title, content))
}

///|
fn plan_session_update(
  plans_dir : String?,
  title : String,
  content : String,
) -> @acp_v2.SessionUpdate {
  @acp_v2.SessionUpdate::PlanUpdate(
    plan_id=PLAN_ID,
    content~,
    path=plan_file_path(plans_dir, title),
  )
}

///|
/// Builds the `plan` tool bound to one session.
/// `session_dir` resolves the `<dir>/plans/<session_id>` draft area and
/// `session_id` scopes it so concurrent sessions never share plan files;
/// `None` session persistence disables the file write and the plan
/// travels without a path.
pub fn new_plan_tool_definition(
  session_dir : String?,
  session_id : String,
) -> @tools.ToolDefinition {
  let plans_dir = plans_dir_path(session_dir, session_id)
  @tools.ToolDefinition::new(
    name=PLAN_TOOL_NAME,
    label="Plan",
    exposure=@tools.ToolExposure::ModelOnly,
    prompt_guidelines=[
      "When asked to research and produce a plan, call `plan` with the complete plan in Markdown, then stop and wait for review",
    ],
    description="Record a plan for the user to review. `content` is the complete plan as Markdown and replaces any previous plan; `title` is a short name that becomes the file name. After calling this tool, stop and wait for the user's feedback before implementing anything.",
    parameters={
      "type": "object",
      "properties": {
        "title": { "type": "string", "description": "Short plan title" },
        "content": {
          "type": "string",
          "description": "Complete plan in Markdown",
        },
      },
      "required": ["content"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      guard parse_plan_args(input) is Some((title, content)) else {
        fail("plan requires a string `content` argument")
      }
      match plan_file_path(plans_dir, title) {
        Some(path) => {
          @coding_agent.create_dir(plans_dir.unwrap()) catch {
            err => fail(err.to_string())
          }
          @coding_agent.write_bytes_file(path, @utf8.encode(content)) catch {
            err => fail(err.to_string())
          }
          @agent_loop.ToolResult::{
            content: [
              @agent_loop.InputMessageContent::Text(
                "Plan saved to \{path}. It is shown to the user; wait for their review before implementing.",
              ),
            ],
            details: { "path": Json::string(path) },
            is_error: false,
            structured_content: None,
            usage: None,
          }
        }
        None =>
          @agent_loop.ToolResult::{
            content: [
              @agent_loop.InputMessageContent::Text(
                "Plan recorded. It is shown to the user; wait for their review before implementing.",
              ),
            ],
            details: {},
            is_error: false,
            structured_content: None,
            usage: None,
          }
      }
    },
  )
}
