///|
/// Wraps caller-supplied text as a system prompt contributor appended after the built-in contributors.
///
/// `prompt` is included verbatim. A whitespace-only `prompt` yields an empty string so it is dropped from the assembled prompt.
pub fn additional_system_prompt_contributor(
  prompt~ : String,
) -> (ArrayView[String]) -> String {
  let text : String = prompt.trim().to_owned()
  _ => if text == "" { "" } else { text + "\n" }
}

///|
pub fn coding_assistant_system_prompt_contributor() -> (ArrayView[String]) -> String {
  _ => {
    "You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.\n"
  }
}

///|
priv struct Cache[K, V] {
  mut last : (K, V)?
  f : (K) -> V
}

///|
fn[K, V] Cache::Cache(f : (K) -> V) -> Cache[K, V] {
  { last: None, f, }
}

///|
fn[K : Eq, V] Cache::get(self : Cache[K, V], key : K) -> V {
  match self.last {
    Some(c) if c.0 == key => c.1
    _ => {
      let v = (self.f)(key)
      self.last = Some((key, v))
      v
    }
  }
}

///|
pub fn tools_guidelines_system_prompt_contributor(
  tool_registry : @tools.ToolRegistry,
) -> (ArrayView[String]) -> String {
  let cache : Cache[Array[String], String] = Cache(tools => {
    tools_guidelines_system_prompt(tool_registry, tools)
  })
  tools => cache.get(tools.to_owned())
}

///|
pub fn tools_guidelines_system_prompt(
  tool_registry : @tools.ToolRegistry,
  tools : ArrayView[String],
) -> String {
  let guidelines = tools
    .iter()
    .flat_map(name => {
      tool_registry
      .get_tool(name)
      .map_or(Iter::empty(), t => t.prompt_guidelines.iter())
    })
    .to_array()
  if guidelines.length() > 0 {
    let builder = StringBuilder()
    builder <+
      #|Guidelines:
      #|
    for g in guidelines {
      builder <+
        $|- \{g}
        $|
    }
    builder.to_string()
  } else {
    ""
  }
}

///|
/// Creates a contributor that lazily loads the global AGENTS.md at `path` on every call.
///
/// Returns an empty string when `path` is `None` or the file cannot be read.
pub fn global_agents_system_prompt_contributor(
  path~ : String? = None,
) -> (ArrayView[String]) -> String {
  _ => {
    match path {
      None => ""
      Some(path) =>
        match load_agents_file(path) {
          Some(file) => global_context_system_prompt([file])
          None => ""
        }
    }
  }
}

///|
/// Formats global context files into a `<global_context>` block.
///
/// Returns an empty string when `global_context_files` is empty.
pub fn global_context_system_prompt(
  global_context_files : ArrayView[ProjectContextFile],
) -> String {
  if global_context_files.length() > 0 {
    let builder = StringBuilder()
    builder <+
      #|<global_context>
      #|
      #|Global instructions and guidelines:
      #|
    for file in global_context_files {
      builder <+
        $|<global_instructions path="\{file.path}">
        $|
        $|\{file.content}
        $|
        $|</global_instructions>
        $|
    }
    builder <+
      #|</global_context>
      #|
    builder.to_string()
  } else {
    ""
  }
}

///|
pub fn project_context_system_prompt_contributor(
  cwd~ : String,
) -> (ArrayView[String]) -> String {
  _ => project_context_system_prompt(load_agents_files(cwd))
}

///|
pub fn project_context_system_prompt(
  project_context_files : ArrayView[ProjectContextFile],
) -> String {
  if project_context_files.length() > 0 {
    let builder = StringBuilder()
    builder <+
      #|<project_context>
      #|
      #|Project-specific instructions and guidelines:
      #|
    for file in project_context_files {
      builder <+
        $|<project_instructions path="\{file.path}">
        $|
        $|\{file.content}
        $|
        $|</project_instructions>
        $|
    }
    builder <+
      #|</project_context>
      #|
    builder.to_string()
  } else {
    ""
  }
}

///|
pub fn skills_system_prompt_contributor(
  cwd~ : String,
) -> (ArrayView[String]) -> String {
  _ => skills_system_prompt(discover_skills("\{cwd}/.agents/skills"))
}

///|
/// Formats the `<available_skills>` system prompt block, omitting skills with `disable_model_invocation = true`.
pub fn skills_system_prompt(skills : ArrayView[Skill]) -> String {
  let visible = skills
    .iter()
    .filter(skill => !skill.disable_model_invocation)
    .to_array()
  if visible.length() > 0 {
    let builder = StringBuilder()
    builder <+
      #|<available_skills>
      #|
    for skill in visible {
      builder <+
        $|  <skill>
        $|    <name>\{escape(skill.name)}</name>
        $|    <description>\{escape(skill.description)}</description>
        $|    <location>\{escape(skill.path)}</location>
        $|  </skill>
        $|
    }
    builder <+
      #|</available_skills>
      #|
    builder.to_string()
  } else {
    ""
  }
}

///|
pub fn cwd_system_prompt_contributor(
  cwd~ : String,
) -> (ArrayView[String]) -> String {
  let prompt = current_working_directory_system_prompt(cwd)
  _ => prompt
}

///|
pub fn current_working_directory_system_prompt(cwd : String) -> String {
  (
    $|Current working directory: \{cwd}
    $|
  )
}

///|
/// Escape special XML characters in text
/// Replaces: < > & " '
pub fn escape(text : String) -> String {
  let buf = StringBuilder()
  for c in text {
    match c {
      '<' => buf.write_string("&lt;")
      '>' => buf.write_string("&gt;")
      '&' => buf.write_string("&amp;")
      '"' => buf.write_string("&quot;")
      '\'' => buf.write_string("&apos;")
      _ => buf.write_char(c)
    }
  }
  buf.to_string()
}
